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
  final void Function(String message)? logger;

  int? _nativeSurfaceWid;
  int? _appliedSurfaceWid;
  bool _isBackgrounded = false;
  bool _videoDisabledInBackground = false;
  bool _disposed = false;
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
    this.logger,
  });

  bool get isBackgrounded => _isBackgrounded;

  void dispose() {
    _disposed = true;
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
    if (_disposed || _isBackgrounded || _appliedSurfaceWid == wid) return;
    await setProperty('android-surface-size', '${_surfaceWidth}x$_surfaceHeight');
    await setProperty('wid', wid.toString());
    await setProperty('vo', 'gpu');
    await setProperty('hwdec', 'auto');
    await setProperty('hwdec-codecs', 'all');
    await setProperty('vid', 'auto');
    _appliedSurfaceWid = wid;
    _videoDisabledInBackground = false;
    logger?.call('Attached surface wid=$wid (${_surfaceWidth}x$_surfaceHeight)');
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
        _videoDisabledInBackground = true;
        await setProperty('vid', 'no');
        logger?.call('Backgrounded before surface attach: vid=no');
      }
      return;
    }
    // Disable video decoding first so audio-only playback continues without decoding dropped frames.
    _videoDisabledInBackground = true;
    await setProperty('vid', 'no');
    await setProperty('vo', 'null');
    await setProperty('wid', '0');
    _appliedSurfaceWid = null;
    logger?.call('Detached surface (vid=no, vo=null, wid=0)');
  }

  Future<void> detachForExit() {
    logger?.call('detachForExit');
    if (_disposed || !isAndroidProvider()) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      if (_disposed || _appliedSurfaceWid == null) return;
      await setProperty('vid', 'no');
      await setProperty('vo', 'null');
      await setProperty('wid', '0');
      _appliedSurfaceWid = null;
      logger?.call('Detached surface for exit');
    });
  }

  Future<void> onSurfaceCreated(int wid) {
    logger?.call('onSurfaceCreated wid=$wid (bg=$_isBackgrounded)');
    if (_disposed || wid <= 0) return Future<void>.value();
    _nativeSurfaceWid = wid;
    if (_isBackgrounded) return Future<void>.value();
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _isBackgrounded || currentWid == null || currentWid <= 0) return;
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
    if (_disposed || _isBackgrounded || _nativeSurfaceWid == null) {
      return Future<void>.value();
    }
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _isBackgrounded || currentWid == null) return;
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
      onSetScreenWakelock(false);
      return _serialize(() async {
        if (isAndroidProvider()) {
          await _detachSurfaceLocked();
        } else if (!allowBackgroundAudio && isPlayingProvider()) {
          await pausePlayer();
        }
      });
    }

    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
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
