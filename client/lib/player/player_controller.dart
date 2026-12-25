import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../services/app_settings_service.dart';
import '../services/log_service.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import 'android_playback_pipeline.dart';
import 'player_backend.dart';
import 'player_engagement_controller.dart';
import 'player_lifecycle_coordinator.dart';
import 'player_playback_session.dart';
import 'player_seek_controller.dart';
import 'player_state.dart';
import 'player_subtitle_controller.dart';
import 'watch_progress_tracker.dart';

enum _ControllerPhase { initial, started, exiting, disposed }

class _PlayerSessionHostAdapter implements PlayerSessionHost {
  final PlayerController _ctrl;
  const _PlayerSessionHostAdapter(this._ctrl);

  @override
  bool get isSessionActive => _ctrl._isActive();

  @override
  void notifySessionChanged() => _ctrl._notify();

  @override
  void onSessionLoadStarted() => _ctrl._onSessionLoadStarted();

  @override
  void onSessionPlaybackReady() => _ctrl._onSessionPlaybackReady();

  @override
  void onSessionLoadFailed() => _ctrl._onSessionLoadFailed();

  @override
  void onSessionControlInteraction() => _ctrl.scheduleControlsAutoHide();
}

class PlayerController extends ChangeNotifier {
  final RecommendedVideo video;
  final ProxyClient proxyClient;
  final VoidCallback? _onExitRequested;
  final Future<void> Function(bool enabled)? _onSetWakelock;
  final Duration _resumeCoverTimeout;

  final PlayerBackend backend;
  late final MediaServiceBridge _mediaBridge;
  late final PlayerLifecycleCoordinator lifecycleCoordinator;
  late final PlayerEngagementController engagement;
  late final PlayerSeekController seek;
  late final PlayerSubtitleController subtitles;
  late final PlayerPlaybackSession session;
  late final WatchProgressTracker _watchTracker;
  late final bool _tracksFirstFrame;
  final ValueNotifier<Duration> positionListenable = ValueNotifier<Duration>(Duration.zero);
  final List<VoidCallback> _cleanup = [];

  PlayerDiagnostics _diagnostics = const PlayerDiagnostics();
  Timer? _resumeCoverTimer;
  late bool _awaitingFirstFrame;
  bool _awaitingVideoReenableFrame = false;
  Duration? _firstPostLoadPosition;

  Future<void> _diagnosticsInFlight = Future<void>.value();
  bool _diagnosticsRunning = false;
  Future<void>? _exitCleanupFuture;
  int _togglePlaySeq = 0;

  Timer? _controlsHideTimer;
  bool _isTv;
  _ControllerPhase _phase = _ControllerPhase.initial;
  bool _controlsVisible = true;
  bool _autoHideSuspended = false;
  bool _buffering = false;
  bool _isPlaying = false;

  PlayerController({
    required this.video,
    required this.proxyClient,
    AppSettingsService? settingsService,
    required bool isTv,
    Duration? initialPosition,
    required PlayerBackend playerBackend,
    MediaServiceBridge? mediaServiceBridge,
    bool? isAndroid,
    PlayerTiming timing = const PlayerTiming(),
    void Function(String message)? onShowMessage,
    VoidCallback? onExitRequested,
    Future<void> Function(bool enabled)? onSetWakelock,
  }) : backend = playerBackend,
       _isTv = isTv,
       _onExitRequested = onExitRequested,
       _onSetWakelock = onSetWakelock,
       _resumeCoverTimeout = timing.resumeCoverTimeout {
    engagement = PlayerEngagementController(
      videoId: video.id,
      proxyClient: proxyClient,
      onChanged: _notify,
      onShowMessage: onShowMessage,
    );
    final resolvedIsAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);

    final ownsMediaBridge = mediaServiceBridge == null;
    _mediaBridge = mediaServiceBridge ?? MediaServiceBridge(enabled: !_isTv && resolvedIsAndroid);
    if (ownsMediaBridge) _cleanup.add(_mediaBridge.dispose);

    _tracksFirstFrame = backend.tracksFirstFrame;
    _awaitingFirstFrame = _tracksFirstFrame;

    final effectiveVideo = proxyClient.watchProgress.applyTo(video);
    final initialPos = initialPosition ?? effectiveVideo.effectiveResumePosition;
    final hasInitialPos = initialPos != null && initialPos > Duration.zero;
    positionListenable.value = hasInitialPos ? initialPos : backend.position;
    final initialDuration = effectiveVideo.durationSeconds != null
        ? Duration(seconds: effectiveVideo.durationSeconds!)
        : backend.duration;

    lifecycleCoordinator = PlayerLifecycleCoordinator(
      isAndroid: resolvedIsAndroid,
      backend: backend,
      allowBackgroundAudio: !_isTv,
      initialPipeline: AndroidPlaybackPipeline.directSurface,
      onSetScreenWakelock: _setWakelock,
      backgroundVideoDisableDelay: timing.backgroundVideoDisableDelay,
      onWillReenableVideo: _handleWillReenableVideo,
    );

    _watchTracker = WatchProgressTracker(
      videoId: video.id,
      duration: initialDuration,
      initialPosition: hasInitialPos ? initialPos : Duration.zero,
      isLive: video.isLive,
      startThreshold: timing.watchStartThreshold,
      heartbeatInterval: timing.watchHeartbeatInterval,
      onReport: ({required videoId, required payload}) =>
          proxyClient.reportWatchProgress(videoId: videoId, payload: payload),
    );

    seek = PlayerSeekController(
      backend: backend,
      watchTracker: _watchTracker,
      positionListenable: positionListenable,
      canSeek: () => session.canSeek && _isActive(),
      onChanged: _notify,
      onSeekInteractionChanged: (active) {
        if (active) {
          _controlsVisible = true;
          pauseControlsAutoHide();
        } else {
          scheduleControlsAutoHide();
        }
      },
    );

    subtitles = PlayerSubtitleController(
      videoId: video.id,
      proxyClient: proxyClient,
      settingsService: settingsService,
      onShowMessage: onShowMessage,
    );

    session = PlayerPlaybackSession(
      video: video,
      proxyClient: proxyClient,
      settingsService: settingsService,
      backend: backend,
      lifecycleCoordinator: lifecycleCoordinator,
      positionListenable: positionListenable,
      watchTracker: _watchTracker,
      initialAnchor: hasInitialPos ? initialPos : Duration.zero,
      initialDuration: initialDuration,
      timing: timing,
      host: _PlayerSessionHostAdapter(this),
      subtitles: subtitles,
    );
  }

  PlayerDiagnostics get diagnostics => _diagnostics;
  bool get isTv => _isTv;
  bool get isExiting => _phase == _ControllerPhase.exiting || _phase == _ControllerPhase.disposed;
  bool get controlsVisible => _controlsVisible;
  bool get buffering => _buffering;
  bool get isPlaying => _isPlaying;

  bool get showLoadingCover => (session.loading || _awaitingFirstFrame) && session.error == null;
  bool get effectiveControlsVisible =>
      _controlsVisible || !_isPlaying || showLoadingCover || session.error != null;

  bool _isActive() => _phase != _ControllerPhase.disposed && _phase != _ControllerPhase.exiting;

  void _onSessionLoadStarted() {
    seek.cancelPendingSeek(notify: false);
    _resetCoverForLoad();
    _controlsVisible = true;
    _buffering = false;
  }

  void _onSessionPlaybackReady() {
    unawaited(refreshLiveDiagnostics(logSummary: true));
    scheduleControlsAutoHide();
  }

  void _onSessionLoadFailed() {
    _clearCoverOnError();
    pauseControlsAutoHide();
    seek.cancelPendingSeek(notify: false);
    _setWakelock(false);
    _buffering = false;
    _isPlaying = false;
    if (!_isTv && !isExiting) {
      unawaited(_mediaBridge.stop());
    }
  }

  void start() {
    if (_phase != _ControllerPhase.initial) return;
    _phase = _ControllerPhase.started;
    if (lifecycleCoordinator.isAndroid) {
      backend.setAndroidHwdec(session.effectiveAndroidPipeline.hwdec);
    }
    _bindStreams();
    final startAt = session.loadStartAnchor > Duration.zero ? session.loadStartAnchor : null;
    unawaited(
      session.loadAndPlay(startAt: startAt).catchError((Object e) {
        LogService.instance.log('[MYOU_PLAYER] initial loadAndPlay failed: $e');
      }),
    );
    unawaited(engagement.loadRelatedVideos());
    if (!_isTv) {
      unawaited(engagement.loadLikeStatus());
    }
  }

  void updateIsTv(bool value) {
    if (!_isActive() || _isTv == value) return;
    _isTv = value;
    lifecycleCoordinator.setAllowBackgroundAudio(!value);
    _mediaBridge.setEnabled(!value && lifecycleCoordinator.isAndroid);
    if (!value && _phase == _ControllerPhase.started) {
      unawaited(engagement.loadLikeStatus());
    }
    _notify();
  }

  void showControls({bool notify = true}) {
    if (_controlsVisible) return;
    _controlsVisible = true;
    if (notify) _notify();
  }

  void hideControls() {
    if (!_controlsVisible) return;
    _controlsVisible = false;
    _notify();
  }

  void toggleControls() {
    _controlsVisible = !_controlsVisible;
    if (_controlsVisible) {
      unawaited(refreshLiveDiagnostics());
      scheduleControlsAutoHide();
    } else {
      pauseControlsAutoHide();
    }
    _notify();
  }

  void setControlsAutoHideSuspended(bool suspended) {
    _autoHideSuspended = suspended;
    if (suspended) {
      pauseControlsAutoHide();
    } else {
      scheduleControlsAutoHide();
    }
  }

  void pauseControlsAutoHide() {
    _controlsHideTimer?.cancel();
    _controlsHideTimer = null;
  }

  void scheduleControlsAutoHide() {
    _controlsHideTimer?.cancel();
    _controlsHideTimer = null;
    if (!_isPlaying || _autoHideSuspended || !_isActive()) return;
    _controlsHideTimer = Timer(const Duration(seconds: 4), () {
      if (_isActive() &&
          _isPlaying &&
          !seek.isDragSeeking &&
          seek.tvPendingSeek == null &&
          !_autoHideSuspended) {
        hideControls();
      }
    });
  }

  void _notify() {
    if (_phase != _ControllerPhase.disposed) {
      notifyListeners();
    }
  }

  void _setWakelock(bool enabled) {
    final hook = _onSetWakelock;
    if (hook == null && kIsWeb) return;
    try {
      final fut = hook != null
          ? hook(enabled)
          : (enabled ? WakelockPlus.enable() : WakelockPlus.disable());
      unawaited(
        fut.catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] wakelock($enabled) failed: $e');
        }),
      );
    } catch (_) {
      // Wakelock channel/hook may be unavailable on unsupported hosts or headless tests.
    }
  }

  void _bindSub<T>(Stream<T> stream, void Function(T event) onData) {
    final sub = stream.listen(onData);
    _cleanup.add(
      () => unawaited(
        sub.cancel().catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] stream cancel failed: $e');
        }),
      ),
    );
  }

  void _bindStreams() {
    _bindSub(backend.playingStream, (playing) {
      if (!_isActive() || session.error != null) return;
      LogService.instance.log(
        '[MYOU_PLAYER] playing=$playing (pos=${positionListenable.value.inSeconds}s)',
      );
      _isPlaying = playing;
      _notify();
      if (playing) {
        scheduleControlsAutoHide();
        if (!lifecycleCoordinator.isBackgrounded) _setWakelock(true);
      } else {
        unawaited(refreshLiveDiagnostics());
        pauseControlsAutoHide();
        _setWakelock(false);
      }
      _watchTracker.onPlayingChanged(playing);
      if (!_isTv && !isExiting) {
        unawaited(
          _mediaBridge.startOrUpdate(
            title: session.title,
            channel: session.channel,
            isPlaying: playing,
          ),
        );
      }
    });

    _bindSub(backend.positionStream, (pos) {
      if (!_isActive() || seek.isSeeking || session.loading) return;
      final canLift =
          !_buffering &&
          _isPlaying &&
          session.error == null &&
          !lifecycleCoordinator.isBackgrounded;
      _onCoverPositionProgress(pos, canLift: canLift);
      session.resetAutoRetryIfProgressed(pos, canLift: canLift);
      positionListenable.value = pos;
      _watchTracker.onPositionTick(pos);
    });

    if (_tracksFirstFrame) {
      _bindSub(backend.firstFrameStream, _onFirstFrameEvent);
    }

    _bindSub(backend.aspectRatioStream, (ratio) {
      if (!_isActive()) return;
      _updateAspectRatio(ratio);
    });
    _bindSub(backend.mpvLogStream, (event) {
      if (!_isActive()) return;
      if (lifecycleCoordinator.isAndroid &&
          !lifecycleCoordinator.isSurfaceHidden &&
          !lifecycleCoordinator.isBackgrounded &&
          session.effectiveAndroidPipeline.supportsAutomaticFallback &&
          AndroidPlaybackPipeline.isDirectSurfaceFailureLog(event.prefix, event.text)) {
        unawaited(
          session
              .triggerDirectSurfaceFallback(
                reason: '${event.prefix}: ${event.text.trim()}',
                awaitingFirstFrame: _awaitingFirstFrame,
              )
              .catchError((Object e) {
                LogService.instance.log('[PIPELINE_FALLBACK] trigger failed: $e');
              }),
        );
      } else if (event.prefix == 'cplayer' && isFatalMpvOpenError(event.text)) {
        session.handleFatalPlaybackError(event.text.trim());
      }
    });

    _bindSub(backend.durationStream, (dur) {
      if (!_isActive() || dur <= Duration.zero) return;
      LogService.instance.log('[MYOU_PLAYER] duration=${dur.inSeconds}s');
      session.updateDuration(dur);
    });

    _bindSub(backend.bufferingStream, (isBuffering) {
      if (!_isActive() || session.error != null) return;
      LogService.instance.log(
        '[MYOU_PLAYER] buffering=$isBuffering (pos=${positionListenable.value.inSeconds}s)',
      );
      _buffering = isBuffering;
      _notify();
      _watchTracker.onBufferingChanged(isBuffering);
    });

    _bindSub(backend.errorStream, (err) {
      if (!_isActive() || err.trim().isEmpty) return;
      LogService.instance.log('[MYOU_PLAYER] errorStream: $err');
      if (!isFatalMpvOpenError(err)) return;
      session.handleFatalPlaybackError(err);
    });

    _bindSub(_mediaBridge.commands, (cmd) {
      if (!_isActive()) return;
      if (cmd == 'stop') {
        _onExitRequested?.call();
        return;
      }
      if (session.error != null) return;
      switch (cmd) {
        case 'play':
          unawaited(
            backend.play().catchError((Object e) {
              LogService.instance.log('[MYOU_PLAYER] mediaBridge play failed: $e');
            }),
          );
        case 'pause':
          unawaited(
            backend.pause().catchError((Object e) {
              LogService.instance.log('[MYOU_PLAYER] mediaBridge pause failed: $e');
            }),
          );
        case 'toggle':
          unawaited(togglePlayPause());
      }
    });
  }

  Future<void> togglePlayPause() async {
    if (!_isActive() || session.error != null || session.loading) return;
    final previousPlaying = _isPlaying;
    final seq = ++_togglePlaySeq;
    _isPlaying = !_isPlaying;
    _notify();
    scheduleControlsAutoHide();
    try {
      await backend.playOrPause();
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] togglePlayPause failed: $e');
      if (_isActive() && session.error == null && seq == _togglePlaySeq) {
        _isPlaying = previousPlaying;
        scheduleControlsAutoHide();
        _notify();
      }
    }
  }

  void _persistLocalWatchProgress({bool deferNotify = false}) {
    if (!session.hasLoadedPlayback || session.isLive) return;
    proxyClient.watchProgress.record(
      videoId: video.id,
      position: positionListenable.value,
      duration: session.duration,
      isLive: session.isLive,
      deferNotify: deferNotify,
    );
  }

  void handleAppLifecycleStateChanged(AppLifecycleState state) {
    final lifecycleFuture = lifecycleCoordinator.onAppLifecycleStateChanged(state).catchError((
      Object e,
    ) {
      LogService.instance.log('[MYOU_PLAYER] Lifecycle transition failed: $e');
    });
    unawaited(lifecycleFuture);
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.hidden ||
            state == AppLifecycleState.detached) &&
        !isExiting) {
      _watchTracker.onAppBackgrounded(willPause: _isTv);
    }
    if (state == AppLifecycleState.resumed && !isExiting && session.pendingResumePlay) {
      unawaited(
        lifecycleFuture
            .then((_) {
              if (!_isActive() || lifecycleCoordinator.isBackgrounded) return null;
              if (!session.consumePendingResumePlay()) return null;
              return backend.play();
            })
            .catchError((Object e) {
              LogService.instance.log('[MYOU_PLAYER] Resume play failed: $e');
            }),
      );
    }
  }

  void _teardownActiveWork() {
    pauseControlsAutoHide();
    seek.cancelTimers();
    session.cancelActiveTimers();
    engagement.dispose();
    _clearResumeCover();
    _awaitingFirstFrame = false;
    _setWakelock(false);
  }

  Future<void> _stopMediaBridgeSafely() async {
    try {
      await _mediaBridge.stop();
    } catch (_) {
      // Notification bridge may be unavailable on exit.
    }
  }

  Future<void> stopAndCleanupPlayback() async {
    if (isExiting) return;
    _phase = _ControllerPhase.exiting;
    _persistLocalWatchProgress();
    _watchTracker.onExit();
    _teardownActiveWork();
    final mediaStop = _stopMediaBridgeSafely();
    final exitDone = Completer<void>();
    _exitCleanupFuture = exitDone.future;
    try {
      try {
        await lifecycleCoordinator.detachForExit();
      } catch (_) {
        // Surface detach failure must not block exiting the player.
      }
      try {
        await backend.stop();
      } catch (_) {
        // Backend may already be stopped/disposed on exit.
      }
    } finally {
      _exitCleanupFuture = null;
      if (!exitDone.isCompleted) exitDone.complete();
    }
    await mediaStop;
  }

  @override
  void dispose() {
    if (_phase == _ControllerPhase.disposed) return;
    final wasExiting = _phase == _ControllerPhase.exiting;
    _phase = _ControllerPhase.disposed;
    _teardownActiveWork();
    if (!wasExiting) {
      _persistLocalWatchProgress(deferNotify: true);
      _watchTracker.onExit();
      unawaited(_stopMediaBridgeSafely());
    }
    session.cancelActiveTimers();
    _watchTracker.dispose();
    seek.dispose();
    subtitles.dispose();
    positionListenable.dispose();
    for (final fn in _cleanup.reversed) {
      fn();
    }
    _cleanup.clear();
    final pendingExit = !wasExiting && lifecycleCoordinator.isAndroid
        ? lifecycleCoordinator.detachForExit()
        : _exitCleanupFuture;
    if (pendingExit != null) {
      unawaited(
        pendingExit.catchError((_) {}).whenComplete(() {
          lifecycleCoordinator.dispose();
          return backend.dispose().catchError((Object e) {
            LogService.instance.log('[MYOU_PLAYER] backend dispose failed: $e');
          });
        }),
      );
    } else {
      lifecycleCoordinator.dispose();
      unawaited(
        backend.dispose().catchError((Object e) {
          LogService.instance.log('[MYOU_PLAYER] backend dispose failed: $e');
        }),
      );
    }
    super.dispose();
  }

  int? get resolvedVideoHeight {
    final videoHeight = backend.videoHeight;
    final fallbackHeight = session.selectedStream?.height;
    return (videoHeight != null && videoHeight > 0) ? videoHeight : fallbackHeight;
  }

  Future<void> refreshLiveDiagnostics({bool logSummary = false}) {
    if (!_isActive()) return Future<void>.value();
    if (_diagnosticsRunning) return _diagnosticsInFlight;
    _diagnosticsRunning = true;
    final fut = _doRefreshLiveDiagnostics(logSummary: logSummary).whenComplete(() {
      _diagnosticsRunning = false;
    });
    _diagnosticsInFlight = fut;
    return fut;
  }

  Future<void> _doRefreshLiveDiagnostics({bool logSummary = false}) async {
    final String? rawHwdec;
    final String? rawVo;
    final String? rawCodec;
    var parsedDrops = 0;
    try {
      rawHwdec = (await backend.getProperty('hwdec-current'))?.trim();
      rawVo = (await backend.getProperty('current-vo'))?.trim();
      rawCodec = (await backend.getProperty('video-codec'))?.trim();
      for (final prop in const ['vo-drop-frame-count', 'frame-drop-count']) {
        final val = (await backend.getProperty(prop))?.trim();
        final parsed = int.tryParse(val ?? '') ?? 0;
        if (parsed > parsedDrops) parsedDrops = parsed;
      }
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] refreshLiveDiagnostics failed: $e');
      return;
    }
    if (!_isActive()) return;
    final changed =
        _diagnostics.hwdec != rawHwdec ||
        _diagnostics.vo != rawVo ||
        _diagnostics.videoCodec != rawCodec ||
        _diagnostics.droppedFrames != parsedDrops;
    if (changed) {
      _diagnostics = PlayerDiagnostics(
        hwdec: rawHwdec,
        vo: rawVo,
        videoCodec: rawCodec,
        droppedFrames: parsedDrops,
        videoAspectRatio: _diagnostics.videoAspectRatio,
      );
      _notify();
    }
    if (changed || (logSummary && (rawHwdec != null || rawVo != null || rawCodec != null))) {
      final suffix = lifecycleCoordinator.isAndroid
          ? ' (configured=${session.effectiveAndroidPipeline.id})'
          : '';
      LogService.instance.log(
        '[HARDWARE_ACCELERATION] Active pipeline: vo=${rawVo ?? ''}, hwdec=${rawHwdec ?? ''}, codec=${rawCodec ?? ''}, drops=$parsedDrops$suffix',
      );
    }
  }

  void _updateAspectRatio(double ratio) {
    if ((ratio - _diagnostics.videoAspectRatio).abs() <= 0.005) return;
    _diagnostics = _diagnostics.copyWith(videoAspectRatio: ratio);
    _notify();
  }

  void _resetCoverForLoad() {
    _clearResumeCover();
    _firstPostLoadPosition = null;
    _awaitingFirstFrame = _tracksFirstFrame;
  }

  void _clearCoverOnError() {
    _clearResumeCover();
    _awaitingFirstFrame = false;
  }

  void _clearResumeCover() {
    _resumeCoverTimer?.cancel();
    _resumeCoverTimer = null;
    _awaitingVideoReenableFrame = false;
  }

  void _handleWillReenableVideo() {
    final canShowCover =
        session.error == null && !session.loading && (_isPlaying || session.pendingResumePlay);
    if (!_isActive() || !_tracksFirstFrame || !canShowCover) return;
    _resumeCoverTimer?.cancel();
    _firstPostLoadPosition = null;
    _awaitingFirstFrame = true;
    _awaitingVideoReenableFrame = true;
    _notify();
    _resumeCoverTimer = Timer(_resumeCoverTimeout, () {
      if (!_isActive() || !_awaitingVideoReenableFrame) return;
      LogService.instance.log('[MYOU_PLAYER] Resume first-frame cover timed out; lifting cover');
      _awaitingVideoReenableFrame = false;
      _awaitingFirstFrame = false;
      _notify();
    });
  }

  void _onFirstFrameEvent(bool ready) {
    if (!_isActive() || session.error != null) return;
    if (ready && _awaitingFirstFrame && !lifecycleCoordinator.isSurfaceHidden) {
      LogService.instance.log(
        '[MYOU_PLAYER] First frame ready (pos=${positionListenable.value.inMilliseconds}ms)',
      );
      _clearResumeCover();
      _awaitingFirstFrame = false;
      _notify();
      unawaited(refreshLiveDiagnostics(logSummary: true));
    } else if (!ready && !_awaitingFirstFrame) {
      _firstPostLoadPosition = null;
      _awaitingFirstFrame = true;
      _notify();
    }
  }

  void _onCoverPositionProgress(Duration pos, {required bool canLift}) {
    if (!_isActive() ||
        !_awaitingFirstFrame ||
        _awaitingVideoReenableFrame ||
        !canLift ||
        pos < session.loadStartAnchor) {
      return;
    }
    if (session.loadStartAnchor == Duration.zero && pos >= const Duration(milliseconds: 50)) {
      LogService.instance.log(
        '[MYOU_PLAYER] First frame ready via position progress (${pos.inMilliseconds}ms)',
      );
      _awaitingFirstFrame = false;
      _notify();
    } else if (session.loadStartAnchor > Duration.zero) {
      _firstPostLoadPosition ??= pos;
      if (pos >= _firstPostLoadPosition! + const Duration(milliseconds: 50)) {
        LogService.instance.log(
          '[MYOU_PLAYER] First frame ready via resume progress (${pos.inMilliseconds}ms)',
        );
        _awaitingFirstFrame = false;
        _notify();
      }
    }
  }
}
