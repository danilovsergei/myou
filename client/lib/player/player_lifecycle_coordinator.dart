import 'dart:async';
import 'package:flutter/widgets.dart';

typedef SetPlayerPropertyFn = Future<void> Function(String key, String value);
typedef VoidAsyncFn = Future<void> Function();

/// Coordinates Android native surface attach/detach and background audio lifecycle
/// so swiping up on a phone keeps audio playing while cleanly detaching vo_gpu.
class PlayerLifecycleCoordinator {
  final bool Function() isAndroidProvider;
  final bool Function() isPlayingProvider;
  final bool allowBackgroundAudio;
  final SetPlayerPropertyFn setProperty;
  final VoidAsyncFn pausePlayer;
  final void Function(bool enabled) onSetScreenWakelock;
  final Duration backgroundVideoDisableDelay;
  final VoidCallback? onWillReenableVideo;
  final void Function(String message)? logger;

  int? _nativeSurfaceWid;
  int? _appliedSurfaceWid;
  bool _hasAttachedOnce = false;
  // _surfaceHidden clears on inactive so a recreated SurfaceView attaches 75-85ms early;
  // _isBackgrounded stays true until resumed to gate wakelock and background audio/grace behavior.
  bool _isBackgrounded = false;
  bool _surfaceHidden = false;
  bool _detachedForExit = false;
  bool _videoDisabledInBackground = false;
  bool _disposed = false;
  Timer? _backgroundVideoDisableTimer;
  int _surfaceWidth = 1920;
  int _surfaceHeight = 1080;
  Future<void> _opChain = Future<void>.value();

  PlayerLifecycleCoordinator({
    required this.isAndroidProvider,
    required this.isPlayingProvider,
    required this.allowBackgroundAudio,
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

  void dispose() {
    _disposed = true;
    _cancelBackgroundVideoDisableTimer();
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
    if (_disposed || _surfaceHidden || _appliedSurfaceWid == wid) return;
    _cancelBackgroundVideoDisableTimer();
    final needsVideoReenable = _videoDisabledInBackground;
    final isInitialAttach = !_hasAttachedOnce;
    if (needsVideoReenable) {
      onWillReenableVideo?.call();
    }
    await setProperty('android-surface-size', '${_surfaceWidth}x$_surfaceHeight');
    await setProperty('wid', wid.toString());
    if (isInitialAttach) {
      await setProperty('hwdec', 'auto');
      await setProperty('hwdec-codecs', 'all');
      await setProperty('vo', 'gpu');
      await setProperty('vid', 'auto');
    } else if (needsVideoReenable) {
      await setProperty('vid', 'auto');
      await setProperty('vo', 'gpu');
    } else {
      await setProperty('vo', 'gpu');
    }
    _hasAttachedOnce = true;
    _appliedSurfaceWid = wid;
    _videoDisabledInBackground = false;
    final mode = isInitialAttach
        ? 'initial'
        : (needsVideoReenable ? 're-enabled video' : 'fast re-attach');
    logger?.call('Attached surface wid=$wid (${_surfaceWidth}x$_surfaceHeight, $mode)');
  }

  Future<void> _detachSurfaceLocked() async {
    if (_disposed) return;
    if (!allowBackgroundAudio && isPlayingProvider()) {
      await pausePlayer();
    }
    if (_disposed) return;
    if (_appliedSurfaceWid == null) {
      if (allowBackgroundAudio &&
          _isBackgrounded &&
          !_videoDisabledInBackground &&
          isAndroidProvider()) {
        if (!_hasAttachedOnce) {
          _videoDisabledInBackground = true;
          await setProperty('vid', 'no');
          logger?.call('Backgrounded before surface attach: vid=no');
        } else {
          _scheduleBackgroundVideoDisableTimer();
        }
      }
      return;
    }
    if (!allowBackgroundAudio) {
      // Disable video decoding first so audio-only playback continues without decoding dropped frames.
      _videoDisabledInBackground = true;
      await setProperty('vid', 'no');
      await setProperty('vo', 'null');
      await setProperty('wid', '0');
      _appliedSurfaceWid = null;
      logger?.call('Detached surface (vid=no, vo=null, wid=0)');
    } else {
      await setProperty('vo', 'null');
      await setProperty('wid', '0');
      _appliedSurfaceWid = null;
      _scheduleBackgroundVideoDisableTimer();
      logger?.call(
        'Detached surface (vo=null, wid=0; keeping video warm for ${backgroundVideoDisableDelay.inSeconds}s)',
      );
    }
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
    if (_disposed || !isAndroidProvider()) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      _cancelBackgroundVideoDisableTimer();
      if (_disposed || _appliedSurfaceWid == null) return;
      await setProperty('vid', 'no');
      await setProperty('vo', 'null');
      await setProperty('wid', '0');
      _appliedSurfaceWid = null;
      logger?.call('Detached surface for exit');
    });
  }

  Future<void> onSurfaceCreated(int wid) {
    logger?.call('onSurfaceCreated wid=$wid (bg=$_isBackgrounded, hidden=$_surfaceHidden)');
    if (_disposed || wid <= 0) return Future<void>.value();
    _nativeSurfaceWid = wid;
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

  Future<void> onAppLifecycleStateChanged(AppLifecycleState state) {
    if (_disposed) return Future<void>.value();
    logger?.call('onAppLifecycleStateChanged $state (playing=${isPlayingProvider()})');

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isBackgrounded = true;
      _surfaceHidden = true;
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
