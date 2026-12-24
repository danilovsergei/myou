import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../models/video_models.dart';
import '../services/app_settings_service.dart';
import '../services/external_link_service.dart';
import '../services/log_service.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import '../services/youtube_link_parser.dart';
import '../ui/app_theme.dart';
import '../ui/channel_screen.dart';
import '../ui/diagnostics_screen.dart';
import '../ui/playlist_videos_screen.dart';
import '../ui/related_videos_widgets.dart';
import '../ui/video_chapters_widgets.dart';
import 'android_playback_pipeline.dart';
import 'player_backend.dart';
import 'player_dialogs.dart';
import 'player_lifecycle_coordinator.dart';
import 'player_overlay_widgets.dart';
import 'player_portrait_details.dart';
import 'player_top_bar.dart';
import 'watch_progress_tracker.dart';

const List<double> kPlaybackSpeedOptions = [
  0.25,
  0.5,
  0.75,
  1.0,
  1.25,
  1.5,
  1.75,
  2.0,
  2.5,
  3.0,
];
const double kDefaultPlaybackSpeed = 1.0;

String formatPlaybackSpeed(double speed) {
  if (speed == speed.roundToDouble()) {
    return '${speed.toInt()}x';
  }
  return '${speed.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '')}x';
}

String _playbackSpeedMenuLabel(double speed) {
  final formatted = formatPlaybackSpeed(speed);
  return speed == kDefaultPlaybackSpeed ? '$formatted (Normal)' : formatted;
}

class PlayerScreen extends StatefulWidget {
  final RecommendedVideo video;
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final PlayerBackend? playerBackend;
  final MediaServiceBridge? mediaServiceBridge;
  final Duration errorRetryDelay;
  final Duration watchStartThreshold;
  final Duration watchHeartbeatInterval;
  final ValueChanged<RecommendedVideo>? onSelectRelatedVideo;
  final Duration? initialPosition;
  @visibleForTesting
  final bool? isAndroidOverride;
  @visibleForTesting
  static PlayerBackend Function()? debugBackendFactory;
  final Duration backgroundVideoDisableDelay;
  final Duration resumeCoverTimeout;

  const PlayerScreen({
    super.key,
    required this.video,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    this.playerBackend,
    this.mediaServiceBridge,
    this.errorRetryDelay = const Duration(seconds: 2),
    this.watchStartThreshold = const Duration(seconds: 5),
    this.watchHeartbeatInterval = const Duration(seconds: 60),
    this.onSelectRelatedVideo,
    this.initialPosition,
    this.isAndroidOverride,
    this.backgroundVideoDisableDelay = const Duration(seconds: 60),
    this.resumeCoverTimeout = const Duration(seconds: 6),
  });

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> with WidgetsBindingObserver {
  late final PlayerBackend _backend;
  late final bool _ownsBackend;
  late final MediaServiceBridge _mediaBridge;
  late final bool _ownsMediaBridge;
  late final PlayerLifecycleCoordinator _lifecycleCoordinator;
  late final WatchProgressTracker _watchTracker;

  StreamSubscription<bool>? _playingSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<bool>? _bufferingSub;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<String>? _mediaCommandSub;
  StreamSubscription<bool>? _firstFrameSub;
  StreamSubscription<double>? _aspectRatioSub;
  StreamSubscription<({String prefix, String text})>? _mpvLogSub;

  Timer? _controlsHideTimer;
  Timer? _seekCommitTimer;
  Timer? _autoRetryTimer;
  Timer? _videoReenableCoverTimer;

  final GlobalKey _videoViewKey = GlobalKey();
  bool _directSurfaceFallbackActive = false;
  double _videoAspectRatio = 16 / 9;
  String? _activeHwdec;
  String? _activeVo;
  String? _activeVideoCodec;
  int _droppedFrames = 0;

  List<VideoStreamOption> _streams = const [];
  List<AudioTrackOption> _audioTracks = const [];
  AudioTrackOption? _selectedAudioTrack;
  List<VideoChapter> _chapters = const [];
  List<RecommendedVideo> _relatedVideos = const [];
  bool _relatedLoading = false;
  String? _relatedError;
  bool _showRelatedCarousel = false;
  late VideoLikeInfo _likeInfo;
  VideoLikeStatus _confirmedLikeStatus = VideoLikeStatus.none;
  bool _hasConfirmedLikeMutation = false;
  int _likeMutationSeq = 0;
  Future<void> _likeActionQueue = Future<void>.value();
  VideoStreamOption? _selectedStream;
  double _playbackSpeed = kDefaultPlaybackSpeed;
  int _speedMutationSeq = 0;
  String _audioUrl = '';
  late String _title;
  late String _channel;
  late String _channelId;
  late bool _isLive;
  String _description = '';
  String _uploadDate = '';
  bool _loading = true;
  late final bool _tracksFirstFrame;
  bool _awaitingFirstFrame = false;
  bool _awaitingVideoReenableFrame = false;
  Duration? _firstPostLoadPosition;
  bool _buffering = false;
  String? _error;
  bool _showControls = true;
  bool _isPlaying = false;
  bool _hasLoadedPlayback = false;
  bool _isExiting = false;
  bool _isOpeningShare = false;
  bool _isOpeningLink = false;
  bool _pendingResumePlay = false;
  int _loadGeneration = 0;
  int _autoRetryCount = 0;
  bool _isAutoRetrying = false;
  Duration _loadStartAnchor = Duration.zero;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration? _dragSeekPosition;
  Duration? _tvPendingSeek;
  Duration? _seekFromPosition;

  final FocusNode _rootFocusNode = FocusNode(debugLabel: 'player_root');
  final FocusNode _backButtonFocusNode = FocusNode(debugLabel: 'player_back_button');
  final FocusNode _logsButtonFocusNode = FocusNode(debugLabel: 'player_logs_button');
  final FocusNode _chaptersButtonFocusNode = FocusNode(debugLabel: 'player_chapters_button');
  final FocusNode _audioTrackButtonFocusNode = FocusNode(debugLabel: 'player_audio_track_button');
  final FocusNode _speedButtonFocusNode = FocusNode(debugLabel: 'player_speed_button');
  final FocusNode _qualityButtonFocusNode = FocusNode(debugLabel: 'player_quality_button');
  final FocusNode _playButtonFocusNode = FocusNode(debugLabel: 'player_play_pause');
  final FocusNode _progressFocusNode = FocusNode(debugLabel: 'player_progress_bar');
  final FocusNode _firstRelatedCardFocusNode = FocusNode(debugLabel: 'first_related_card');

  static bool get _isTestBinding {
    try {
      return WidgetsBinding.instance.runtimeType.toString().contains('Automated');
    } catch (_) {
      return false;
    }
  }

  bool get _isAndroid => widget.isAndroidOverride ?? (!kIsWeb && Platform.isAndroid && _ownsBackend);

  AndroidPlaybackPipeline get _effectiveAndroidPipeline =>
      _directSurfaceFallbackActive
          ? AndroidPlaybackPipeline.gpuCopy
          : AndroidPlaybackPipeline.directSurface;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _ownsBackend = widget.playerBackend == null;
    _backend = widget.playerBackend ??
        PlayerScreen.debugBackendFactory?.call() ??
        MediaKitPlayerBackend();
    _tracksFirstFrame = _backend is FirstFrameAwarePlayerBackend;
    _awaitingFirstFrame = _tracksFirstFrame;
    _title = widget.video.title;
    _channel = widget.video.channel;
    _channelId = widget.video.channelId;
    _isLive = widget.video.isLive;
    _likeInfo = VideoLikeInfo(videoId: widget.video.id);

    _ownsMediaBridge = widget.mediaServiceBridge == null;
    _mediaBridge = widget.mediaServiceBridge ?? MediaServiceBridge(enabledOverride: !widget.isTv && !kIsWeb && Platform.isAndroid);

    final effectiveVideo = widget.proxyClient.watchProgress.applyTo(widget.video);
    final initialPos = widget.initialPosition ?? effectiveVideo.effectiveResumePosition;
    final hasInitialPos = initialPos != null && initialPos > Duration.zero;
    _position = hasInitialPos ? initialPos : _backend.position;
    _duration = effectiveVideo.durationSeconds != null
        ? Duration(seconds: effectiveVideo.durationSeconds!)
        : _backend.duration;

    _watchTracker = WatchProgressTracker(
      videoId: widget.video.id,
      duration: _duration,
      initialPosition: hasInitialPos ? initialPos : Duration.zero,
      isLive: widget.video.isLive,
      startThreshold: widget.watchStartThreshold,
      heartbeatInterval: widget.watchHeartbeatInterval,
      onReport: ({required videoId, required payload}) => widget.proxyClient.reportWatchProgress(
        videoId: videoId,
        payload: payload,
      ),
    );

    _lifecycleCoordinator = PlayerLifecycleCoordinator(
      isAndroidProvider: () => _isAndroid,
      isPlayingProvider: () => _backend.isPlaying,
      allowBackgroundAudio: !widget.isTv,
      pipelineProvider: () => _effectiveAndroidPipeline,
      setProperty: _backend.setProperty,
      pausePlayer: _backend.pause,
      onSetScreenWakelock: _setWakelock,
      backgroundVideoDisableDelay: widget.backgroundVideoDisableDelay,
      onWillReenableVideo: _handleWillReenableVideo,
      logger: (m) => LogService.instance.log('[LIFECYCLE] $m'),
    );

    if (_backend is DiagnosticsAwarePlayerBackend && _isAndroid) {
      (_backend as DiagnosticsAwarePlayerBackend).setAndroidHwdec(_effectiveAndroidPipeline.hwdec);
    }

    _bindStreams();
    _loadAndPlay(startAt: hasInitialPos ? initialPos : null);
    _loadRelatedVideos();
    if (!widget.isTv) {
      unawaited(_loadVideoLikeStatus());
    }
  }

  Future<void> _loadVideoLikeStatus() async {
    if (!mounted || _isExiting) return;
    try {
      final info = await widget.proxyClient.fetchVideoLikeStatus(widget.video.id);
      if (!mounted || _isExiting) return;
      setState(() {
        if (!_hasConfirmedLikeMutation) {
          _confirmedLikeStatus = info.status;
        }
        if (_likeMutationSeq == 0) {
          _likeInfo = info;
        } else {
          _likeInfo = _likeInfo.copyWith(
            likeCountText: info.likeCountText,
            likedCountText: info.likedCountText,
            authenticated: info.authenticated,
          );
        }
      });
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] fetchVideoLikeStatus failed: $e');
    }
  }

  void _toggleLikeStatus(VideoLikeStatus tapped) {
    final nextStatus = _likeInfo.status == tapped ? VideoLikeStatus.none : tapped;
    final seq = ++_likeMutationSeq;
    setState(() {
      _likeInfo = _likeInfo.copyWith(status: nextStatus);
    });
    final next = _likeActionQueue.then((_) async {
      try {
        await widget.proxyClient.setVideoLikeStatus(widget.video.id, nextStatus);
        _hasConfirmedLikeMutation = true;
        _confirmedLikeStatus = nextStatus;
      } catch (e) {
        if (!mounted || _isExiting) return;
        if (_likeMutationSeq == seq) {
          setState(() => _likeInfo = _likeInfo.copyWith(status: _confirmedLikeStatus));
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Failed to update rating: $e')),
          );
      }
    });
    _likeActionQueue = next;
  }

  Future<void> _loadRelatedVideos({bool refresh = false}) async {
    if (!mounted || _isExiting) return;
    setState(() {
      _relatedLoading = true;
      _relatedError = null;
    });
    try {
      final videos = await widget.proxyClient.fetchRelatedVideos(
        widget.video.id,
        refresh: refresh,
      );
      if (!mounted || _isExiting) return;
      setState(() {
        _relatedVideos = videos;
        _relatedLoading = false;
      });
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] fetchRelatedVideos failed: $e');
      if (!mounted || _isExiting) return;
      setState(() {
        _relatedError = e.toString();
        _relatedLoading = false;
      });
    }
  }

  void _openRelatedCarousel() {
    if (_relatedVideos.isEmpty || _showRelatedCarousel || _error != null) return;
    _controlsHideTimer?.cancel();
    setState(() => _showRelatedCarousel = true);
    if (widget.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _showRelatedCarousel) {
          _firstRelatedCardFocusNode.requestFocus();
        }
      });
    }
  }

  void _closeRelatedCarousel() {
    if (!_showRelatedCarousel) return;
    setState(() => _showRelatedCarousel = false);
    if (widget.isTv) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _progressFocusNode.requestFocus();
        }
      });
    }
    _scheduleControlsAutoHide();
  }

  Future<void> _openVideo(RecommendedVideo next, {Duration? initialPosition}) async {
    if (_isExiting) return;
    await _stopAndCleanupPlayback();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          video: next,
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
          isTv: widget.isTv,
          initialPosition: initialPosition,
        ),
      ),
    );
  }

  Future<void> _openRelatedVideo(RecommendedVideo next) async {
    if (_isExiting) return;
    LogService.instance.log('[MYOU_PLAYER] Switching to related video ${next.id} (${next.title})');
    final callback = widget.onSelectRelatedVideo;
    if (callback != null) {
      await _stopAndCleanupPlayback();
      if (!mounted) return;
      callback(next);
      return;
    }
    await _openVideo(next);
  }

  Future<void> _handleDescriptionLinkTap(String url) async {
    if (_isExiting || _isOpeningLink) return;
    final parsedYt = YouTubeLinkParser.parse(url);
    if (parsedYt != null && parsedYt.videoId == widget.video.id) {
      if (parsedYt.startAt != null) {
        await _seekToPosition(parsedYt.startAt!);
      }
      return;
    }

    _isOpeningLink = true;
    try {
      if (parsedYt != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube link from description: ${parsedYt.videoId}',
        );
        await _openVideo(
          parsedYt.toPlaceholderVideo(),
          initialPosition: parsedYt.startAt,
        );
        return;
      }

      final parsedChannel = YouTubeLinkParser.parseChannel(url);
      if (parsedChannel != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube channel from description: ${parsedChannel.channelId}',
        );
        await _openChannel(
          channelId: parsedChannel.channelId,
          initialChannelName: parsedChannel.displayName,
        );
        return;
      }

      final parsedPlaylist = YouTubeLinkParser.parsePlaylist(url);
      if (parsedPlaylist != null) {
        LogService.instance.log(
          '[MYOU_PLAYER] Opening YouTube playlist from description: ${parsedPlaylist.playlistId}',
        );
        await _openPlaylist(parsedPlaylist.playlistId);
        return;
      }

      await ExternalLinkService.openUrlWithFeedback(context, url);
    } finally {
      _isOpeningLink = false;
    }
  }

  void _clearVideoReenableCover() {
    _videoReenableCoverTimer?.cancel();
    _videoReenableCoverTimer = null;
    _awaitingVideoReenableFrame = false;
  }

  void _handleWillReenableVideo() {
    if (!mounted ||
        _isExiting ||
        !_tracksFirstFrame ||
        _error != null ||
        _loading ||
        (!_isPlaying && !_pendingResumePlay)) {
      return;
    }
    _videoReenableCoverTimer?.cancel();
    setState(() {
      _firstPostLoadPosition = null;
      _awaitingFirstFrame = true;
      _awaitingVideoReenableFrame = true;
    });
    _videoReenableCoverTimer = Timer(widget.resumeCoverTimeout, () {
      if (!mounted || _isExiting || !_awaitingVideoReenableFrame) return;
      LogService.instance.log('[MYOU_PLAYER] Resume first-frame cover timed out; lifting cover');
      setState(() {
        _awaitingVideoReenableFrame = false;
        _awaitingFirstFrame = false;
      });
    });
  }

  void _setWakelock(bool enabled) {
    if (_isTestBinding || kIsWeb) return;
    try {
      if (enabled) {
        WakelockPlus.enable();
      } else {
        WakelockPlus.disable();
      }
    } catch (_) {
      // Best-effort wakelock toggle; may fail on unsupported hosts or tests.
    }
  }

  Future<void> _triggerDirectSurfaceFallback({required String reason}) async {
    if (!_isAndroid || _directSurfaceFallbackActive || !mounted || _isExiting) return;
    _directSurfaceFallbackActive = true;
    LogService.instance.log(
      '[PIPELINE_FALLBACK] Falling back from mediacodec_embed to gpu/mediacodec-copy: $reason',
    );
    if (_backend is DiagnosticsAwarePlayerBackend) {
      (_backend as DiagnosticsAwarePlayerBackend).setAndroidHwdec(
        AndroidPlaybackPipeline.gpuCopy.hwdec,
      );
    }
    final shouldReopen = (_loading || _awaitingFirstFrame || _error != null) &&
        _selectedStream != null &&
        !_isAutoRetrying;
    if (shouldReopen) {
      _autoRetryTimer?.cancel();
      _isAutoRetrying = true;
      final fallbackGen = ++_loadGeneration;
      final resumePos = _position > Duration.zero
          ? _position
          : (_loadStartAnchor > Duration.zero ? _loadStartAnchor : null);
      await _lifecycleCoordinator.reapplyPipeline();
      if (!mounted || _isExiting || _loadGeneration != fallbackGen) {
        if (_loadGeneration == fallbackGen) _isAutoRetrying = false;
        return;
      }
      unawaited(
        _loadAndPlay(
          overrideStream: _selectedStream,
          startAt: resumePos,
          isAutoRetry: true,
        ),
      );
      return;
    }
    await _lifecycleCoordinator.reapplyPipeline();
    await _refreshLiveDiagnostics(logSummary: true);
  }

  Future<void> _refreshLiveDiagnostics({bool logSummary = false}) async {
    if (!mounted || _isExiting || _backend is! DiagnosticsAwarePlayerBackend) return;
    final diag = _backend as DiagnosticsAwarePlayerBackend;
    final rawHwdec = (await diag.getProperty('hwdec-current'))?.trim();
    final rawVo = (await diag.getProperty('current-vo'))?.trim();
    final rawCodec = (await diag.getProperty('video-codec'))?.trim();
    var parsedDrops = 0;
    for (final prop in const ['vo-drop-frame-count', 'frame-drop-count']) {
      final val = (await diag.getProperty(prop))?.trim();
      final parsed = int.tryParse(val ?? '') ?? 0;
      if (parsed > parsedDrops) parsedDrops = parsed;
    }
    if (!mounted || _isExiting) return;
    final changed = _activeHwdec != rawHwdec ||
        _activeVo != rawVo ||
        _activeVideoCodec != rawCodec ||
        _droppedFrames != parsedDrops;
    if (changed) {
      setState(() {
        _activeHwdec = rawHwdec;
        _activeVo = rawVo;
        _activeVideoCodec = rawCodec;
        _droppedFrames = parsedDrops;
      });
    }
    if (logSummary || changed) {
      final suffix = _isAndroid ? ' (configured=${_effectiveAndroidPipeline.id})' : '';
      LogService.instance.log(
        '[HARDWARE_ACCELERATION] Active pipeline: vo=${rawVo ?? ''}, hwdec=${rawHwdec ?? ''}, codec=${rawCodec ?? ''}, drops=$parsedDrops$suffix',
      );
    }
  }

  void _bindStreams() {
    _playingSub = _backend.playingStream.listen((playing) {
      if (!mounted || _isExiting || _error != null) return;
      LogService.instance.log('[MYOU_PLAYER] playing=$playing (pos=${_position.inSeconds}s)');
      setState(() => _isPlaying = playing);
      if (playing) {
        _scheduleControlsAutoHide();
        if (!_lifecycleCoordinator.isBackgrounded) {
          _setWakelock(true);
        }
      } else {
        unawaited(_refreshLiveDiagnostics());
        _controlsHideTimer?.cancel();
        _setWakelock(false);
      }
      _watchTracker.onPlayingChanged(playing);
      _syncMediaNotification(playing);
    });

    _positionSub = _backend.positionStream.listen((pos) {
      if (!mounted || _dragSeekPosition != null) return;
      if (_awaitingFirstFrame &&
          !_awaitingVideoReenableFrame &&
          !_loading &&
          !_buffering &&
          _isPlaying &&
          _error == null &&
          !_lifecycleCoordinator.isBackgrounded &&
          pos >= _loadStartAnchor) {
        if (_loadStartAnchor == Duration.zero && pos >= const Duration(milliseconds: 50)) {
          LogService.instance.log('[MYOU_PLAYER] First frame ready via position progress (${pos.inMilliseconds}ms)');
          setState(() => _awaitingFirstFrame = false);
        } else if (_loadStartAnchor > Duration.zero) {
          _firstPostLoadPosition ??= pos;
          if (pos >= _firstPostLoadPosition! + const Duration(milliseconds: 50)) {
            LogService.instance.log('[MYOU_PLAYER] First frame ready via resume progress (${pos.inMilliseconds}ms)');
            setState(() => _awaitingFirstFrame = false);
          }
        }
      }
      if (_autoRetryCount > 0 &&
          !_loading &&
          !_buffering &&
          _isPlaying &&
          _error == null &&
          pos >= _loadStartAnchor + const Duration(seconds: 2)) {
        _autoRetryCount = 0;
      }
      setState(() => _position = pos);
      _watchTracker.onPositionTick(pos);
    });

    if (_backend is FirstFrameAwarePlayerBackend) {
      _firstFrameSub = (_backend as FirstFrameAwarePlayerBackend).firstFrameStream.listen((ready) {
        if (!mounted || _isExiting || _error != null) return;
        if (ready && _awaitingFirstFrame && !_lifecycleCoordinator.isSurfaceHidden) {
          LogService.instance.log('[MYOU_PLAYER] First frame ready (pos=${_position.inMilliseconds}ms)');
          _clearVideoReenableCover();
          setState(() => _awaitingFirstFrame = false);
          unawaited(_refreshLiveDiagnostics(logSummary: true));
        } else if (!ready && !_awaitingFirstFrame) {
          setState(() {
            _firstPostLoadPosition = null;
            _awaitingFirstFrame = true;
          });
        }
      });
    }

    if (_backend is DiagnosticsAwarePlayerBackend) {
      final diag = _backend as DiagnosticsAwarePlayerBackend;
      _aspectRatioSub = diag.aspectRatioStream.listen((ratio) {
        if (!mounted || _isExiting) return;
        if ((ratio - _videoAspectRatio).abs() > 0.005) {
          setState(() => _videoAspectRatio = ratio);
        }
      });
      _mpvLogSub = diag.mpvLogStream.listen((event) {
        if (!mounted || _isExiting) return;
        if (_isAndroid &&
            !_lifecycleCoordinator.isSurfaceHidden &&
            !_lifecycleCoordinator.isBackgrounded &&
            _effectiveAndroidPipeline.supportsAutomaticFallback &&
            AndroidPlaybackPipeline.isDirectSurfaceFailureLog(event.prefix, event.text)) {
          unawaited(
            _triggerDirectSurfaceFallback(reason: '${event.prefix}: ${event.text.trim()}'),
          );
        } else if (event.prefix == 'cplayer' && _isFatalOpenError(event.text)) {
          _handleFatalPlaybackError(event.text.trim());
        }
      });
    }

    _durationSub = _backend.durationStream.listen((dur) {
      if (!mounted || dur <= Duration.zero) return;
      LogService.instance.log('[MYOU_PLAYER] duration=${dur.inSeconds}s');
      setState(() => _duration = dur);
      _watchTracker.updateDuration(dur);
    });

    _bufferingSub = _backend.bufferingStream.listen((buffering) {
      if (!mounted || _isExiting || _error != null) return;
      LogService.instance.log('[MYOU_PLAYER] buffering=$buffering (pos=${_position.inSeconds}s)');
      setState(() => _buffering = buffering);
      _watchTracker.onBufferingChanged(buffering);
    });

    _errorSub = _backend.errorStream.listen((err) {
      if (!mounted || _isExiting || err.trim().isEmpty) return;
      LogService.instance.log('[MYOU_PLAYER] errorStream: $err');
      if (!_isFatalOpenError(err)) return;
      _handleFatalPlaybackError(err);
    });

    _mediaCommandSub = _mediaBridge.commands.listen((cmd) async {
      switch (cmd) {
        case 'play':
          await _backend.play();
          break;
        case 'pause':
          await _backend.pause();
          break;
        case 'toggle':
          await _backend.playOrPause();
          break;
        case 'stop':
          await _handleExit();
          break;
      }
    });
  }

  Future<void> _syncMediaNotification(bool playing) async {
    if (widget.isTv || _isExiting) return;
    await _mediaBridge.startOrUpdate(
      title: _title,
      channel: _channel,
      isPlaying: playing,
    );
  }

  void _cancelPendingSeek({bool rebuild = true}) {
    _seekCommitTimer?.cancel();
    _seekCommitTimer = null;
    _seekFromPosition = null;
    _watchTracker.onSeekCancel();
    if (_tvPendingSeek != null || _dragSeekPosition != null) {
      if (rebuild && mounted) {
        setState(() {
          _tvPendingSeek = null;
          _dragSeekPosition = null;
        });
      } else {
        _tvPendingSeek = null;
        _dragSeekPosition = null;
      }
    }
  }

  void _handleFatalPlaybackError(String err) {
    final trimmed = err.trim();
    if (!mounted || _isExiting || _isAutoRetrying || _error != null || trimmed.isEmpty) return;

    if (_autoRetryCount < 1) {
      _autoRetryCount++;
      _isAutoRetrying = true;
      _cancelPendingSeek(rebuild: false);
      _watchTracker.onStreamReloadStart();
      final retryGen = _loadGeneration;
      LogService.instance.log(
        '[MYOU_PLAYER] Fatal open error; scheduling auto-retry '
        '$_autoRetryCount/1 in ${widget.errorRetryDelay.inMilliseconds}ms',
      );
      _clearVideoReenableCover();
      setState(() {
        _loading = true;
        _buffering = false;
        _awaitingFirstFrame = _tracksFirstFrame;
      });
      _autoRetryTimer = Timer(widget.errorRetryDelay, () {
        if (!mounted || _isExiting || retryGen != _loadGeneration) return;
        _loadAndPlay(
          overrideStream: _selectedStream,
          startAt: _position > Duration.zero ? _position : null,
          isAutoRetry: true,
        );
      });
      return;
    }

    LogService.instance.log('[MYOU_PLAYER] Fatal open error after retry; showing error overlay: $trimmed');
    _loadGeneration++;
    _controlsHideTimer?.cancel();
    _cancelPendingSeek(rebuild: false);
    _clearVideoReenableCover();
    _setWakelock(false);
    _watchTracker.onPlayingChanged(false);
    _watchTracker.onStreamReloadEnd(_position);
    setState(() {
      _loading = false;
      _buffering = false;
      _awaitingFirstFrame = false;
      _isPlaying = false;
      _error = trimmed;
    });
  }

  static bool _isFatalOpenError(String err) => isFatalMpvOpenError(err);

  bool _shouldAbortLoad(int gen) =>
      !mounted || _isExiting || gen != _loadGeneration || _isAutoRetrying || _error != null;

  Future<void> _loadAndPlay({
    bool refresh = false,
    VideoStreamOption? overrideStream,
    Duration? startAt,
    bool isAutoRetry = false,
  }) async {
    _autoRetryTimer?.cancel();
    _isAutoRetrying = false;
    final gen = ++_loadGeneration;
    final isReload = overrideStream != null || isAutoRetry;
    if (isReload) {
      _watchTracker.onStreamReloadStart();
    }
    _loadStartAnchor = startAt ?? Duration.zero;
    _firstPostLoadPosition = null;
    _cancelPendingSeek(rebuild: false);
    _clearVideoReenableCover();
    if (!isAutoRetry) {
      _autoRetryCount = 0;
    }

    setState(() {
      _loading = true;
      _buffering = false;
      _awaitingFirstFrame = _tracksFirstFrame;
      _error = null;
      _showControls = true;
    });
    LogService.instance.log(
      '[MYOU_PLAYER] _loadAndPlay START id=${widget.video.id} title="${widget.video.title}" override=${overrideStream != null ? "${overrideStream.height}p" : "none"} isAutoRetry=$isAutoRetry',
    );

    try {
      final resolved = overrideStream != null
          ? null
          : await widget.proxyClient.resolveVideo(widget.video.id, refresh: refresh);

      if (_shouldAbortLoad(gen)) return;

      if (resolved != null) {
        _streams = resolved.videoStreams;
        _audioTracks = resolved.audioTracks;
        if (_audioTracks.isNotEmpty) {
          final prev = _selectedAudioTrack;
          AudioTrackOption? matched;
          if (prev != null) {
            final prevDescriptive = prev.label.contains('(Descriptive)');
            matched = _audioTracks
                    .where((t) => t.formatId == prev.formatId)
                    .firstOrNull ??
                (prev.language.isNotEmpty
                    ? _audioTracks
                        .where(
                          (t) =>
                              t.language == prev.language &&
                              t.label.contains('(Descriptive)') == prevDescriptive,
                        )
                        .firstOrNull
                    : null);
          }
          _selectedAudioTrack = matched ??
              _audioTracks.where((t) => t.isOriginal).firstOrNull ??
              _audioTracks.first;
          _audioUrl = _selectedAudioTrack!.url;
        } else {
          _selectedAudioTrack = null;
          _audioUrl = resolved.audioUrl;
        }
        if (resolved.durationSeconds != null && resolved.durationSeconds! > 0) {
          _duration = Duration(seconds: resolved.durationSeconds!);
          _watchTracker.updateDuration(_duration);
        }
        _isLive = resolved.isLive;
        _watchTracker.updateIsLive(resolved.isLive);
        if (resolved.isLive && _playbackSpeed != kDefaultPlaybackSpeed) {
          final prevSpeed = _playbackSpeed;
          _playbackSpeed = kDefaultPlaybackSpeed;
          try {
            await _applyBackendSpeed(kDefaultPlaybackSpeed);
          } catch (e) {
            LogService.instance.log('[MYOU_PLAYER] Failed to reset speed on live stream: $e');
            if (mounted && prevSpeed != kDefaultPlaybackSpeed) {
              // Keep UI at 1x on live streams since the speed picker is hidden.
              _playbackSpeed = kDefaultPlaybackSpeed;
            }
          }
          if (_shouldAbortLoad(gen)) return;
        }
        if (resolved.title.isNotEmpty) _title = resolved.title;
        if (resolved.channel.isNotEmpty) _channel = resolved.channel;
        if (resolved.channelId.isNotEmpty) _channelId = resolved.channelId;
        _description = resolved.description;
        _uploadDate = resolved.uploadDate;
        _chapters = resolved.isLive ? const [] : resolved.chapters;
        LogService.instance.log(
          '[MYOU_PLAYER] resolved ${resolved.videoStreams.length} streams, audioUrl=${_audioUrl.isNotEmpty ? _audioUrl : "none"}, isLive=${resolved.isLive}, chapters=${_chapters.length}',
        );
      }

      if (_streams.isEmpty) {
        LogService.instance.log('[MYOU_PLAYER] ERROR: No playable video streams found');
        _watchTracker.onPlayingChanged(false);
        _watchTracker.onStreamReloadEnd(startAt ?? _position);
        setState(() {
          _loading = false;
          _error = 'No playable video streams found.';
        });
        return;
      }

      final chosen = overrideStream ?? await _pickDefaultStream(_streams);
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
        await _backend.setExternalAudio(_audioUrl);
        if (_shouldAbortLoad(gen)) return;
      }

      if (!_isLive && _playbackSpeed != kDefaultPlaybackSpeed) {
        try {
          await _applyBackendSpeed(_playbackSpeed);
        } catch (e) {
          LogService.instance.log(
            '[MYOU_PLAYER] Failed to reapply playback speed ${formatPlaybackSpeed(_playbackSpeed)}: $e',
          );
          _playbackSpeed = kDefaultPlaybackSpeed;
        }
        if (_shouldAbortLoad(gen)) return;
      }

      if (_lifecycleCoordinator.isBackgrounded) {
        if (widget.isTv) {
          LogService.instance.log('[MYOU_PLAYER] Deferring TV play() because app is backgrounded');
          _pendingResumePlay = true;
          _hasLoadedPlayback = true;
          _watchTracker.onStreamReloadEnd(startAt ?? _position);
          setState(() {
            _loading = false;
            _isPlaying = false;
          });
          return;
        }
        await _lifecycleCoordinator.disableVideoForBackground();
        if (_shouldAbortLoad(gen)) return;
      }

      await _backend.play();
      _hasLoadedPlayback = true;
      LogService.instance.log('[MYOU_PLAYER] play() call completed');
      unawaited(_refreshLiveDiagnostics(logSummary: true));

      if (_shouldAbortLoad(gen)) return;
      _watchTracker.onStreamReloadEnd(startAt ?? _position);
      setState(() {
        _loading = false;
        _isPlaying = true;
      });
      _scheduleControlsAutoHide();
    } catch (e, stack) {
      LogService.instance.log('[MYOU_PLAYER] EXCEPTION in _loadAndPlay: $e\n$stack');
      if (_shouldAbortLoad(gen)) return;
      _watchTracker.onPlayingChanged(false);
      _watchTracker.onStreamReloadEnd(startAt ?? _position);
      setState(() {
        _loading = false;
        _error = e.toString();
      });
    }
  }

  Future<VideoStreamOption> _pickDefaultStream(List<VideoStreamOption> streams) async {
    final settings = widget.settingsService;
    if (settings == null) {
      return AppSettingsService.pickDefaultStream(streams, maxHeight: null);
    }
    final transport = await settings.detectNetworkTransport();
    final maxHeight = settings.maxVideoHeightFor(transport);
    LogService.instance.log(
      '[MYOU_PLAYER] default quality cap for ${transport.name}: ${AppSettingsService.labelForMaxHeight(maxHeight)}',
    );
    return AppSettingsService.pickDefaultStream(streams, maxHeight: maxHeight);
  }

  void _scheduleControlsAutoHide() {
    _controlsHideTimer?.cancel();
    if (!_isPlaying || _showRelatedCarousel) return;
    _controlsHideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted &&
          _isPlaying &&
          _dragSeekPosition == null &&
          _tvPendingSeek == null &&
          !_showRelatedCarousel) {
        setState(() => _showControls = false);
      }
    });
  }

  void _toggleControls() {
    setState(() => _showControls = !_showControls);
    if (_showControls) {
      unawaited(_refreshLiveDiagnostics());
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _togglePlayPause() async {
    setState(() => _isPlaying = !_isPlaying);
    _scheduleControlsAutoHide();
    await _backend.playOrPause();
  }

  void _tvSeekBy(int deltaSeconds) {
    if (_loading || _error != null || _isExiting) return;
    if (_tvPendingSeek == null) {
      _seekFromPosition = _position;
      _watchTracker.onSeekStart();
    }
    final base = _tvPendingSeek ?? _position;
    final maxMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final nextMs = (base.inMilliseconds + deltaSeconds * 1000).clamp(0, maxMs);
    final target = Duration(milliseconds: nextMs);

    setState(() {
      _showControls = true;
      _tvPendingSeek = target;
    });
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _seekCommitTimer = Timer(const Duration(milliseconds: 250), () async {
      final commitTarget = _tvPendingSeek;
      if (commitTarget == null || _loading || _error != null || _isExiting) {
        _cancelPendingSeek();
        return;
      }
      final fromPos = _seekFromPosition ?? _position;
      _seekFromPosition = null;
      await _backend.seek(commitTarget);
      _watchTracker.onSeekCommit(fromPos, commitTarget);
      if (mounted) {
        setState(() {
          _position = commitTarget;
          _tvPendingSeek = null;
        });
        _scheduleControlsAutoHide();
      }
    });
  }

  Future<void> _selectQuality(VideoStreamOption option) async {
    if (_selectedStream?.formatId == option.formatId) {
      if (mounted) _scheduleControlsAutoHide();
      return;
    }
    final currentPos = _position;
    await _loadAndPlay(overrideStream: option, startAt: currentPos);
  }

  Future<void> _openTvQualityDialog() async {
    if (_streams.length < 2 || _loading || _isExiting) return;
    _controlsHideTimer?.cancel();
    final selected = await showTvOptionDialog<VideoStreamOption>(
      context: context,
      dialogKey: const Key('tv_quality_dialog'),
      title: 'Quality',
      minWidth: 220,
      maxWidth: 340,
      itemVerticalPadding: 10,
      items: _streams
          .map(
            (s) => TvOptionItem<VideoStreamOption>(
              value: s,
              label: '${s.height}p',
              key: Key('tv_quality_item_${s.height}p'),
              isActive: s.formatId == _selectedStream?.formatId,
            ),
          )
          .toList(),
    );
    if (!mounted || _isExiting) return;
    if (selected != null) {
      await _selectQuality(selected);
    }
    if (mounted && !_isExiting) {
      _qualityButtonFocusNode.requestFocus();
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _selectAudioTrack(AudioTrackOption track) async {
    if (_loading || _isExiting) return;
    if (_selectedAudioTrack?.formatId == track.formatId) {
      if (mounted) _scheduleControlsAutoHide();
      return;
    }
    final prevTrack = _selectedAudioTrack;
    final prevUrl = _audioUrl;
    LogService.instance.log(
      '[MYOU_PLAYER] Switching audio track to ${track.displayLabel} (itag=${track.formatId})',
    );
    setState(() {
      _selectedAudioTrack = track;
      _audioUrl = track.url;
    });
    try {
      await _backend.setExternalAudio(track.url);
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] Failed to switch audio track: $e');
      if (mounted) {
        setState(() {
          _selectedAudioTrack = prevTrack;
          _audioUrl = prevUrl;
        });
      }
    }
    if (mounted) {
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvAudioTrackDialog() async {
    if (_audioTracks.length < 2) return;
    _controlsHideTimer?.cancel();
    final selected = await showTvOptionDialog<AudioTrackOption>(
      context: context,
      title: 'Audio Track',
      itemVerticalPadding: 12,
      items: _audioTracks
          .map(
            (track) => TvOptionItem<AudioTrackOption>(
              value: track,
              label: track.displayLabel,
              isActive: track.formatId == _selectedAudioTrack?.formatId,
            ),
          )
          .toList(),
    );
    if (!mounted || _isExiting) return;
    if (selected != null) {
      await _selectAudioTrack(selected);
    }
    if (mounted && !_isExiting) {
      _audioTrackButtonFocusNode.requestFocus();
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _applyBackendSpeed(double speed) {
    final backend = _backend;
    if (backend is PlaybackSpeedAwarePlayerBackend) {
      return (backend as PlaybackSpeedAwarePlayerBackend).setPlaybackSpeed(speed);
    }
    return backend.setProperty('speed', speed.toString());
  }

  Future<void> _selectPlaybackSpeed(double speed) async {
    if (_loading || _isExiting || _isLive) return;
    if (_playbackSpeed == speed) {
      _scheduleControlsAutoHide();
      return;
    }
    final prevSpeed = _playbackSpeed;
    final seq = ++_speedMutationSeq;
    final label = formatPlaybackSpeed(speed);
    LogService.instance.log('[MYOU_PLAYER] Playback speed set to $label');
    setState(() => _playbackSpeed = speed);
    try {
      await _applyBackendSpeed(speed);
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] Failed to set playback speed $label: $e');
      if (mounted && seq == _speedMutationSeq) {
        setState(() => _playbackSpeed = prevSpeed);
      }
    }
    if (mounted) {
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvPlaybackSpeedDialog() async {
    if (_loading || _isExiting || _isLive) return;
    _controlsHideTimer?.cancel();
    final selected = await showTvOptionDialog<double>(
      context: context,
      dialogKey: const Key('tv_playback_speed_dialog'),
      title: 'Playback Speed',
      minWidth: 240,
      maxWidth: 360,
      itemVerticalPadding: 10,
      items: kPlaybackSpeedOptions.map((speed) {
        final formatted = formatPlaybackSpeed(speed);
        return TvOptionItem<double>(
          value: speed,
          label: _playbackSpeedMenuLabel(speed),
          key: Key('tv_speed_item_$formatted'),
          isActive: speed == _playbackSpeed,
        );
      }).toList(),
    );
    if (!mounted || _isExiting) return;
    if (selected != null) {
      await _selectPlaybackSpeed(selected);
    }
    if (mounted && !_isExiting) {
      _speedButtonFocusNode.requestFocus();
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _seekToPosition(Duration desired) async {
    if (_loading || _error != null || _isExiting) return;
    _cancelPendingSeek(rebuild: false);
    final safeMs = desired.inMilliseconds < 0 ? 0 : desired.inMilliseconds;
    final target = _duration.inMilliseconds > 0
        ? Duration(milliseconds: safeMs.clamp(0, _duration.inMilliseconds))
        : Duration(milliseconds: safeMs);
    final fromPos = _position;
    _watchTracker.onSeekStart();
    setState(() {
      _position = target;
      _dragSeekPosition = null;
      _tvPendingSeek = null;
    });
    await _backend.seek(target);
    if (!mounted || _isExiting) return;
    _watchTracker.onSeekCommit(fromPos, target);
    _scheduleControlsAutoHide();
  }

  Future<void> _seekToChapter(VideoChapter chapter) async {
    final safeStartSec = chapter.startSeconds < 0 ? 0 : chapter.startSeconds;
    await _seekToPosition(Duration(seconds: safeStartSec));
  }

  Future<void> _openChaptersSheet() async {
    if (_chapters.isEmpty || _loading || _error != null || _isExiting) return;
    _controlsHideTimer?.cancel();
    final activeIndex = VideoChapter.activeIndexAt(_chapters, _position);
    final selected = await showModalBottomSheet<VideoChapter>(
      context: context,
      isScrollControlled: true,
      backgroundColor: AppColors.surfaceCard,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => ChaptersBottomSheet(
        chapters: _chapters,
        activeIndex: activeIndex,
        onSelectChapter: (chapter) => Navigator.of(sheetContext).pop(chapter),
      ),
    );
    if (selected != null && mounted && !_isExiting) {
      await _seekToChapter(selected);
    } else if (mounted && !_isExiting) {
      _scheduleControlsAutoHide();
    }
  }

  Future<void> _openTvChaptersDialog() async {
    if (_chapters.isEmpty || _loading || _error != null || _isExiting) return;
    _controlsHideTimer?.cancel();
    final activeIndex = VideoChapter.activeIndexAt(_chapters, _position);
    final selected = await showTvOptionDialog<VideoChapter>(
      context: context,
      dialogKey: const Key('tv_chapters_dialog'),
      title: 'Chapters (${_chapters.length})',
      minWidth: 320,
      maxWidth: 520,
      highlightActiveBackground: true,
      items: [
        for (int i = 0; i < _chapters.length; i++)
          TvOptionItem<VideoChapter>(
            value: _chapters[i],
            leadingText: formatChapterTimestamp(_chapters[i].startSeconds),
            label: _chapters[i].title,
            key: Key('tv_chapter_item_$i'),
            isActive: i == activeIndex,
            autoFocus: i == activeIndex || (activeIndex == -1 && i == 0),
          ),
      ],
    );
    if (selected != null && mounted && !_isExiting) {
      await _seekToChapter(selected);
    }
    if (mounted && !_isExiting) {
      _chaptersButtonFocusNode.requestFocus();
      _scheduleControlsAutoHide();
    }
  }

  void _openDiagnostics() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DiagnosticsScreen(
          proxyBaseUrl: widget.proxyClient.baseUrl,
          isTv: widget.isTv,
        ),
      ),
    );
  }

  void _persistLocalWatchProgress({bool deferNotify = false}) {
    if (!_hasLoadedPlayback || _isLive) return;
    widget.proxyClient.watchProgress.record(
      videoId: widget.video.id,
      position: _position,
      duration: _duration,
      isLive: _isLive,
      deferNotify: deferNotify,
    );
  }

  Future<void> _stopAndCleanupPlayback() async {
    _isExiting = true;
    _persistLocalWatchProgress();
    _watchTracker.onExit();
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _autoRetryTimer?.cancel();
    _clearVideoReenableCover();
    _setWakelock(false);
    try {
      await _lifecycleCoordinator.detachForExit();
    } catch (_) {
      // Best-effort surface detach during player exit teardown.
    }
    try {
      await _backend.stop();
    } catch (_) {
      // Best-effort player stop during exit teardown.
    }
    try {
      await _mediaBridge.stop();
    } catch (_) {
      // Best-effort media notification teardown during exit.
    }
  }

  Future<void> _handleExit() async {
    if (_isExiting) return;
    if (_showRelatedCarousel) {
      _closeRelatedCarousel();
      return;
    }
    LogService.instance.log('[MYOU_PLAYER] Exiting player screen');
    await _stopAndCleanupPlayback();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _handlePortraitShare() async {
    if (_isExiting || _isOpeningShare) return;
    _isOpeningShare = true;
    try {
      final currentPos = _position;
      final canShareTimestamp = !_isLive && currentPos.inSeconds > 0;
      if (!canShareTimestamp) {
        await VideoShareService.shareVideoWithFeedback(
          context,
          videoId: widget.video.id,
          title: _title,
        );
        return;
      }

      final plainUrl = VideoShareService.buildYouTubeUrl(widget.video.id);
      final timestampUrl = VideoShareService.buildYouTubeUrl(
        widget.video.id,
        timestamp: currentPos,
      );
      final choice = await showModalBottomSheet<Duration>(
        context: context,
        backgroundColor: const Color(0xFF18181F),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
        ),
        builder: (sheetContext) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                key: const Key('share_option_plain'),
                leading: const Icon(Icons.link, color: Colors.white),
                title: const Text('Share link', style: TextStyle(color: Colors.white)),
                subtitle: Text(
                  plainUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[400], fontSize: 12),
                ),
                onTap: () => Navigator.of(sheetContext).pop(Duration.zero),
              ),
              ListTile(
                key: const Key('share_option_timestamp'),
                leading: const Icon(Icons.schedule, color: Colors.white),
                title: Text(
                  'Share starting at ${_formatDuration(currentPos)}',
                  style: const TextStyle(color: Colors.white),
                ),
                subtitle: Text(
                  timestampUrl,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[400], fontSize: 12),
                ),
                onTap: () => Navigator.of(sheetContext).pop(currentPos),
              ),
            ],
          ),
        ),
      );
      if (choice == null || !mounted || _isExiting) return;
      await VideoShareService.shareVideoWithFeedback(
        context,
        videoId: widget.video.id,
        title: _title,
        timestamp: choice > Duration.zero ? choice : null,
      );
    } finally {
      _isOpeningShare = false;
    }
  }

  Future<void> _openChannel({
    required String channelId,
    String initialChannelName = '',
  }) async {
    if (channelId.isEmpty || _isExiting) return;
    await _stopAndCleanupPlayback();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (_) => ChannelScreen(
          channelId: channelId,
          initialChannelName: initialChannelName,
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
          isTv: widget.isTv,
        ),
      ),
    );
  }

  Future<void> _openPlaylist(String playlistId) async {
    if (playlistId.isEmpty || _isExiting) return;
    await _stopAndCleanupPlayback();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute<void>(
        builder: (playlistContext) => PlaylistVideosScreen(
          playlist: PlaylistSummary(id: playlistId, title: 'Playlist'),
          proxyClient: widget.proxyClient,
          isTv: widget.isTv,
          onSelectVideo: (next) {
            Navigator.of(playlistContext).push(
              MaterialPageRoute<void>(
                builder: (_) => PlayerScreen(
                  video: next,
                  proxyClient: widget.proxyClient,
                  settingsService: widget.settingsService,
                  isTv: widget.isTv,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openAuthorChannel() async {
    if (_channelId.isEmpty || _isExiting) return;
    LogService.instance.log('[MYOU_PLAYER] Opening channel $_channelId ($_channel)');
    await _openChannel(channelId: _channelId, initialChannelName: _channel);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycleCoordinator.onAppLifecycleStateChanged(state);
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.detached) &&
        !_isExiting) {
      _watchTracker.onAppBackgrounded(willPause: widget.isTv);
    }
    if (state == AppLifecycleState.resumed && !_isExiting) {
      if (_pendingResumePlay) {
        _pendingResumePlay = false;
        _backend.play();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controlsHideTimer?.cancel();
    _seekCommitTimer?.cancel();
    _autoRetryTimer?.cancel();
    _clearVideoReenableCover();
    _playingSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _bufferingSub?.cancel();
    _errorSub?.cancel();
    _mediaCommandSub?.cancel();
    _firstFrameSub?.cancel();
    _aspectRatioSub?.cancel();
    _mpvLogSub?.cancel();
    _rootFocusNode.dispose();
    _backButtonFocusNode.dispose();
    _logsButtonFocusNode.dispose();
    _chaptersButtonFocusNode.dispose();
    _audioTrackButtonFocusNode.dispose();
    _speedButtonFocusNode.dispose();
    _qualityButtonFocusNode.dispose();
    _playButtonFocusNode.dispose();
    _progressFocusNode.dispose();
    _firstRelatedCardFocusNode.dispose();
    _lifecycleCoordinator.dispose();
    if (!_isExiting) {
      _isExiting = true;
      _persistLocalWatchProgress(deferNotify: true);
      _watchTracker.onExit();
    }
    _watchTracker.dispose();
    _setWakelock(false);
    if (_ownsBackend) {
      _backend.dispose();
    }
    if (_ownsMediaBridge) {
      _mediaBridge.dispose();
    }
    super.dispose();
  }

  static String _formatDuration(Duration d) => formatChapterTimestamp(d.inSeconds);

  KeyEventResult _handleRootKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final isWakeKey = key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.gameButtonSelect ||
        key == LogicalKeyboardKey.space ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.mediaPlayPause;
    if (!isWakeKey) return KeyEventResult.ignored;

    if (_showRelatedCarousel) {
      if (key == LogicalKeyboardKey.mediaPlayPause) {
        _togglePlayPause();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final showLoadingCover = (_loading || _awaitingFirstFrame) && _error == null;
    final controlsVisible = _showControls || !_isPlaying || showLoadingCover || _error != null;
    if (!controlsVisible) {
      setState(() => _showControls = true);
      _scheduleControlsAutoHide();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _playButtonFocusNode.requestFocus();
        }
      });
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.mediaPlayPause) {
      _togglePlayPause();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final effectivePos = _dragSeekPosition ?? _tvPendingSeek ?? _position;
    final totalMs = _duration.inMilliseconds > 0 ? _duration.inMilliseconds : 1;
    final clampedPosMs = effectivePos.inMilliseconds.clamp(0, totalMs);
    final showLoadingCover = (_loading || _awaitingFirstFrame) && _error == null;
    final controlsVisible = _showControls || !_isPlaying || showLoadingCover || _error != null;
    final size = MediaQuery.sizeOf(context);
    final isPortraitPhone = !widget.isTv && size.height > size.width;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _handleExit();
        }
      },
      child: Scaffold(
        backgroundColor: isPortraitPhone ? AppColors.scaffoldBg : Colors.black,
        body: Focus(
          focusNode: _rootFocusNode,
          autofocus: widget.isTv,
          onKeyEvent: _handleRootKeyEvent,
          child: isPortraitPhone
              ? SafeArea(
                  child: Column(
                    children: [
                      Container(
                        key: const Key('portrait_video_viewport'),
                        color: Colors.black,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggleControls,
                          child: _buildVideoViewport(
                            showLoadingCover: showLoadingCover,
                            controlsVisible: controlsVisible,
                            effectivePos: Duration(milliseconds: clampedPosMs),
                            totalMs: totalMs,
                            compact: true,
                          ),
                        ),
                      ),
                      Expanded(child: _buildPortraitDetailsPanel()),
                    ],
                  ),
                )
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    if (_showRelatedCarousel) {
                      _closeRelatedCarousel();
                    } else {
                      _toggleControls();
                    }
                  },
                  onVerticalDragEnd: (!widget.isTv && _error == null)
                      ? (details) {
                          final velocity = details.primaryVelocity ?? 0;
                          if (velocity < -200) {
                            _openRelatedCarousel();
                          } else if (velocity > 200) {
                            _closeRelatedCarousel();
                          }
                        }
                      : null,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Center(
                        child: _buildVideoViewport(
                          showLoadingCover: showLoadingCover,
                          controlsVisible: controlsVisible,
                          effectivePos: Duration(milliseconds: clampedPosMs),
                          totalMs: totalMs,
                          compact: false,
                        ),
                      ),
                      if (_error != null) _buildErrorOverlay(compact: false),
                      if (controlsVisible && _error == null && !_showRelatedCarousel) ...[
                        _buildTopBar(showLoadingCover: showLoadingCover, compact: false),
                        if (!showLoadingCover) _buildCenterPlayButton(),
                        _buildBottomProgressBar(
                          effectivePos: Duration(milliseconds: clampedPosMs),
                          totalMs: totalMs,
                          showLoadingCover: showLoadingCover,
                          compact: false,
                        ),
                      ],
                      if (_showRelatedCarousel && _error == null)
                        FullscreenRelatedCarousel(
                          videos: _relatedVideos,
                          isTv: widget.isTv,
                          firstCardFocusNode: _firstRelatedCardFocusNode,
                          onDismiss: _closeRelatedCarousel,
                          onSelectVideo: _openRelatedVideo,
                        ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildVideoViewport({
    required bool showLoadingCover,
    required bool controlsVisible,
    required Duration effectivePos,
    required int totalMs,
    required bool compact,
  }) {
    final stack = Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(
          color: Colors.black,
          child: Center(
            child: AspectRatio(
              key: const Key('android_video_aspect_ratio'),
              aspectRatio: _videoAspectRatio,
              child: KeyedSubtree(
                key: _videoViewKey,
                child: _backend.buildVideoView(
                  onSurfaceCreated: _lifecycleCoordinator.onSurfaceCreated,
                  onSurfaceChanged: _lifecycleCoordinator.onSurfaceChanged,
                  onSurfaceDestroyed: _lifecycleCoordinator.onSurfaceDestroyed,
                ),
              ),
            ),
          ),
        ),
        if (showLoadingCover) _buildLoadingThumbnailCover(),
        if (!showLoadingCover && _buffering && _error == null)
          const Center(
            child: CircularProgressIndicator(color: AppColors.brandRed),
          ),
        if (widget.settingsService != null)
          _buildDiagnosticsPill(compact: compact, controlsVisible: controlsVisible),
        if (compact && _error != null) _buildErrorOverlay(compact: true),
        if (compact && controlsVisible && _error == null) ...[
          _buildTopBar(showLoadingCover: showLoadingCover, compact: true),
          if (!showLoadingCover) _buildCenterPlayButton(),
          _buildBottomProgressBar(
            effectivePos: effectivePos,
            totalMs: totalMs,
            showLoadingCover: showLoadingCover,
            compact: true,
          ),
        ],
      ],
    );
    if (compact) {
      return AspectRatio(aspectRatio: 16 / 9, child: stack);
    }
    return stack;
  }

  Widget _buildDiagnosticsPill({
    required bool compact,
    required bool controlsVisible,
  }) {
    final videoHeight = _backend is DiagnosticsAwarePlayerBackend
        ? (_backend as DiagnosticsAwarePlayerBackend).videoHeight
        : null;
    final h = (videoHeight != null && videoHeight > 0)
        ? videoHeight
        : _selectedStream?.height;
    return PlayerDiagnosticsPill(
      settingsService: widget.settingsService!,
      compact: compact,
      controlsVisible: controlsVisible,
      error: _error,
      videoHeight: h,
      configuredPipeline: _effectiveAndroidPipeline,
      hwdecCurrent: _activeHwdec,
      currentVo: _activeVo,
      videoCodec: _activeVideoCodec,
      droppedFrames: _droppedFrames,
      isAndroid: _isAndroid,
    );
  }

  Widget _buildPortraitDetailsPanel() {
    final activeChapterIndex = VideoChapter.activeIndexAt(
      _chapters,
      _dragSeekPosition ?? _tvPendingSeek ?? _position,
    );
    return PlayerPortraitDetailsPanel(
      title: _title,
      channel: _channel,
      channelId: _channelId,
      uploadDate: _uploadDate,
      description: _description,
      loading: _loading,
      likeInfo: _likeInfo,
      chapters: _chapters,
      activeChapterIndex: activeChapterIndex,
      relatedVideos: _relatedVideos,
      relatedLoading: _relatedLoading,
      relatedError: _relatedError,
      onOpenAuthorChannel: _openAuthorChannel,
      onShare: _handlePortraitShare,
      onToggleLike: _toggleLikeStatus,
      onSelectChapter: _seekToChapter,
      onTapDescriptionLink: _handleDescriptionLinkTap,
      onRetryRelated: () => _loadRelatedVideos(refresh: true),
      onSelectRelatedVideo: _openRelatedVideo,
    );
  }

  Widget _buildLoadingThumbnailCover() =>
      PlayerLoadingCover(thumbnailUrl: widget.video.thumbnailUrl);

  Widget _buildTopBar({required bool showLoadingCover, required bool compact}) {
    final showChaptersButton = widget.isTv && _chapters.isNotEmpty;
    final showAudioTrackPicker = _audioTracks.length > 1 &&
        _selectedAudioTrack != null &&
        (_selectedStream == null || !_selectedStream!.hasAudio);
    final showSpeedPicker = !_isLive && !_loading && _selectedStream != null;
    return PlayerTopBar(
      isTv: widget.isTv,
      compact: compact,
      showLoadingCover: showLoadingCover,
      title: _title,
      channel: _channel,
      showChaptersButton: showChaptersButton,
      audioTracks: _audioTracks,
      selectedAudioTrack: _selectedAudioTrack,
      showAudioTrackPicker: showAudioTrackPicker,
      showSpeedPicker: showSpeedPicker,
      playbackSpeed: _playbackSpeed,
      defaultPlaybackSpeed: kDefaultPlaybackSpeed,
      speedOptions: kPlaybackSpeedOptions,
      formatSpeed: formatPlaybackSpeed,
      speedMenuLabel: _playbackSpeedMenuLabel,
      streams: _streams,
      selectedStream: _selectedStream,
      backButtonFocusNode: _backButtonFocusNode,
      logsButtonFocusNode: _logsButtonFocusNode,
      chaptersButtonFocusNode: _chaptersButtonFocusNode,
      audioTrackButtonFocusNode: _audioTrackButtonFocusNode,
      speedButtonFocusNode: _speedButtonFocusNode,
      qualityButtonFocusNode: _qualityButtonFocusNode,
      playButtonFocusNode: _playButtonFocusNode,
      progressFocusNode: _progressFocusNode,
      onExit: _handleExit,
      onOpenDiagnostics: _openDiagnostics,
      onOpenTvChaptersDialog: _openTvChaptersDialog,
      onOpenTvAudioTrackDialog: _openTvAudioTrackDialog,
      onSelectAudioTrack: _selectAudioTrack,
      onOpenTvSpeedDialog: _openTvPlaybackSpeedDialog,
      onSelectSpeed: _selectPlaybackSpeed,
      onOpenTvQualityDialog: _openTvQualityDialog,
      onSelectQuality: _selectQuality,
      onPauseAutoHide: () => _controlsHideTimer?.cancel(),
      onResumeAutoHide: _scheduleControlsAutoHide,
    );
  }

  Widget _buildCenterPlayButton() => PlayerCenterPlayButton(
        isTv: widget.isTv,
        isPlaying: _isPlaying,
        playButtonFocusNode: _playButtonFocusNode,
        logsButtonFocusNode: _logsButtonFocusNode,
        progressFocusNode: _progressFocusNode,
        onTogglePlayPause: _togglePlayPause,
      );

  Widget _buildBottomProgressBar({
    required Duration effectivePos,
    required int totalMs,
    required bool showLoadingCover,
    required bool compact,
  }) {
    final canSeek = !_loading && _error == null;
    return PlayerBottomProgressBar(
      isTv: widget.isTv,
      compact: compact,
      showLoadingCover: showLoadingCover,
      canSeek: canSeek,
      effectivePos: effectivePos,
      duration: _duration,
      totalMs: totalMs,
      chapters: _chapters,
      hasRelatedVideos: _relatedVideos.isNotEmpty,
      showRelatedCarousel: _showRelatedCarousel,
      progressFocusNode: _progressFocusNode,
      logsButtonFocusNode: _logsButtonFocusNode,
      playButtonFocusNode: _playButtonFocusNode,
      formatDuration: _formatDuration,
      onTogglePlayPause: _togglePlayPause,
      onTvSeekBy: _tvSeekBy,
      onOpenRelatedCarousel: _openRelatedCarousel,
      onOpenChaptersSheet: _openChaptersSheet,
      onSeekStart: (v) {
        _controlsHideTimer?.cancel();
        _seekFromPosition = _position;
        _watchTracker.onSeekStart();
        setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
      },
      onSeekChanged: (v) {
        setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
      },
      onSeekEnd: (v) async {
        if (_loading || _error != null || _isExiting) {
          _cancelPendingSeek();
          return;
        }
        final target = Duration(milliseconds: v.round());
        final fromPos = _seekFromPosition ?? _position;
        _seekFromPosition = null;
        setState(() {
          _position = target;
          _dragSeekPosition = null;
        });
        await _backend.seek(target);
        _watchTracker.onSeekCommit(fromPos, target);
        _scheduleControlsAutoHide();
      },
    );
  }

  Widget _buildErrorOverlay({required bool compact}) => PlayerErrorOverlay(
        isTv: widget.isTv,
        compact: compact,
        error: _error!,
        onExit: _handleExit,
        onOpenDiagnostics: _openDiagnostics,
        onRetry: () => _loadAndPlay(refresh: true),
      );
}
