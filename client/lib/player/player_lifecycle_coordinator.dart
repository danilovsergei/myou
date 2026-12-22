import 'dart:async';
import 'package:flutter/widgets.dart';

import 'android_playback_pipeline.dart';

typedef SetPlayerPropertyFn = Future<void> Function(String key, String value);
typedef VoidAsyncFn = Future<void> Function();

/// Coordinates Android native surface attach/detach and background audio lifecycle
/// so swiping up on a phone keeps audio playing while cleanly detaching the VO.
class PlayerLifecycleCoordinator {
  final bool Function() isAndroidProvider;
  final bool Function() isPlayingProvider;
  final bool allowBackgroundAudio;
  final AndroidPlaybackPipeline Function()? pipelineProvider;
  final SetPlayerPropertyFn setProperty;
  final VoidAsyncFn pausePlayer;
  final void Function(bool enabled) onSetScreenWakelock;
  final Duration backgroundVideoDisableDelay;
  final VoidCallback? onWillReenableVideo;
  final void Function(String message)? logger;

  int? _nativeSurfaceWid;
  int? _appliedSurfaceWid;
  bool _widBound = false;
  AndroidPlaybackPipeline? _appliedPipeline;
  AndroidPlaybackPipeline? _lastConfiguredPipeline;
  bool _hasAttachedOnce = false;
  // _surfaceHidden clears on inactive so a recreated SurfaceView attaches 75-85ms early;
  // _isBackgrounded stays true until resumed to gate wakelock and background audio/grace behavior.
  bool _isBackgrounded = false;
  bool _surfaceHidden = false;
  bool _detachedForExit = false;
  bool _videoDisabledInBackground = false;
  bool _disposed = false;
  Timer? _backgroundVideoDisableTimer;
  Completer<void>? _surfaceReadyCompleter;
  int _surfaceWidth = 1920;
  int _surfaceHeight = 1080;
  Future<void> _opChain = Future<void>.value();

  PlayerLifecycleCoordinator({
    required this.isAndroidProvider,
    required this.isPlayingProvider,
    required this.allowBackgroundAudio,
    this.pipelineProvider,
    required this.setProperty,
    required this.pausePlayer,
    required this.onSetScreenWakelock,
    this.backgroundVideoDisableDelay = const Duration(seconds: 60),
    this.onWillReenableVideo,
    this.logger,
  });

  bool get isBackgrounded => _isBackgrounded;
  bool get isSurfaceHidden => _surfaceHidden;

  void _cancelBackgroundVideoDisableTimer() {
    _backgroundVideoDisableTimer?.cancel();
    _backgroundVideoDisableTimer = null;
  }

  void _scheduleBackgroundVideoDisableTimer() {
    if (!allowBackgroundAudio ||
        !isAndroidProvider() ||
        _disposed ||
        _detachedForExit ||
        _videoDisabledInBackground ||
        _backgroundVideoDisableTimer != null) {
      return;
    }
    _backgroundVideoDisableTimer = Timer(backgroundVideoDisableDelay, () {
      _backgroundVideoDisableTimer = null;
      _serialize(() async {
        if (_disposed ||
            _detachedForExit ||
            !_isBackgrounded ||
            !_surfaceHidden ||
            _appliedSurfaceWid != null ||
            _videoDisabledInBackground) {
          return;
        }
        _videoDisabledInBackground = true;
        await setProperty('vid', 'no');
        logger?.call('Background grace expired: vid=no');
      });
    });
  }

  void _completeSurfaceReadyWaiters() {
    final c = _surfaceReadyCompleter;
    if (c != null && !c.isCompleted) {
      c.complete();
    }
    _surfaceReadyCompleter = null;
  }

  void dispose() {
    _disposed = true;
    _cancelBackgroundVideoDisableTimer();
    _completeSurfaceReadyWaiters();
  }

  Future<void> _serialize(Future<void> Function() task) {
    if (_disposed) return Future<void>.value();
    final next = _opChain.then((_) async {
      if (_disposed) return;
      await task();
    });
    _opChain = next.catchError((_) {});
    return next;
  }

  Future<void> _attachSurfaceLocked(int wid) async {
    if (_disposed || _surfaceHidden) return;
    final pipeline = pipelineProvider?.call();
    final vo = pipeline?.vo ?? 'gpu';
    final hwdec = pipeline?.hwdec ?? 'auto';
    if (_appliedSurfaceWid == wid && (pipeline == null || _appliedPipeline == pipeline)) {
      return;
    }
    _cancelBackgroundVideoDisableTimer();
    if (pipeline != null &&
        _appliedSurfaceWid != null &&
        (_appliedSurfaceWid != wid || _appliedPipeline != pipeline)) {
      // Disconnect the previous Surface producer (MediaCodec vs EGL) before attaching the new VO.
      await setProperty('vo', 'null');
      _appliedSurfaceWid = null;
      _appliedPipeline = null;
      if (_disposed || _surfaceHidden || _nativeSurfaceWid != wid) return;
    }
    final isPipelineSwitch =
        pipeline != null && _lastConfiguredPipeline != null && _lastConfiguredPipeline != pipeline;
    final needsVideoReenable = _videoDisabledInBackground;
    final isInitialAttach = !_hasAttachedOnce;
    if (needsVideoReenable) {
      onWillReenableVideo?.call();
    }
    await setProperty('android-surface-size', '${_surfaceWidth}x$_surfaceHeight');
    await setProperty('wid', wid.toString());
    _widBound = true;
    if (isInitialAttach || isPipelineSwitch) {
      await setProperty('hwdec', hwdec);
      await setProperty('hwdec-codecs', 'all');
      await setProperty('vo', vo);
      await setProperty('vid', 'auto');
    } else if (needsVideoReenable) {
      await setProperty('vid', 'auto');
      await setProperty('vo', vo);
    } else {
      await setProperty('vo', vo);
    }
    _hasAttachedOnce = true;
    _appliedSurfaceWid = wid;
    _appliedPipeline = pipeline;
    if (pipeline != null) {
      _lastConfiguredPipeline = pipeline;
    }
    _videoDisabledInBackground = false;
    final mode = isInitialAttach
        ? 'initial'
        : (isPipelineSwitch
            ? 'pipeline switch'
            : (needsVideoReenable ? 're-enabled video' : 'fast re-attach'));
    final pipelineInfo = pipeline != null ? ', vo=$vo, hwdec=$hwdec' : '';
    logger?.call('Attached surface wid=$wid (${_surfaceWidth}x$_surfaceHeight, $mode$pipelineInfo)');
  }

  Future<void> _detachSurfaceLocked() async {
    if (_disposed) return;
    if (!allowBackgroundAudio && isPlayingProvider()) {
      await pausePlayer();
    }
    if (_disposed) return;
    if (_appliedSurfaceWid == null && !_widBound) {
      if (allowBackgroundAudio &&
          _isBackgrounded &&
          !_videoDisabledInBackground &&
          isAndroidProvider()) {
        final activePipeline = _appliedPipeline ?? pipelineProvider?.call();
        if (!_hasAttachedOnce || activePipeline == AndroidPlaybackPipeline.directSurface) {
          _videoDisabledInBackground = true;
          await setProperty('vid', 'no');
          logger?.call(
            !_hasAttachedOnce
                ? 'Backgrounded before surface attach: vid=no'
                : 'Backgrounded on directSurface without bound wid: vid=no',
          );
        } else {
          _scheduleBackgroundVideoDisableTimer();
        }
      }
      return;
    }
    final activePipeline = _appliedPipeline ?? pipelineProvider?.call();
    // Zero-copy mediacodec_embed cannot decode without a surface and would fall back to CPU SW decode.
    final disableVideoImmediately =
        !allowBackgroundAudio || activePipeline == AndroidPlaybackPipeline.directSurface;
    if (disableVideoImmediately) {
      _videoDisabledInBackground = true;
      final voAlreadyDisconnected = await _disconnectSurfaceLocked(disableVideo: true);
      logger?.call(
        voAlreadyDisconnected
            ? 'Detached surface after interrupted switch (vid=no, wid=0)'
            : 'Detached surface (vid=no, vo=null, wid=0)',
      );
    } else {
      final voAlreadyDisconnected = await _disconnectSurfaceLocked(disableVideo: false);
      _scheduleBackgroundVideoDisableTimer();
      logger?.call(
        voAlreadyDisconnected
            ? 'Detached surface after interrupted switch (wid=0; keeping video warm for ${backgroundVideoDisableDelay.inSeconds}s)'
            : 'Detached surface (vo=null, wid=0; keeping video warm for ${backgroundVideoDisableDelay.inSeconds}s)',
      );
    }
  }

  Future<bool> _disconnectSurfaceLocked({required bool disableVideo}) async {
    final voAlreadyDisconnected = _appliedSurfaceWid == null && _widBound;
    if (disableVideo) {
      await setProperty('vid', 'no');
    }
    if (!voAlreadyDisconnected) {
      await setProperty('vo', 'null');
    }
    await setProperty('wid', '0');
    _appliedSurfaceWid = null;
    _appliedPipeline = null;
    _widBound = false;
    return voAlreadyDisconnected;
  }

  Future<void> disableVideoForBackground() {
    if (_disposed || !isAndroidProvider()) return Future<void>.value();
    return _serialize(() async {
      if (_disposed || !_isBackgrounded || _appliedSurfaceWid != null) return;
      _cancelBackgroundVideoDisableTimer();
      if (_videoDisabledInBackground) return;
      _videoDisabledInBackground = true;
      await setProperty('vid', 'no');
      logger?.call('Disabled video for background: vid=no');
    });
  }

  Future<void> detachForExit() {
    logger?.call('detachForExit');
    _detachedForExit = true;
    _cancelBackgroundVideoDisableTimer();
    _completeSurfaceReadyWaiters();
    if (_disposed || !isAndroidProvider()) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      _cancelBackgroundVideoDisableTimer();
      if (_disposed || (_appliedSurfaceWid == null && !_widBound)) return;
      await _disconnectSurfaceLocked(disableVideo: true);
      logger?.call('Detached surface for exit');
    });
  }

  Future<void> onSurfaceCreated(int wid) {
    logger?.call('onSurfaceCreated wid=$wid (bg=$_isBackgrounded, hidden=$_surfaceHidden)');
    if (_disposed || wid <= 0) return Future<void>.value();
    _nativeSurfaceWid = wid;
    _completeSurfaceReadyWaiters();
    if (_surfaceHidden) return Future<void>.value();
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _surfaceHidden || currentWid == null || currentWid <= 0) return;
      await _attachSurfaceLocked(currentWid);
    });
  }

  void onSurfaceChanged(int width, int height) {
    if (width != _surfaceWidth || height != _surfaceHeight) {
      logger?.call('onSurfaceChanged ${width}x$height');
    }
    if (width > 0) _surfaceWidth = width;
    if (height > 0) _surfaceHeight = height;
  }

  Future<void> onSurfaceDestroyed() {
    logger?.call('onSurfaceDestroyed');
    if (_disposed) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      await _detachSurfaceLocked();
    });
  }

  Future<void> ensureSurfaceAttached() {
    if (_disposed || _surfaceHidden || _nativeSurfaceWid == null) {
      return Future<void>.value();
    }
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _surfaceHidden || currentWid == null) return;
      await _attachSurfaceLocked(currentWid);
    });
  }

  /// Waits for the initial Android native surface to be created and attached
  /// before opening a media stream, avoiding libmpv `vid=no` startup races
  /// when manifest resolution finishes faster than SurfaceView creation.
  Future<void> waitForSurfaceAttached({
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    if (_disposed || _surfaceHidden || _detachedForExit || !isAndroidProvider()) {
      return;
    }
    if (_nativeSurfaceWid == null) {
      final completer = _surfaceReadyCompleter ??= Completer<void>();
      logger?.call(
        'Waiting for Android surface before open (timeout=${timeout.inMilliseconds}ms)',
      );
      await completer.future.timeout(timeout, onTimeout: () {
        logger?.call('Timed out waiting for Android surface; proceeding with open');
      });
    }
    if (_disposed || _surfaceHidden || _detachedForExit) return;
    await ensureSurfaceAttached();
  }

  Future<void> reapplyPipeline() {
    if (_disposed || _surfaceHidden || !isAndroidProvider() || pipelineProvider == null) {
      return Future<void>.value();
    }
    return ensureSurfaceAttached();
  }

  Future<void> onAppLifecycleStateChanged(AppLifecycleState state) {
    if (_disposed) return Future<void>.value();
    logger?.call('onAppLifecycleStateChanged $state (playing=${isPlayingProvider()})');

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isBackgrounded = true;
      _surfaceHidden = true;
      _completeSurfaceReadyWaiters();
      onSetScreenWakelock(false);
      return _serialize(() async {
        if (isAndroidProvider()) {
          await _detachSurfaceLocked();
        } else if (!allowBackgroundAudio && isPlayingProvider()) {
          await pausePlayer();
        }
      });
    }

    if (state == AppLifecycleState.inactive && _surfaceHidden) {
      _surfaceHidden = false;
      _cancelBackgroundVideoDisableTimer();
      return _serialize(() async {
        final wid = _nativeSurfaceWid;
        if (isAndroidProvider() && wid != null) {
          await _attachSurfaceLocked(wid);
        }
      });
    }

    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
      _surfaceHidden = false;
      _cancelBackgroundVideoDisableTimer();
      if (isPlayingProvider()) {
        onSetScreenWakelock(true);
      }
      return _serialize(() async {
        final wid = _nativeSurfaceWid;
        if (isAndroidProvider() && wid != null) {
          await _attachSurfaceLocked(wid);
        }
      });
    }

    return Future<void>.value();
  }
}
