import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../services/app_settings_service.dart';
import '../services/log_service.dart';
import '../services/proxy_client.dart';
import 'android_playback_pipeline.dart';
import 'player_backend.dart';
import 'player_lifecycle_coordinator.dart';
import 'player_state.dart';
import 'player_subtitle_controller.dart';
import 'watch_progress_tracker.dart';

enum _LoadPhase { loading, ready, deferredResume, retrying, error }

abstract interface class PlayerSessionHost {
  bool get isSessionActive;
  void notifySessionChanged();
  void onSessionLoadStarted();
  void onSessionPlaybackReady();
  void onSessionLoadFailed();
  void onSessionControlInteraction();
}

AudioTrackOption? matchAudioTrack(List<AudioTrackOption> audioTracks, AudioTrackOption? previous) {
  if (audioTracks.isEmpty) return null;
  AudioTrackOption? matched;
  if (previous != null) {
    final prevDescriptive = previous.label.contains('(Descriptive)');
    matched =
        audioTracks.where((t) => t.formatId == previous.formatId).firstOrNull ??
        (previous.language.isNotEmpty
            ? audioTracks
                  .where(
                    (t) =>
                        t.language == previous.language &&
                        t.label.contains('(Descriptive)') == prevDescriptive,
                  )
                  .firstOrNull
            : null);
  }
  return matched ?? audioTracks.where((t) => t.isOriginal).firstOrNull ?? audioTracks.first;
}

class PlayerPlaybackSession {
  final RecommendedVideo _video;
  final ProxyClient _proxyClient;
  final AppSettingsService? _settingsService;
  final PlayerBackend _backend;
  final PlayerLifecycleCoordinator _lifecycleCoordinator;
  final ValueNotifier<Duration> _positionListenable;
  final Duration _errorRetryDelay;
  final PlayerSessionHost _host;
  final WatchProgressTracker _watchTracker;
  final PlayerSubtitleController? _subtitles;

  ResolvedStreamData? _resolved;
  VideoStreamOption? _selectedStream;
  List<AudioTrackOption> _audioTracks = const [];
  AudioTrackOption? _selectedAudioTrack;
  AudioTrackOption? _confirmedAudioTrack;
  String _audioUrl = '';
  String _confirmedAudioUrl = '';
  double _playbackSpeed = kDefaultPlaybackSpeed;
  double _confirmedPlaybackSpeed = kDefaultPlaybackSpeed;
  int _speedMutationSeq = 0;
  int _audioTrackMutationSeq = 0;
  Duration _loadStartAnchor = Duration.zero;
  Duration _duration;
  _LoadPhase _phase = _LoadPhase.loading;
  String? _error;
  bool _directSurfaceFallbackActive = false;
  bool _hasLoadedPlayback = false;
  int _loadGeneration = 0;
  bool _hasAutoRetried = false;
  Timer? _autoRetryTimer;

  PlayerPlaybackSession({
    required RecommendedVideo video,
    required ProxyClient proxyClient,
    AppSettingsService? settingsService,
    required PlayerBackend backend,
    required PlayerLifecycleCoordinator lifecycleCoordinator,
    required ValueNotifier<Duration> positionListenable,
    required WatchProgressTracker watchTracker,
    Duration initialAnchor = Duration.zero,
    Duration initialDuration = Duration.zero,
    required PlayerTiming timing,
    required PlayerSessionHost host,
    PlayerSubtitleController? subtitles,
  }) : _video = video,
       _proxyClient = proxyClient,
       _settingsService = settingsService,
       _backend = backend,
       _lifecycleCoordinator = lifecycleCoordinator,
       _positionListenable = positionListenable,
       _errorRetryDelay = timing.errorRetryDelay,
       _host = host,
       _watchTracker = watchTracker,
       _subtitles = subtitles,
       _loadStartAnchor = initialAnchor,
       _duration = initialDuration;

  bool get loading => _phase == _LoadPhase.loading || _phase == _LoadPhase.retrying;
  bool get isAutoRetrying => _phase == _LoadPhase.retrying;
  bool get hasLoadedPlayback => _hasLoadedPlayback;
  bool get pendingResumePlay => _phase == _LoadPhase.deferredResume;
  String? get error => _error;
  Duration get duration => _duration;
  Duration get loadStartAnchor => _loadStartAnchor;
  VideoStreamOption? get selectedStream => _selectedStream;
  List<VideoStreamOption> get streams => _resolved?.videoStreams ?? const [];
  List<AudioTrackOption> get audioTracks => _audioTracks;
  AudioTrackOption? get selectedAudioTrack => _selectedAudioTrack;
  String get audioUrl => _audioUrl;
  double get playbackSpeed => _playbackSpeed;
  List<VideoChapter> get chapters => isLive ? const [] : (_resolved?.chapters ?? const []);
  bool get isLive => _resolved?.isLive ?? _video.isLive;
  String get title => _resolved?.title.isNotEmpty == true ? _resolved!.title : _video.title;
  String get channel => _resolved?.channel.isNotEmpty == true ? _resolved!.channel : _video.channel;
  String get channelId =>
      _resolved?.channelId.isNotEmpty == true ? _resolved!.channelId : _video.channelId;
  String get description => _resolved?.description ?? '';
  String get uploadDate => _resolved?.uploadDate ?? '';

  AndroidPlaybackPipeline get effectiveAndroidPipeline => _directSurfaceFallbackActive
      ? AndroidPlaybackPipeline.gpuCopy
      : AndroidPlaybackPipeline.directSurface;

  void _notify() {
    if (_host.isSessionActive) {
      _host.notifySessionChanged();
    }
  }

  void _setPhase(_LoadPhase next) {
    _phase = next;
    switch (next) {
      case _LoadPhase.loading:
      case _LoadPhase.retrying:
        _host.onSessionLoadStarted();
      case _LoadPhase.ready:
        _host.onSessionPlaybackReady();
      case _LoadPhase.error:
        _host.onSessionLoadFailed();
      case _LoadPhase.deferredResume:
        break;
    }
  }

  void updateDuration(Duration dur) {
    if (dur <= Duration.zero) return;
    _duration = dur;
    _watchTracker.updateDuration(dur);
    _notify();
  }

  void resetAutoRetryIfProgressed(Duration pos, {required bool canLift}) {
    if (_hasAutoRetried && canLift && pos >= _loadStartAnchor + const Duration(seconds: 2)) {
      _hasAutoRetried = false;
    }
  }

  bool consumePendingResumePlay() {
    if (_phase != _LoadPhase.deferredResume) return false;
    _setPhase(_LoadPhase.ready);
    return true;
  }

  bool _shouldAbortLoad(int gen) =>
      !_host.isSessionActive || gen != _loadGeneration || isAutoRetrying || _error != null;

  void _applyResolvedMetadata(ResolvedStreamData resolved) {
    _resolved = resolved;
    _audioTracks = resolved.audioTracks;
    _selectedAudioTrack = matchAudioTrack(_audioTracks, _selectedAudioTrack);
    _audioUrl = _selectedAudioTrack?.url ?? resolved.audioUrl;
    _confirmedAudioTrack = _selectedAudioTrack;
    _confirmedAudioUrl = _audioUrl;
    if (resolved.durationSeconds != null && resolved.durationSeconds! > 0) {
      _duration = Duration(seconds: resolved.durationSeconds!);
      _watchTracker.updateDuration(_duration);
    }
    _watchTracker.updateIsLive(resolved.isLive);
    final subs = _subtitles;
    if (subs != null) {
      unawaited(
        subs.applyResolvedTracks(resolved.subtitleTracks, isLive: resolved.isLive).catchError((
          Object e,
        ) {
          LogService.instance.log('[SUBTITLES] Failed to apply resolved tracks: $e');
        }),
      );
    }
  }

  Future<void> _applyBackendSpeed(double speed) => _backend.setPlaybackSpeed(speed);

  Future<void> _resetSpeedForLiveIfNeeded() async {
    if (_playbackSpeed == kDefaultPlaybackSpeed) return;
    ++_speedMutationSeq;
    _playbackSpeed = kDefaultPlaybackSpeed;
    _confirmedPlaybackSpeed = kDefaultPlaybackSpeed;
    try {
      await _applyBackendSpeed(kDefaultPlaybackSpeed);
    } catch (e) {
      // Keep UI at 1x on live streams because the speed picker is hidden.
      LogService.instance.log('[MYOU_PLAYER] Failed to reset speed on live stream: $e');
    }
  }

  Future<void> _reapplySpeedAfterOpen(int gen) async {
    if (isLive || _playbackSpeed == kDefaultPlaybackSpeed) return;
    final seq = _speedMutationSeq;
    final targetSpeed = _playbackSpeed;
    try {
      await _applyBackendSpeed(targetSpeed);
      if (!_shouldAbortLoad(gen) && seq == _speedMutationSeq) {
        _confirmedPlaybackSpeed = targetSpeed;
      }
    } catch (e) {
      LogService.instance.log(
        '[MYOU_PLAYER] Failed to reapply playback speed ${formatPlaybackSpeed(targetSpeed)}: $e',
      );
      if (!_shouldAbortLoad(gen) && seq == _speedMutationSeq) {
        _playbackSpeed = kDefaultPlaybackSpeed;
        _confirmedPlaybackSpeed = kDefaultPlaybackSpeed;
        _notify();
      }
    }
  }

  Future<void> selectAudioTrack(AudioTrackOption track) async {
    if (loading || !_host.isSessionActive) return;
    if (_selectedAudioTrack?.formatId == track.formatId) {
      _host.onSessionControlInteraction();
      return;
    }
    final gen = _loadGeneration;
    final seq = ++_audioTrackMutationSeq;
    LogService.instance.log(
      '[MYOU_PLAYER] Switching audio track -> ${track.displayLabel} (itag=${track.formatId})',
    );
    _selectedAudioTrack = track;
    _audioUrl = track.url;
    _notify();
    try {
      await _backend.setExternalAudio(track.url);
      if (_host.isSessionActive && gen == _loadGeneration && seq == _audioTrackMutationSeq) {
        _confirmedAudioTrack = track;
        _confirmedAudioUrl = track.url;
      }
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] Failed to switch audio track: $e');
      if (_host.isSessionActive && gen == _loadGeneration && seq == _audioTrackMutationSeq) {
        _selectedAudioTrack = _confirmedAudioTrack;
        _audioUrl = _confirmedAudioUrl;
        _notify();
      }
    }
    if (_host.isSessionActive && gen == _loadGeneration) {
      _host.onSessionControlInteraction();
    }
  }

  Future<void> selectPlaybackSpeed(double speed) async {
    if (loading || !_host.isSessionActive || isLive) return;
    if (_playbackSpeed == speed) {
      _host.onSessionControlInteraction();
      return;
    }
    final gen = _loadGeneration;
    final seq = ++_speedMutationSeq;
    final label = formatPlaybackSpeed(speed);
    LogService.instance.log('[MYOU_PLAYER] Playback speed set to $label');
    _playbackSpeed = speed;
    _notify();
    try {
      await _applyBackendSpeed(speed);
      if (_host.isSessionActive && gen == _loadGeneration && seq == _speedMutationSeq) {
        _confirmedPlaybackSpeed = speed;
      }
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] Failed to set playback speed $label: $e');
      if (_host.isSessionActive && gen == _loadGeneration && seq == _speedMutationSeq) {
        _playbackSpeed = _confirmedPlaybackSpeed;
        _notify();
      }
    }
    if (_host.isSessionActive && gen == _loadGeneration) {
      _host.onSessionControlInteraction();
    }
  }

  Future<VideoStreamOption> _pickDefaultStream(List<VideoStreamOption> available) async {
    final settings = _settingsService;
    if (settings == null) {
      return AppSettingsService.pickDefaultStream(available, maxHeight: null);
    }
    final transport = await settings.detectNetworkTransport();
    final maxHeight = settings.maxVideoHeightFor(transport);
    LogService.instance.log(
      '[MYOU_PLAYER] default quality cap for ${transport.name}: '
      '${AppSettingsService.labelForMaxHeight(maxHeight)}',
    );
    return AppSettingsService.pickDefaultStream(available, maxHeight: maxHeight);
  }

  Duration? get currentResumePosition {
    final pos = _positionListenable.value;
    if (pos > Duration.zero) return pos;
    return _loadStartAnchor > Duration.zero ? _loadStartAnchor : null;
  }

  Future<void> triggerDirectSurfaceFallback({
    required String reason,
    required bool awaitingFirstFrame,
  }) async {
    if (!_lifecycleCoordinator.isAndroid ||
        _directSurfaceFallbackActive ||
        !_host.isSessionActive) {
      return;
    }
    _directSurfaceFallbackActive = true;
    _lifecycleCoordinator.setPipeline(AndroidPlaybackPipeline.gpuCopy);
    LogService.instance.log(
      '[PIPELINE_FALLBACK] Falling back from mediacodec_embed to gpu/mediacodec-copy: $reason',
    );
    _backend.setAndroidHwdec(AndroidPlaybackPipeline.gpuCopy.hwdec);
    final shouldReopen =
        (loading || awaitingFirstFrame || _error != null) &&
        _selectedStream != null &&
        !isAutoRetrying;
    if (shouldReopen) {
      _autoRetryTimer?.cancel();
      _hasAutoRetried = true;
      // Transition directly without emitting a duplicate onSessionLoadStarted before loadAndPlay().
      _phase = _LoadPhase.retrying;
      _error = null;
      _notify();
      final fallbackGen = ++_loadGeneration;
      _watchTracker.onStreamReloadStart();
      final resumePos = isLive ? null : currentResumePosition;
      try {
        await _lifecycleCoordinator.reapplyPipeline();
      } catch (e) {
        LogService.instance.log('[PIPELINE_FALLBACK] reapplyPipeline failed: $e');
        if (_host.isSessionActive && _loadGeneration == fallbackGen) {
          _watchTracker.onStreamReloadEnd(_positionListenable.value);
          _error = 'Playback fallback failed: $e';
          _setPhase(_LoadPhase.error);
          _notify();
        }
        return;
      }
      if (!_host.isSessionActive || _loadGeneration != fallbackGen) {
        return;
      }
      unawaited(
        loadAndPlay(
          overrideStream: _selectedStream,
          startAt: resumePos,
          isAutoRetry: true,
        ).catchError((Object e) {
          LogService.instance.log('[PIPELINE_FALLBACK] reload failed: $e');
        }),
      );
      return;
    }
    final fallbackGen = _loadGeneration;
    try {
      await _lifecycleCoordinator.reapplyPipeline();
    } catch (e) {
      LogService.instance.log('[PIPELINE_FALLBACK] reapplyPipeline failed: $e');
      if (_host.isSessionActive && _loadGeneration == fallbackGen) {
        cancelActiveTimers();
        _loadGeneration++;
        _watchTracker.onPlayingChanged(false);
        _watchTracker.onStreamReloadEnd(_positionListenable.value);
        _error = 'Playback fallback failed: $e';
        _setPhase(_LoadPhase.error);
        _notify();
      }
      return;
    }
    if (_host.isSessionActive && _loadGeneration == fallbackGen && _phase == _LoadPhase.ready) {
      _host.onSessionPlaybackReady();
    }
  }

  void handleFatalPlaybackError(String err) {
    final trimmed = err.trim();
    if (!_host.isSessionActive || isAutoRetrying || _error != null || trimmed.isEmpty) return;

    if (!_hasAutoRetried) {
      _hasAutoRetried = true;
      _setPhase(_LoadPhase.retrying);
      _watchTracker.onStreamReloadStart();
      final retryGen = _loadGeneration;
      LogService.instance.log(
        '[MYOU_PLAYER] Fatal open error; scheduling auto-retry '
        '1/1 in ${_errorRetryDelay.inMilliseconds}ms',
      );
      _notify();
      final shouldRefreshUrl = RegExp(
        r'http error\s+(403|404|410)|failed to open|could not open',
        caseSensitive: false,
      ).hasMatch(trimmed);
      _autoRetryTimer = Timer(_errorRetryDelay, () {
        if (!_host.isSessionActive || retryGen != _loadGeneration) return;
        final resumePos = isLive ? null : currentResumePosition;
        unawaited(
          loadAndPlay(
            refresh: shouldRefreshUrl,
            overrideStream: shouldRefreshUrl ? null : _selectedStream,
            startAt: resumePos,
            isAutoRetry: true,
          ).catchError((Object e) {
            LogService.instance.log('[MYOU_PLAYER] auto-retry failed: $e');
          }),
        );
      });
      return;
    }

    LogService.instance.log(
      '[MYOU_PLAYER] Fatal open error after retry; showing error overlay: $trimmed',
    );
    _loadGeneration++;
    _watchTracker.onPlayingChanged(false);
    _watchTracker.onStreamReloadEnd(_positionListenable.value);
    _error = trimmed;
    _setPhase(_LoadPhase.error);
    _notify();
  }

  Future<void> loadAndPlay({
    bool refresh = false,
    VideoStreamOption? overrideStream,
    Duration? startAt,
    bool isAutoRetry = false,
  }) async {
    _autoRetryTimer?.cancel();
    final gen = ++_loadGeneration;
    if (overrideStream != null || isAutoRetry) {
      _watchTracker.onStreamReloadStart();
    }
    _loadStartAnchor = startAt ?? Duration.zero;
    if (!isAutoRetry) _hasAutoRetried = false;

    _error = null;
    _setPhase(_LoadPhase.loading);
    _notify();
    LogService.instance.log(
      '[MYOU_PLAYER] loadAndPlay START id=${_video.id} title="${_video.title}" '
      'override=${overrideStream != null ? "${overrideStream.height}p" : "none"} isAutoRetry=$isAutoRetry',
    );

    try {
      final resolved = overrideStream != null
          ? null
          : await _proxyClient.resolveVideo(_video.id, refresh: refresh);
      if (_shouldAbortLoad(gen)) return;

      if (resolved != null) {
        _applyResolvedMetadata(resolved);
        if (resolved.isLive) {
          await _resetSpeedForLiveIfNeeded();
          if (_shouldAbortLoad(gen)) return;
        }
        LogService.instance.log(
          '[MYOU_PLAYER] resolved ${resolved.videoStreams.length} streams, '
          'audioUrl=${_audioUrl.isNotEmpty ? _audioUrl : "none"}, '
          'isLive=${resolved.isLive}, chapters=${chapters.length}',
        );
      }

      if (streams.isEmpty) {
        LogService.instance.log('[MYOU_PLAYER] ERROR: No playable video streams found');
        _watchTracker.onPlayingChanged(false);
        _watchTracker.onStreamReloadEnd(startAt ?? _positionListenable.value);
        _error = 'No playable video streams found.';
        _setPhase(_LoadPhase.error);
        _notify();
        return;
      }

      final chosen = overrideStream ?? await _pickDefaultStream(streams);
      if (_shouldAbortLoad(gen)) return;
      _selectedStream = chosen;
      LogService.instance.log(
        '[MYOU_PLAYER] selected ${chosen.height}p (itag=${chosen.formatId}, hasAudio=${chosen.hasAudio}) url=${chosen.url}',
      );

      await _lifecycleCoordinator.waitForSurfaceAttached();
      if (_shouldAbortLoad(gen)) return;

      await _backend.open(chosen.url, start: startAt);
      if (_shouldAbortLoad(gen)) return;

      if (!chosen.hasAudio && _audioUrl.isNotEmpty) {
        try {
          await _backend.setExternalAudio(_audioUrl);
        } on StateError catch (e) {
          if (_shouldAbortLoad(gen)) return;
          handleFatalPlaybackError(e.message);
          return;
        }
        if (_shouldAbortLoad(gen)) return;
      }

      await _reapplySpeedAfterOpen(gen);
      if (_shouldAbortLoad(gen)) return;

      if (_lifecycleCoordinator.isBackgrounded) {
        if (!_lifecycleCoordinator.allowBackgroundAudio) {
          LogService.instance.log('[MYOU_PLAYER] Deferring TV play() because app is backgrounded');
          _hasLoadedPlayback = true;
          _watchTracker.onStreamReloadEnd(startAt ?? _positionListenable.value);
          _setPhase(_LoadPhase.deferredResume);
          _notify();
          return;
        }
        await _lifecycleCoordinator.disableVideoForBackground();
        if (_shouldAbortLoad(gen)) return;
      }

      await _backend.play();
      if (_shouldAbortLoad(gen)) return;
      if (_lifecycleCoordinator.isBackgrounded && !_lifecycleCoordinator.allowBackgroundAudio) {
        LogService.instance.log(
          '[MYOU_PLAYER] Pausing TV playback because app backgrounded during play()',
        );
        await _backend.pause();
        if (_shouldAbortLoad(gen)) return;
        _hasLoadedPlayback = true;
        _watchTracker.onStreamReloadEnd(startAt ?? _positionListenable.value);
        _setPhase(_LoadPhase.deferredResume);
        _notify();
        return;
      }
      _hasLoadedPlayback = true;
      LogService.instance.log('[MYOU_PLAYER] play() call completed');

      _watchTracker.onStreamReloadEnd(startAt ?? _positionListenable.value);
      _setPhase(_LoadPhase.ready);
      _notify();
    } catch (e, stack) {
      LogService.instance.log('[MYOU_PLAYER] EXCEPTION in loadAndPlay: $e\n$stack');
      if (_shouldAbortLoad(gen)) return;
      _watchTracker.onPlayingChanged(false);
      _watchTracker.onStreamReloadEnd(startAt ?? _positionListenable.value);
      _error = e.toString();
      _setPhase(_LoadPhase.error);
      _notify();
    }
  }

  bool get canSeek => !loading && error == null && !isLive;
  bool get showAudioTrackPicker =>
      audioTracks.length > 1 &&
      selectedAudioTrack != null &&
      (selectedStream == null || !selectedStream!.hasAudio);
  bool get showSpeedPicker => !isLive && !loading && selectedStream != null;
  bool get showQualityPicker => streams.length > 1 && selectedStream != null;

  Future<void> selectQuality(VideoStreamOption option) async {
    if (loading || !_host.isSessionActive) return;
    if (_selectedStream?.formatId == option.formatId) {
      _host.onSessionControlInteraction();
      return;
    }
    await loadAndPlay(overrideStream: option, startAt: isLive ? null : _positionListenable.value);
  }

  void cancelActiveTimers() {
    _autoRetryTimer?.cancel();
    _autoRetryTimer = null;
  }
}
