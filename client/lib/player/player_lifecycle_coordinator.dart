import 'dart:async';
import 'package:flutter/widgets.dart';

import '../services/log_service.dart';
import 'android_playback_pipeline.dart';
import 'player_backend.dart';

/// Attaches/detaches the Android native SurfaceView across background transitions
/// so phone mode keeps audio playing without dropping to software decode.
class PlayerLifecycleCoordinator {
  final bool _isAndroid;
  final PlayerBackend _backend;
  bool _allowBackgroundAudio;
  AndroidPlaybackPipeline? _pipeline;
  final void Function(bool enabled) _onSetScreenWakelock;
  final Duration _backgroundVideoDisableDelay;
  final VoidCallback? _onWillReenableVideo;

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
  Size _surfaceSize = const Size(1920, 1080);
  Future<void> _opChain = Future<void>.value();

  PlayerLifecycleCoordinator({
    required bool isAndroid,
    required PlayerBackend backend,
    required bool allowBackgroundAudio,
    AndroidPlaybackPipeline? initialPipeline,
    required void Function(bool enabled) onSetScreenWakelock,
    Duration backgroundVideoDisableDelay = const Duration(seconds: 60),
    VoidCallback? onWillReenableVideo,
  }) : _isAndroid = isAndroid,
       _backend = backend,
       _allowBackgroundAudio = allowBackgroundAudio,
       _pipeline = initialPipeline,
       _onSetScreenWakelock = onSetScreenWakelock,
       _backgroundVideoDisableDelay = backgroundVideoDisableDelay,
       _onWillReenableVideo = onWillReenableVideo;

  bool get isAndroid => _isAndroid;
  bool get allowBackgroundAudio => _allowBackgroundAudio;
  void setAllowBackgroundAudio(bool value) => _allowBackgroundAudio = value;
  void setPipeline(AndroidPlaybackPipeline pipeline) => _pipeline = pipeline;
  bool get isBackgrounded => _isBackgrounded;
  bool get isSurfaceHidden => _surfaceHidden;

  void _log(String msg) => LogService.instance.log('[LIFECYCLE] $msg');

  void _cancelBackgroundVideoDisableTimer() {
    _backgroundVideoDisableTimer?.cancel();
    _backgroundVideoDisableTimer = null;
  }

  void _scheduleBackgroundVideoDisableTimer() {
    if (!_allowBackgroundAudio ||
        !_isAndroid ||
        _disposed ||
        _detachedForExit ||
        _videoDisabledInBackground ||
        _backgroundVideoDisableTimer != null) {
      return;
    }
    _backgroundVideoDisableTimer = Timer(_backgroundVideoDisableDelay, () {
      _backgroundVideoDisableTimer = null;
      unawaited(
        _serialize(() async {
          if (_disposed ||
              _detachedForExit ||
              !_isBackgrounded ||
              !_surfaceHidden ||
              _appliedSurfaceWid != null ||
              _videoDisabledInBackground) {
            return;
          }
          await _backend.setProperty('vid', 'no');
          _videoDisabledInBackground = true;
          _log('Background grace expired: vid=no');
        }).catchError((Object e) {
          _log('Background grace timer failed: $e');
        }),
      );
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
    if (_disposed || _surfaceHidden || _detachedForExit) return;
    final pipeline = _pipeline;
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
      await _backend.setProperty('vo', 'null');
      _appliedSurfaceWid = null;
      _appliedPipeline = null;
      if (_disposed || _surfaceHidden || _detachedForExit || _nativeSurfaceWid != wid) return;
    }
    final isPipelineSwitch =
        pipeline != null && _lastConfiguredPipeline != null && _lastConfiguredPipeline != pipeline;
    final needsVideoReenable = _videoDisabledInBackground;
    final isInitialAttach = !_hasAttachedOnce;
    if (needsVideoReenable) {
      _onWillReenableVideo?.call();
    }
    await _backend.setProperty(
      'android-surface-size',
      '${_surfaceSize.width.toInt()}x${_surfaceSize.height.toInt()}',
    );
    if (_disposed || _surfaceHidden || _detachedForExit || _nativeSurfaceWid != wid) return;
    await _backend.setProperty('wid', wid.toString());
    _widBound = true;
    if (_disposed || _surfaceHidden || _detachedForExit || _nativeSurfaceWid != wid) return;
    if (isInitialAttach || isPipelineSwitch) {
      await _backend.setProperty('hwdec', hwdec);
      await _backend.setProperty('hwdec-codecs', 'all');
      if (_disposed || _surfaceHidden || _detachedForExit || _nativeSurfaceWid != wid) return;
      await _backend.setProperty('vo', vo);
      await _backend.setProperty('vid', 'auto');
    } else if (needsVideoReenable) {
      await _backend.setProperty('vo', vo);
      await _backend.setProperty('vid', 'auto');
    } else {
      await _backend.setProperty('vo', vo);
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
    _log(
      'Attached surface wid=$wid (${_surfaceSize.width.toInt()}x${_surfaceSize.height.toInt()}, $mode$pipelineInfo)',
    );
  }

  Future<void> _detachSurfaceLocked() async {
    if (_disposed || _detachedForExit) return;
    if (!_allowBackgroundAudio && _backend.isPlaying) {
      await _backend.pause();
    }
    if (_disposed) return;
    if (_appliedSurfaceWid == null && !_widBound) {
      if (_allowBackgroundAudio && _isBackgrounded && !_videoDisabledInBackground && _isAndroid) {
        final activePipeline = _appliedPipeline ?? _pipeline;
        if (!_hasAttachedOnce || activePipeline == AndroidPlaybackPipeline.directSurface) {
          _videoDisabledInBackground = true;
          await _backend.setProperty('vid', 'no');
          _log(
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
    final activePipeline = _appliedPipeline ?? _pipeline;
    // Zero-copy mediacodec_embed cannot decode without a surface and would fall back to CPU SW decode.
    final disableVideoImmediately =
        !_allowBackgroundAudio || activePipeline == AndroidPlaybackPipeline.directSurface;
    if (disableVideoImmediately) {
      _videoDisabledInBackground = true;
      final voAlreadyDisconnected = await _disconnectSurfaceLocked(disableVideo: true);
      _log(
        voAlreadyDisconnected
            ? 'Detached surface after interrupted switch (vid=no, wid=0)'
            : 'Detached surface (vid=no, vo=null, wid=0)',
      );
    } else {
      final voAlreadyDisconnected = await _disconnectSurfaceLocked(disableVideo: false);
      _scheduleBackgroundVideoDisableTimer();
      _log(
        voAlreadyDisconnected
            ? 'Detached surface after interrupted switch (wid=0; keeping video warm for ${_backgroundVideoDisableDelay.inSeconds}s)'
            : 'Detached surface (vo=null, wid=0; keeping video warm for ${_backgroundVideoDisableDelay.inSeconds}s)',
      );
    }
  }

  Future<bool> _disconnectSurfaceLocked({required bool disableVideo}) async {
    final voAlreadyDisconnected = _appliedSurfaceWid == null && _widBound;
    if (disableVideo) {
      await _backend.setProperty('vid', 'no');
    }
    if (!voAlreadyDisconnected) {
      await _backend.setProperty('vo', 'null');
    }
    await _backend.setProperty('wid', '0');
    _appliedSurfaceWid = null;
    _appliedPipeline = null;
    _widBound = false;
    return voAlreadyDisconnected;
  }

  Future<void> disableVideoForBackground() {
    if (_disposed || !_isAndroid) return Future<void>.value();
    return _serialize(() async {
      if (_disposed || !_isBackgrounded || _appliedSurfaceWid != null) return;
      _cancelBackgroundVideoDisableTimer();
      if (_videoDisabledInBackground) return;
      _videoDisabledInBackground = true;
      await _backend.setProperty('vid', 'no');
      _log('Disabled video for background: vid=no');
    });
  }

  Future<void> detachForExit() {
    _log('detachForExit');
    _detachedForExit = true;
    _cancelBackgroundVideoDisableTimer();
    _completeSurfaceReadyWaiters();
    if (_disposed || !_isAndroid) return Future<void>.value();
    _nativeSurfaceWid = null;
    return _serialize(() async {
      _cancelBackgroundVideoDisableTimer();
      if (_disposed || (_appliedSurfaceWid == null && !_widBound)) return;
      await _disconnectSurfaceLocked(disableVideo: true);
      _log('Detached surface for exit');
    });
  }

  Future<void> onSurfaceCreated(int wid) {
    _log('onSurfaceCreated wid=$wid (bg=$_isBackgrounded, hidden=$_surfaceHidden)');
    if (_disposed || _detachedForExit || wid <= 0) return Future<void>.value();
    _nativeSurfaceWid = wid;
    _completeSurfaceReadyWaiters();
    if (_surfaceHidden) return Future<void>.value();
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed ||
          _detachedForExit ||
          _surfaceHidden ||
          currentWid == null ||
          currentWid <= 0) {
        return;
      }
      await _attachSurfaceLocked(currentWid);
    });
  }

  void onSurfaceChanged(int width, int height) {
    final nextWidth = width > 0 ? width.toDouble() : _surfaceSize.width;
    final nextHeight = height > 0 ? height.toDouble() : _surfaceSize.height;
    final changed =
        nextWidth.toInt() != _surfaceSize.width.toInt() ||
        nextHeight.toInt() != _surfaceSize.height.toInt();
    if (changed) {
      _log('onSurfaceChanged ${width}x$height');
    }
    _surfaceSize = Size(nextWidth, nextHeight);
    if (changed &&
        _widBound &&
        !_disposed &&
        !_detachedForExit &&
        !_surfaceHidden &&
        _appliedSurfaceWid != null) {
      unawaited(
        _serialize(() async {
          if (_disposed || _detachedForExit || _surfaceHidden || _appliedSurfaceWid == null) return;
          await _backend.setProperty(
            'android-surface-size',
            '${_surfaceSize.width.toInt()}x${_surfaceSize.height.toInt()}',
          );
        }).catchError((Object e) {
          _log('onSurfaceChanged resize failed: $e');
        }),
      );
    }
  }

  Future<void> onSurfaceDestroyed() {
    _log('onSurfaceDestroyed');
    if (_disposed) {
      if (_detachedForExit) {
        return _opChain;
      }
      return Future<void>.error(
        StateError('PlayerLifecycleCoordinator disposed before surface destroy'),
      );
    }
    _nativeSurfaceWid = null;
    return _serialize(() async {
      await _detachSurfaceLocked();
    });
  }

  Future<void> ensureSurfaceAttached() {
    if (_disposed || _detachedForExit || _surfaceHidden || _nativeSurfaceWid == null) {
      return Future<void>.value();
    }
    return _serialize(() async {
      final currentWid = _nativeSurfaceWid;
      if (_disposed || _detachedForExit || _surfaceHidden || currentWid == null) return;
      await _attachSurfaceLocked(currentWid);
    });
  }

  /// Waits for the initial Android native surface before opening a stream, avoiding
  /// libmpv `vid=no` startup races when manifest resolution beats SurfaceView creation.
  Future<void> waitForSurfaceAttached({
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    if (_disposed || _surfaceHidden || _detachedForExit || !_isAndroid) {
      return;
    }
    if (_nativeSurfaceWid == null) {
      final completer = _surfaceReadyCompleter ??= Completer<void>();
      _log('Waiting for Android surface before open (timeout=${timeout.inMilliseconds}ms)');
      await completer.future.timeout(
        timeout,
        onTimeout: () {
          _log('Timed out waiting for Android surface; proceeding with open');
        },
      );
    }
    if (_disposed || _surfaceHidden || _detachedForExit) return;
    await ensureSurfaceAttached();
  }

  Future<void> reapplyPipeline() {
    if (_disposed || _detachedForExit || _surfaceHidden || !_isAndroid || _pipeline == null) {
      return Future<void>.value();
    }
    return ensureSurfaceAttached();
  }

  Future<void> onAppLifecycleStateChanged(AppLifecycleState state) {
    if (_disposed || _detachedForExit) return Future<void>.value();
    _log('onAppLifecycleStateChanged $state (playing=${_backend.isPlaying})');

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _isBackgrounded = true;
      _surfaceHidden = true;
      _completeSurfaceReadyWaiters();
      _onSetScreenWakelock(false);
      return _serialize(() async {
        if (_detachedForExit || !_surfaceHidden) return;
        if (_isAndroid) {
          await _detachSurfaceLocked();
        } else if (!_allowBackgroundAudio && _backend.isPlaying) {
          await _backend.pause();
        }
      });
    }

    if (state == AppLifecycleState.inactive && _surfaceHidden) {
      _surfaceHidden = false;
      _cancelBackgroundVideoDisableTimer();
      return _serialize(() async {
        if (_detachedForExit) return;
        final wid = _nativeSurfaceWid;
        if (_isAndroid && wid != null) {
          await _attachSurfaceLocked(wid);
        }
      });
    }

    if (state == AppLifecycleState.resumed) {
      _isBackgrounded = false;
      _surfaceHidden = false;
      _cancelBackgroundVideoDisableTimer();
      if (_backend.isPlaying) {
        _onSetScreenWakelock(true);
      }
      return _serialize(() async {
        if (_detachedForExit) return;
        final wid = _nativeSurfaceWid;
        if (_isAndroid && wid != null) {
          await _attachSurfaceLocked(wid);
        }
      });
    }

    return Future<void>.value();
  }
}
