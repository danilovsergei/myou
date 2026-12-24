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
import '../ui/channel_screen.dart';
import '../ui/diagnostics_screen.dart';
import '../ui/linkified_text.dart';
import '../ui/playlist_videos_screen.dart';
import '../ui/related_videos_widgets.dart';
import '../ui/tv_focusable.dart';
import '../ui/video_chapters_widgets.dart';
import 'android_playback_pipeline.dart';
import 'player_backend.dart';
import 'player_lifecycle_coordinator.dart';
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
    } catch (_) {}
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
    if (_selectedStream?.formatId == option.formatId) return;
    final currentPos = _position;
    await _loadAndPlay(overrideStream: option, startAt: currentPos);
  }

  Future<void> _selectAudioTrack(AudioTrackOption track) async {
    if (_loading || _isExiting || _selectedAudioTrack?.formatId == track.formatId) return;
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
    final selected = await showDialog<AudioTrackOption>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E24),
        title: const Text(
          'Audio Track',
          style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 280,
            maxWidth: 420,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: _audioTracks.map((track) {
                final isActive = track.formatId == _selectedAudioTrack?.formatId;
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: TvFocusable(
                    autoFocus: isActive,
                    borderRadius: BorderRadius.circular(8),
                    normalBackgroundColor: const Color(0xFF2A2A32),
                    focusedBackgroundColor: const Color(0xFF0D7FF2),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    onTap: () => Navigator.of(dialogContext).pop(track),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            track.displayLabel,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (isActive)
                          const Icon(Icons.check, color: Colors.white, size: 18),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
    );
    if (selected != null) {
      await _selectAudioTrack(selected);
    }
    if (mounted) {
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
    final selected = await showDialog<double>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('tv_playback_speed_dialog'),
        backgroundColor: const Color(0xFF1E1E24),
        title: const Text(
          'Playback Speed',
          style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 240,
            maxWidth: 360,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: kPlaybackSpeedOptions.map((speed) {
                final isActive = speed == _playbackSpeed;
                final formatted = formatPlaybackSpeed(speed);
                final label = _playbackSpeedMenuLabel(speed);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: TvFocusable(
                    key: Key('tv_speed_item_$formatted'),
                    autoFocus: isActive,
                    borderRadius: BorderRadius.circular(8),
                    normalBackgroundColor: const Color(0xFF2A2A32),
                    focusedBackgroundColor: const Color(0xFF0D7FF2),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    onTap: () => Navigator.of(dialogContext).pop(speed),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (isActive) const Icon(Icons.check, color: Colors.white, size: 18),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ),
      ),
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
      backgroundColor: const Color(0xFF18181F),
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
    final selected = await showDialog<VideoChapter>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        key: const Key('tv_chapters_dialog'),
        backgroundColor: const Color(0xFF1E1E24),
        title: Text(
          'Chapters (${_chapters.length})',
          style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
        ),
        content: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 320,
            maxWidth: 520,
            maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
          ),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (int i = 0; i < _chapters.length; i++)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: TvFocusable(
                      key: Key('tv_chapter_item_$i'),
                      autoFocus: i == activeIndex || (activeIndex == -1 && i == 0),
                      borderRadius: BorderRadius.circular(8),
                      normalBackgroundColor:
                          i == activeIndex ? const Color(0x33FF0033) : const Color(0xFF2A2A32),
                      focusedBackgroundColor: const Color(0xFF0D7FF2),
                      focusedBorderColor: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                      onTap: () => Navigator.of(dialogContext).pop(_chapters[i]),
                      child: Row(
                        children: [
                          Text(
                            formatChapterTimestamp(_chapters[i].startSeconds),
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              _chapters[i].title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w600,
                                fontSize: 15,
                              ),
                            ),
                          ),
                          if (i == activeIndex)
                            const Icon(Icons.check, color: Colors.white, size: 18),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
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
    } catch (_) {}
    try {
      await _backend.stop();
    } catch (_) {}
    try {
      await _mediaBridge.stop();
    } catch (_) {}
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
        backgroundColor: isPortraitPhone ? const Color(0xFF0F0F0F) : Colors.black,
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
            child: CircularProgressIndicator(color: Color(0xFFFF0033)),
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
    final settings = widget.settingsService!;
    return AnimatedBuilder(
      animation: settings,
      builder: (context, _) {
        if (!settings.showPlayerDiagnostics || _error != null) {
          return const SizedBox.shrink();
        }
        final videoHeight = _backend is DiagnosticsAwarePlayerBackend
            ? (_backend as DiagnosticsAwarePlayerBackend).videoHeight
            : null;
        final h = (videoHeight != null && videoHeight > 0)
            ? videoHeight
            : _selectedStream?.height;
        final badge = AndroidPlaybackPipeline.formatDiagnosticsBadge(
          configuredPipeline: _effectiveAndroidPipeline,
          hwdecCurrent: _activeHwdec,
          currentVo: _activeVo,
          videoCodec: _activeVideoCodec,
          droppedFrames: _droppedFrames,
          isAndroid: _isAndroid,
        );
        final topInset = compact
            ? (controlsVisible ? 52.0 : 8.0)
            : MediaQuery.paddingOf(context).top + (controlsVisible ? 64.0 : 16.0);
        Text diagText(String text, Color color, {FontWeight weight = FontWeight.normal}) => Text(
              text,
              style: TextStyle(
                color: color,
                fontWeight: weight,
                fontSize: 11,
                fontFamily: 'monospace',
              ),
            );
        final segments = <Widget>[
          if (h != null && h > 0)
            diagText('${h}p', Colors.white, weight: FontWeight.bold),
          diagText(badge.codecLabel, Colors.white70, weight: FontWeight.bold),
          diagText(
            badge.decoderLabel,
            badge.decoderLabel == 'SW' ? const Color(0xFFF59E0B) : const Color(0xFF00E676),
            weight: FontWeight.bold,
          ),
          diagText(badge.voLabel, Colors.grey[300]!),
          diagText(badge.dropsLabel, Colors.grey[400]!),
        ];
        final children = <Widget>[];
        for (var i = 0; i < segments.length; i++) {
          if (i > 0) {
            children.add(const SizedBox(width: 6));
            children.add(Text('•', style: TextStyle(color: Colors.grey[500], fontSize: 11)));
            children.add(const SizedBox(width: 6));
          }
          children.add(segments[i]);
        }
        return Positioned(
          top: topInset,
          left: compact ? 8 : 16,
          right: compact ? 8 : 16,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.topLeft,
              child: Container(
                key: const Key('player_diagnostics_pill'),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 10,
                  vertical: compact ? 4 : 5,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.white24),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: children,
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildPortraitLikePill() {
    final isLiked = _likeInfo.status == VideoLikeStatus.like;
    final isDisliked = _likeInfo.status == VideoLikeStatus.dislike;
    final countText = _likeInfo.displayLikeCount;

    return Row(
      children: [
        Container(
          key: const Key('portrait_like_dislike_pill'),
          decoration: BoxDecoration(
            color: const Color(0xFF18181F),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white12),
          ),
          child: Material(
            color: Colors.transparent,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: isLiked ? 'Unlike' : 'Like',
                  child: InkWell(
                    key: const Key('portrait_like_button'),
                    borderRadius: const BorderRadius.horizontal(left: Radius.circular(20)),
                    onTap: () => _toggleLikeStatus(VideoLikeStatus.like),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isLiked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
                              color: Colors.white,
                              size: 19,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              countText.isNotEmpty ? countText : 'Like',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Container(width: 1, height: 22, color: Colors.white12),
                Tooltip(
                  message: isDisliked ? 'Remove dislike' : 'Dislike',
                  child: InkWell(
                    key: const Key('portrait_dislike_button'),
                    borderRadius: const BorderRadius.horizontal(right: Radius.circular(20)),
                    onTap: () => _toggleLikeStatus(VideoLikeStatus.dislike),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Icon(
                          isDisliked ? Icons.thumb_down_rounded : Icons.thumb_down_outlined,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPortraitDetailsPanel() {
    final formattedDate = formatUploadDate(_uploadDate);
    final channelInitial = _channel.isNotEmpty ? _channel[0].toUpperCase() : 'C';
    final canOpenChannel = _channelId.isNotEmpty;
    final activeChapterIndex = VideoChapter.activeIndexAt(
      _chapters,
      _dragSeekPosition ?? _tvPendingSeek ?? _position,
    );

    return SingleChildScrollView(
      key: const Key('portrait_video_details'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _title,
            key: const Key('portrait_video_title'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Material(
                  color: const Color(0xFF18181F),
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    key: const Key('portrait_channel_button'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: canOpenChannel ? _openAuthorChannel : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: const Color(0xFFFF0033),
                            child: Text(
                              channelInitial,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _channel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (canOpenChannel)
                                  Text(
                                    'View channel videos',
                                    style: TextStyle(color: Colors.grey[400], fontSize: 12),
                                  ),
                              ],
                            ),
                          ),
                          if (canOpenChannel) ...[
                            const Icon(Icons.video_library_outlined, color: Colors.white70, size: 20),
                            const SizedBox(width: 4),
                            const Icon(Icons.chevron_right, color: Colors.white54, size: 20),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: const Color(0xFF18181F),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: const BorderSide(color: Colors.white12),
                ),
                child: IconButton(
                  key: const Key('portrait_share_button'),
                  onPressed: _handlePortraitShare,
                  tooltip: 'Share',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(Icons.share_outlined, color: Colors.white, size: 20),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildPortraitLikePill(),
          const SizedBox(height: 14),
          if (_chapters.isNotEmpty) ...[
            PortraitChaptersSection(
              chapters: _chapters,
              activeIndex: activeChapterIndex,
              onSelectChapter: _seekToChapter,
            ),
            const SizedBox(height: 14),
          ],
          Container(
            key: const Key('portrait_description_card'),
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF18181F),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (formattedDate.isNotEmpty) ...[
                  Text(
                    'Uploaded $formattedDate',
                    key: const Key('portrait_upload_date'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (_description.isNotEmpty)
                  LinkifiedSelectableText(
                    key: const Key('portrait_video_description'),
                    text: _description,
                    onTapLink: _handleDescriptionLinkTap,
                    style: TextStyle(color: Colors.grey[300], fontSize: 13, height: 1.45),
                  )
                else
                  SelectableText(
                    _loading ? 'Loading description...' : 'No description available.',
                    key: const Key('portrait_video_description'),
                    style: TextStyle(color: Colors.grey[500], fontSize: 13, height: 1.45),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          PortraitRelatedVideosSection(
            videos: _relatedVideos,
            loading: _relatedLoading,
            error: _relatedError,
            onRetry: () => _loadRelatedVideos(refresh: true),
            onSelectVideo: _openRelatedVideo,
          ),
        ],
      ),
    );
  }

  Widget _buildLoadingThumbnailCover() {
    return Container(
      key: const Key('player_loading_cover'),
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.video.thumbnailUrl.isNotEmpty)
            Image.network(
              widget.video.thumbnailUrl,
              key: const Key('player_loading_thumbnail'),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          Container(color: Colors.black.withValues(alpha: 0.45)),
          const Center(
            child: CircularProgressIndicator(color: Color(0xFFFF0033)),
          ),
        ],
      ),
    );
  }

  Widget _buildAudioTrackPillContent(AudioTrackOption track) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.audiotrack, color: Colors.white, size: 14),
        if (track.shortCode.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text(
            track.shortCode,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildTopBar({required bool showLoadingCover, required bool compact}) {
    final showChaptersButton = widget.isTv && _chapters.isNotEmpty;
    final showAudioTrackPicker = _audioTracks.length > 1 &&
        _selectedAudioTrack != null &&
        (_selectedStream == null || !_selectedStream!.hasAudio);
    final showSpeedPicker = !_isLive && !_loading && _selectedStream != null;
    final tvTopNodes = <FocusNode>[
      _backButtonFocusNode,
      _logsButtonFocusNode,
      if (showChaptersButton) _chaptersButtonFocusNode,
      if (showAudioTrackPicker) _audioTrackButtonFocusNode,
      if (showSpeedPicker) _speedButtonFocusNode,
    ];
    VoidCallback? tvFocusLeft(FocusNode node) {
      final idx = tvTopNodes.indexOf(node);
      if (idx <= 0) return null;
      return () => tvTopNodes[idx - 1].requestFocus();
    }
    VoidCallback? tvFocusRight(FocusNode node) {
      final idx = tvTopNodes.indexOf(node);
      if (idx < 0 || idx >= tvTopNodes.length - 1) return null;
      return () => tvTopNodes[idx + 1].requestFocus();
    }
    VoidCallback tvFocusDown() =>
        () => (showLoadingCover ? _progressFocusNode : _playButtonFocusNode).requestFocus();

    final isCustomSpeed = _playbackSpeed != kDefaultPlaybackSpeed;
    final speedColor = isCustomSpeed ? const Color(0xFF38BDF8) : Colors.white;
    final speedBorderColor = isCustomSpeed ? const Color(0xFF38BDF8) : Colors.white24;
    final speedLabel = formatPlaybackSpeed(_playbackSpeed);
    final speedPillContent = (!widget.isTv && compact)
        ? Text(
            speedLabel,
            style: TextStyle(color: speedColor, fontSize: 12, fontWeight: FontWeight.bold),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.speed_rounded, color: speedColor, size: 15),
              const SizedBox(width: 4),
              Text(
                speedLabel,
                style: TextStyle(color: speedColor, fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ],
          );

    final pillPadding = EdgeInsets.symmetric(
      horizontal: compact ? 8 : 10,
      vertical: compact ? 5 : 6,
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0.8),
              Colors.transparent,
            ],
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          compact ? 4 : 12,
          compact ? 4 : MediaQuery.paddingOf(context).top + 8,
          compact ? 6 : 12,
          compact ? 8 : 16,
        ),
        child: Row(
          children: [
            if (widget.isTv)
              TvFocusable(
                key: const Key('player_back_button'),
                focusNode: _backButtonFocusNode,
                onRight: tvFocusRight(_backButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(24),
                focusedBorderColor: Colors.white,
                padding: const EdgeInsets.all(8),
                onTap: _handleExit,
                child: const Icon(Icons.arrow_back, color: Colors.white),
              )
            else
              IconButton(
                key: const Key('player_back_button'),
                onPressed: _handleExit,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                tooltip: 'Back to videos',
              ),
            SizedBox(width: compact ? 4 : 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    _title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    _channel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  ),
                ],
              ),
            ),
            if (widget.isTv)
              TvFocusable(
                key: const Key('player_logs_button'),
                focusNode: _logsButtonFocusNode,
                onLeft: tvFocusLeft(_logsButtonFocusNode),
                onRight: tvFocusRight(_logsButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(24),
                focusedBorderColor: Colors.white,
                padding: const EdgeInsets.all(8),
                onTap: _openDiagnostics,
                child: const Icon(Icons.bug_report_outlined, color: Colors.white),
              )
            else
              IconButton(
                key: const Key('player_logs_button'),
                onPressed: _openDiagnostics,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                icon: const Icon(Icons.bug_report_outlined, color: Colors.white),
                tooltip: 'Diagnostics & Logs',
              ),
            if (showChaptersButton) ...[
              SizedBox(width: compact ? 4 : 6),
              TvFocusable(
                key: const Key('player_chapters_button'),
                focusNode: _chaptersButtonFocusNode,
                onLeft: tvFocusLeft(_chaptersButtonFocusNode),
                onRight: tvFocusRight(_chaptersButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(16),
                normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                normalBorderColor: Colors.white24,
                focusedBorderColor: Colors.white,
                padding: pillPadding,
                onTap: _openTvChaptersDialog,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.list_rounded, color: Colors.white, size: 15),
                    SizedBox(width: 4),
                    Text(
                      'Chapters',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (showAudioTrackPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (widget.isTv)
                TvFocusable(
                  key: const Key('player_audio_track_button'),
                  focusNode: _audioTrackButtonFocusNode,
                  onLeft: tvFocusLeft(_audioTrackButtonFocusNode),
                  onRight: tvFocusRight(_audioTrackButtonFocusNode),
                  onDown: tvFocusDown(),
                  borderRadius: BorderRadius.circular(16),
                  normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                  normalBorderColor: Colors.white24,
                  focusedBorderColor: Colors.white,
                  padding: pillPadding,
                  onTap: _openTvAudioTrackDialog,
                  child: _buildAudioTrackPillContent(_selectedAudioTrack!),
                )
              else
                PopupMenuButton<AudioTrackOption>(
                  key: const Key('player_audio_track_button'),
                  tooltip: 'Audio track',
                  color: const Color(0xFF1E1E24),
                  onSelected: _selectAudioTrack,
                  itemBuilder: (_) => _audioTracks
                      .map(
                        (track) => PopupMenuItem<AudioTrackOption>(
                          value: track,
                          child: Text(
                            track.displayLabel,
                            style: TextStyle(
                              color: track.formatId == _selectedAudioTrack?.formatId
                                  ? const Color(0xFFFF0033)
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: pillPadding,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: _buildAudioTrackPillContent(_selectedAudioTrack!),
                  ),
                ),
            ],
            if (showSpeedPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (widget.isTv)
                TvFocusable(
                  key: const Key('player_speed_button'),
                  focusNode: _speedButtonFocusNode,
                  onLeft: tvFocusLeft(_speedButtonFocusNode),
                  onRight: tvFocusRight(_speedButtonFocusNode),
                  onDown: tvFocusDown(),
                  borderRadius: BorderRadius.circular(16),
                  normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                  normalBorderColor: speedBorderColor,
                  focusedBorderColor: Colors.white,
                  padding: pillPadding,
                  onTap: _openTvPlaybackSpeedDialog,
                  child: speedPillContent,
                )
              else
                PopupMenuButton<double>(
                  key: const Key('player_speed_button'),
                  tooltip: 'Playback speed',
                  color: const Color(0xFF1E1E24),
                  onOpened: () => _controlsHideTimer?.cancel(),
                  onCanceled: _scheduleControlsAutoHide,
                  onSelected: _selectPlaybackSpeed,
                  itemBuilder: (_) => kPlaybackSpeedOptions
                      .map(
                        (speed) => PopupMenuItem<double>(
                          value: speed,
                          child: Text(
                            _playbackSpeedMenuLabel(speed),
                            style: TextStyle(
                              color: speed == _playbackSpeed
                                  ? const Color(0xFFFF0033)
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: pillPadding,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: speedBorderColor),
                    ),
                    child: speedPillContent,
                  ),
                ),
            ],
            if (_streams.length > 1 && _selectedStream != null) ...[
              SizedBox(width: compact ? 4 : 6),
              PopupMenuButton<VideoStreamOption>(
                key: const Key('player_quality_button'),
                color: const Color(0xFF1E1E24),
                onSelected: _selectQuality,
                itemBuilder: (_) => _streams
                    .map(
                      (s) => PopupMenuItem<VideoStreamOption>(
                        value: s,
                        child: Text(
                          '${s.height}p',
                          style: TextStyle(
                            color: s.formatId == _selectedStream?.formatId
                                ? const Color(0xFFFF0033)
                                : Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                    .toList(),
                child: Container(
                  padding: pillPadding,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white24),
                  ),
                  child: Text(
                    '${_selectedStream!.height}p',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCenterPlayButton() {
    final icon = Icon(
      _isPlaying ? Icons.pause : Icons.play_arrow,
      color: Colors.white,
      size: widget.isTv ? 46 : 38,
    );

    if (widget.isTv) {
      return Center(
        child: TvFocusable(
          key: const Key('player_play_pause_button'),
          focusNode: _playButtonFocusNode,
          autoFocus: true,
          onUp: () => _logsButtonFocusNode.requestFocus(),
          onDown: () => _progressFocusNode.requestFocus(),
          borderRadius: BorderRadius.circular(100),
          normalBackgroundColor: Colors.black.withValues(alpha: 0.65),
          normalBorderColor: Colors.white24,
          focusedBackgroundColor: const Color(0xFF0D7FF2),
          focusedBorderColor: Colors.white,
          focusedBorderWidth: 3.0,
          scaleFactor: 1.12,
          padding: const EdgeInsets.all(18),
          onTap: _togglePlayPause,
          child: icon,
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.black.withValues(alpha: 0.6),
        shape: const CircleBorder(),
        child: IconButton(
          key: const Key('player_play_pause_button'),
          onPressed: _togglePlayPause,
          padding: const EdgeInsets.all(16),
          icon: icon,
        ),
      ),
    );
  }

  Widget _buildBottomProgressBar({
    required Duration effectivePos,
    required int totalMs,
    required bool showLoadingCover,
    required bool compact,
  }) {
    final progress = (effectivePos.inMilliseconds / totalMs).clamp(0.0, 1.0);
    final canSeek = !_loading && _error == null;
    final activeChapterIndex = VideoChapter.activeIndexAt(_chapters, effectivePos);
    final activeChapter = activeChapterIndex >= 0 ? _chapters[activeChapterIndex] : null;
    final chapterMarkerFractions = computeChapterMarkerFractions(
      _chapters,
      Duration(milliseconds: totalMs),
    );
    final showUpNextButton = !compact && _relatedVideos.isNotEmpty && !_showRelatedCarousel;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Colors.black.withValues(alpha: 0.88),
              Colors.transparent,
            ],
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          widget.isTv ? 32 : 12,
          compact ? 8 : 16,
          widget.isTv ? 32 : 12,
          compact ? 6 : MediaQuery.paddingOf(context).bottom + (widget.isTv ? 24 : 12),
        ),
        child: widget.isTv
            ? TvFocusable(
                key: const Key('tv_progress_bar_focusable'),
                focusNode: _progressFocusNode,
                onUp: () => (showLoadingCover ? _logsButtonFocusNode : _playButtonFocusNode).requestFocus(),
                onDown: _relatedVideos.isNotEmpty ? _openRelatedCarousel : null,
                onLeft: () => _tvSeekBy(-10),
                onRight: () => _tvSeekBy(10),
                onTap: _togglePlayPause,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                normalBackgroundColor: Colors.black.withValues(alpha: 0.45),
                normalBorderColor: Colors.white12,
                focusedBackgroundColor: Colors.black.withValues(alpha: 0.85),
                focusedBorderColor: const Color(0xFF0D7FF2),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (activeChapter != null) ...[
                      Text(
                        '${formatChapterTimestamp(activeChapter.startSeconds)} • ${activeChapter.title}',
                        key: const Key('tv_active_chapter_label'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                    ],
                    ChapterProgressBar(
                      progress: progress,
                      markerFractions: chapterMarkerFractions,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          _formatDuration(effectivePos),
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                        Text(
                          _formatDuration(_duration),
                          style: TextStyle(color: Colors.grey[300], fontSize: 13),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_chapters.isNotEmpty || showUpNextButton)
                    Padding(
                      padding: EdgeInsets.only(bottom: compact ? 2 : 4),
                      child: Row(
                        children: [
                          if (_chapters.isNotEmpty)
                            Expanded(
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: Material(
                                  color: Colors.black.withValues(alpha: 0.65),
                                  borderRadius: BorderRadius.circular(14),
                                  child: InkWell(
                                    key: const Key('player_chapter_chip'),
                                    borderRadius: BorderRadius.circular(14),
                                    onTap: canSeek ? _openChaptersSheet : null,
                                    child: Padding(
                                      padding: EdgeInsets.symmetric(
                                        horizontal: compact ? 8 : 10,
                                        vertical: compact ? 3 : 4,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.list_rounded,
                                            color: Colors.white70,
                                            size: 14,
                                          ),
                                          const SizedBox(width: 4),
                                          Flexible(
                                            child: Text(
                                              activeChapter?.title ?? 'Chapters (${_chapters.length})',
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontSize: compact ? 11 : 12,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 2),
                                          const Icon(
                                            Icons.chevron_right_rounded,
                                            color: Colors.white70,
                                            size: 15,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            const Spacer(),
                          if (_chapters.isNotEmpty && showUpNextButton)
                            const SizedBox(width: 8),
                          if (showUpNextButton)
                            TextButton.icon(
                              key: const Key('fullscreen_up_next_button'),
                              onPressed: _openRelatedCarousel,
                              style: TextButton.styleFrom(
                                backgroundColor: Colors.black.withValues(alpha: 0.65),
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
                              label: const Text('Up next', style: TextStyle(fontSize: 12)),
                            ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      Text(
                        _formatDuration(effectivePos),
                        style: const TextStyle(color: Colors.white, fontSize: 12),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            activeTrackColor: const Color(0xFFFF0033),
                            inactiveTrackColor: Colors.white24,
                            thumbColor: const Color(0xFFFF0033),
                            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                            trackShape: ChapterSliderTrackShape(
                              markerFractions: chapterMarkerFractions,
                            ),
                            trackHeight: 3,
                          ),
                          child: Slider(
                            value: effectivePos.inMilliseconds.toDouble().clamp(0, totalMs.toDouble()),
                            min: 0,
                            max: totalMs.toDouble(),
                            onChangeStart: !canSeek
                                ? null
                                : (v) {
                                    _controlsHideTimer?.cancel();
                                    _seekFromPosition = _position;
                                    _watchTracker.onSeekStart();
                                    setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
                                  },
                            onChanged: !canSeek
                                ? null
                                : (v) {
                                    setState(() => _dragSeekPosition = Duration(milliseconds: v.round()));
                                  },
                            onChangeEnd: !canSeek
                                ? null
                                : (v) async {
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
                          ),
                        ),
                      ),
                      Text(
                        _formatDuration(_duration),
                        style: TextStyle(color: Colors.grey[300], fontSize: 12),
                      ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }

  Widget _buildErrorOverlay({required bool compact}) {
    return Container(
      color: Colors.black,
      padding: EdgeInsets.all(compact ? 12 : 24),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, color: const Color(0xFFFF5252), size: compact ? 32 : 44),
                SizedBox(height: compact ? 8 : 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: compact ? 12 : 14),
                ),
                SizedBox(height: compact ? 12 : 20),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton(
                      onPressed: _handleExit,
                      child: const Text('Back'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _openDiagnostics,
                      icon: const Icon(Icons.bug_report_outlined, size: 18),
                      label: const Text('Logs'),
                    ),
                    ElevatedButton.icon(
                      onPressed: () => _loadAndPlay(refresh: true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF0033),
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
