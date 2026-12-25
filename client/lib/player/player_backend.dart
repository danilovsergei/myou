import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_surface_view/native_surface_view.dart';

import '../services/log_service.dart';
import 'android_playback_pipeline.dart';

/// Matches libmpv error strings indicating a fatal failure to open or select
/// playable media streams (as opposed to recoverable decoder/demuxer warnings).
bool isFatalMpvOpenError(String err) {
  final lower = err.toLowerCase();
  return lower.contains('failed to open') ||
      lower.contains('could not open') ||
      lower.contains('can not open external file') ||
      lower.contains('http error 403') ||
      lower.contains('http error 404') ||
      lower.contains('http error 410') ||
      lower.contains('http error 5') ||
      lower.contains('unrecognized file format') ||
      lower.contains('failed to recognize file format') ||
      lower.contains('no video or audio streams selected') ||
      lower.contains('no audio or video data played');
}

abstract class PlayerBackend {
  bool get isPlaying;
  Duration get position;
  Duration get duration;

  Stream<bool> get playingStream;
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get bufferingStream;
  Stream<String> get errorStream;

  Future<void> setProperty(String key, String value);
  Future<void> open(String url, {Duration? start});
  Future<void> setExternalAudio(String audioUrl);
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> stop();

  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  });

  bool get tracksFirstFrame => false;
  Stream<bool> get firstFrameStream => const Stream.empty();
  Stream<double> get aspectRatioStream => const Stream.empty();
  Stream<({String prefix, String text})> get mpvLogStream => const Stream.empty();
  int? get videoHeight => null;
  Future<String?> getProperty(String key) async => null;
  void setAndroidHwdec(String hwdec) {}
  Future<void> setPlaybackSpeed(double speed) => setProperty('speed', '$speed');

  Future<void> dispose();
}

enum VideoTrackWaitResult { ready, aborted, error, timedOut }

class MediaKitPlayerBackend extends PlayerBackend {
  late final Player _player;
  VideoController? _videoController;
  final List<StreamSubscription<dynamic>> _logSubs = [];
  final StreamController<bool> _firstFrameCtrl = StreamController<bool>.broadcast();
  final StreamController<double> _aspectRatioCtrl = StreamController<double>.broadcast();
  final StreamController<({String prefix, String text})> _mpvLogCtrl =
      StreamController<({String prefix, String text})>.broadcast();
  String _androidHwdec = AndroidPlaybackPipeline.directSurface.hwdec;
  double _lastAspectRatio = 16 / 9;
  bool _firstFrameNotified = false;
  int? _configuringOpenEpoch;
  bool get _configuringOpen => _configuringOpenEpoch != null;
  bool _voDetached = false;
  bool _disposed = false;
  int _openEpoch = 0;
  int _audioAttachSeq = 0;
  int _inFlightSetAudioTrackCount = 0;
  Future<void> _audioSwitchQueue = Future<void>.value();
  final List<Completer<void>> _openEpochWaiters = [];
  String? _activeExternalAudioUrl;
  String? _pendingExternalAudioUrl;

  @visibleForTesting
  static bool isFirstFrameLog(String prefix, String text) {
    if (prefix != 'cplayer') return false;
    return text.contains('first video frame after restart shown') ||
        (text.contains('playback restart complete') && text.contains('video=playing'));
  }

  @visibleForTesting
  static bool shouldResetFirstFrameNotification(
    String key,
    String value, {
    bool voDetached = false,
    bool configuringOpen = false,
  }) =>
      !configuringOpen &&
      !voDetached &&
      ((key == 'vid' && value == 'auto') || (key == 'vo' && value.isNotEmpty && value != 'null'));

  MediaKitPlayerBackend({@visibleForTesting Player? player}) {
    _player =
        player ??
        Player(
          configuration: const PlayerConfiguration(
            osc: false,
            title: 'Myou',
            logLevel: MPVLogLevel.v,
            bufferSize: 32 * 1024 * 1024,
          ),
        );
    _logSubs.addAll([
      _player.stream.log.listen((event) {
        LogService.instance.log('[MPV] ${event.prefix}: ${event.text}');
        if (!_mpvLogCtrl.isClosed) {
          _mpvLogCtrl.add((prefix: event.prefix, text: event.text));
        }
        if (!_firstFrameNotified && isFirstFrameLog(event.prefix, event.text)) {
          _firstFrameNotified = true;
          if (!_firstFrameCtrl.isClosed) {
            _firstFrameCtrl.add(true);
          }
        }
      }),
      _player.stream.videoParams.listen((_) => _emitAspectRatioIfChanged()),
      _player.stream.width.listen((_) => _emitAspectRatioIfChanged()),
      _player.stream.height.listen((_) => _emitAspectRatioIfChanged()),
      _player.stream.tracks.listen((tracks) {
        final v = tracks.video.map((t) => '${t.id}:${t.title ?? ""}').join(',');
        final a = tracks.audio.map((t) => '${t.id}:${t.title ?? ""}').join(',');
        LogService.instance.log('[MPV_TRACKS] video=[$v] audio=[$a]');
      }),
      _player.stream.audioParams.listen((ap) {
        LogService.instance.log(
          '[MPV_AUDIO] format=${ap.format}, rate=${ap.sampleRate}, channels=${ap.channels}',
        );
      }),
      _player.stream.error.listen((err) {
        if (err.trim().isNotEmpty) {
          LogService.instance.log('[MPV_ERROR] $err');
        }
      }),
    ]);

    if (player == null && (kIsWeb || !Platform.isAndroid)) {
      _videoController = VideoController(_player);
    }
  }

  @override
  bool get isPlaying => _player.state.playing;
  @override
  Duration get position => _player.state.position;
  @override
  Duration get duration => _player.state.duration;

  @override
  Stream<bool> get playingStream => _player.stream.playing;
  @override
  Stream<Duration> get positionStream => _player.stream.position;
  @override
  Stream<Duration> get durationStream => _player.stream.duration;
  @override
  Stream<bool> get bufferingStream => _player.stream.buffering;
  @override
  Stream<String> get errorStream => _player.stream.error;
  @override
  bool get tracksFirstFrame => true;
  @override
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;
  @override
  Stream<double> get aspectRatioStream => _aspectRatioCtrl.stream;
  @override
  Stream<({String prefix, String text})> get mpvLogStream => _mpvLogCtrl.stream;
  @override
  int? get videoHeight => _player.state.height;

  @override
  void setAndroidHwdec(String hwdec) {
    _androidHwdec = hwdec;
  }

  @override
  Future<String?> getProperty(String key) async {
    if (_disposed) return null;
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        return await platform.getProperty(key);
      }
    } catch (e) {
      LogService.instance.log('[MPV] getProperty($key) error: $e');
    }
    return null;
  }

  /// Computes display aspect ratio from `media_kit`'s [VideoParams] (raw pre-rotation
  /// mpv values), falling back to [stateWidth]/[stateHeight] (already rotation-swapped
  /// by `media_kit`) without applying `vp.rotate` a second time.
  @visibleForTesting
  static double computeAspectRatioFromVideoParams(
    VideoParams vp, {
    int? stateWidth,
    int? stateHeight,
  }) {
    final hasRawAspect = vp.aspect != null && vp.aspect!.isFinite && vp.aspect! > 0;
    final hasRawDisplaySize = vp.dw != null && vp.dh != null && vp.dw! > 0 && vp.dh! > 0;
    final hasRawSize = vp.w != null && vp.h != null && vp.w! > 0 && vp.h! > 0;
    if (hasRawAspect || hasRawDisplaySize || hasRawSize) {
      return computeVideoAspectRatio(
        width: vp.w,
        height: vp.h,
        displayWidth: vp.dw,
        displayHeight: vp.dh,
        aspect: vp.aspect,
        rotate: vp.rotate,
      );
    }
    return computeVideoAspectRatio(width: stateWidth, height: stateHeight);
  }

  void _emitAspectRatioIfChanged() {
    if (_aspectRatioCtrl.isClosed) return;
    final next = computeAspectRatioFromVideoParams(
      _player.state.videoParams,
      stateWidth: _player.state.width,
      stateHeight: _player.state.height,
    );
    if ((next - _lastAspectRatio).abs() > 0.005) {
      _lastAspectRatio = next;
      _aspectRatioCtrl.add(next);
    }
  }

  @override
  Future<void> setProperty(String key, String value) async {
    if (_disposed) return;
    if (key == 'vo' && value == 'null') {
      _voDetached = true;
    } else if (key == 'vo' && value.isNotEmpty && value != 'null') {
      _voDetached = false;
    }
    if (shouldResetFirstFrameNotification(
      key,
      value,
      voDetached: _voDetached,
      configuringOpen: _configuringOpen,
    )) {
      _firstFrameNotified = false;
    }
    try {
      final platform = _player.platform;
      if (platform is NativePlayer) {
        await platform.setProperty(key, value);
      }
    } catch (e) {
      LogService.instance.log('[MPV] setProperty($key=$value) error: $e');
    }
  }

  @visibleForTesting
  static List<(String, String)> buildMpvDefaultProperties({
    required bool isAndroid,
    required String androidHwdec,
  }) => [
    ('load-scripts', 'no'),
    ('ytdl', 'no'),
    ('cache', 'yes'),
    ('cache-on-disk', 'no'),
    ('force-seekable', 'yes'),
    ('demuxer-max-bytes', '33554432'),
    ('demuxer-max-back-bytes', '8388608'),
    ('demuxer-readahead-secs', '20'),
    ('network-timeout', '12'),
    ('stream-lavf-o', 'reconnect=1,reconnect_delay_max=5'),
    if (isAndroid) ...[
      ('ao', 'aaudio,audiotrack,opensles'),
      ('hwdec', androidHwdec),
      ('hwdec-codecs', 'all'),
    ],
  ];

  Future<void> _configureMpvDefaults(int epoch) async {
    final props = buildMpvDefaultProperties(
      isAndroid: !kIsWeb && Platform.isAndroid,
      androidHwdec: _androidHwdec,
    );
    for (final (key, value) in props) {
      if (_disposed || epoch != _openEpoch) return;
      await setProperty(key, value);
    }
  }

  void _bumpOpenEpoch() {
    _openEpoch++;
    _audioAttachSeq++;
    _pendingExternalAudioUrl = null;
    final waiters = List<Completer<void>>.of(_openEpochWaiters);
    _openEpochWaiters.clear();
    for (final waiter in waiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    if (_disposed) return;
    _bumpOpenEpoch();
    final epoch = _openEpoch;
    LogService.instance.log('[MYOU_PLAYER] mpv open: $url (start=${start?.inSeconds ?? 0}s)');
    // Suppress stale first-frame logs from any previous stream while configuring options.
    _activeExternalAudioUrl = null;
    _configuringOpenEpoch = epoch;
    _firstFrameNotified = true;
    if (!_firstFrameCtrl.isClosed) {
      _firstFrameCtrl.add(false);
    }
    try {
      await _configureMpvDefaults(epoch);
    } finally {
      if (_configuringOpenEpoch == epoch) {
        _configuringOpenEpoch = null;
      }
    }
    if (_disposed || epoch != _openEpoch) return;
    await _audioSwitchQueue;
    if (_disposed || epoch != _openEpoch) return;
    await _player.open(Media(url, start: start), play: false);
    if (_disposed || epoch != _openEpoch) return;
    _firstFrameNotified = false;
  }

  static bool _hasRealVideoTrack(Tracks tracks) =>
      tracks.video.any((t) => t.id != 'auto' && t.id != 'no');

  @visibleForTesting
  static Future<VideoTrackWaitResult> waitForLoadedVideoTrack({
    required Tracks initialTracks,
    required Stream<Tracks> tracksStream,
    required Stream<String> errorStream,
    required Future<void> abortSignal,
    void Function(String error)? onFatalError,
    Duration timeout = const Duration(seconds: 3),
  }) async {
    if (_hasRealVideoTrack(initialTracks)) return VideoTrackWaitResult.ready;
    final completer = Completer<VideoTrackWaitResult>();
    void finish(VideoTrackWaitResult result) {
      if (!completer.isCompleted) completer.complete(result);
    }

    unawaited(
      abortSignal.then(
        (_) => finish(VideoTrackWaitResult.aborted),
        onError: (_) => finish(VideoTrackWaitResult.aborted),
      ),
    );
    final tracksSub = tracksStream.listen((tracks) {
      if (_hasRealVideoTrack(tracks)) finish(VideoTrackWaitResult.ready);
    }, onDone: () => finish(VideoTrackWaitResult.aborted));
    final errSub = errorStream.listen((err) {
      final trimmed = err.trim();
      if (trimmed.isNotEmpty && isFatalMpvOpenError(trimmed)) {
        onFatalError?.call(trimmed);
        finish(VideoTrackWaitResult.error);
      }
    }, onDone: () => finish(VideoTrackWaitResult.aborted));
    try {
      return await completer.future.timeout(
        timeout,
        onTimeout: () => VideoTrackWaitResult.timedOut,
      );
    } finally {
      await tracksSub.cancel();
      await errSub.cancel();
    }
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (_disposed || audioUrl.isEmpty) return;
    if (audioUrl == _activeExternalAudioUrl) {
      // Only short-circuit when no libmpv setAudioTrack call is currently in flight;
      // otherwise re-queue A so libmpv switches back to A and removes B.
      if (_inFlightSetAudioTrackCount == 0) {
        if (_pendingExternalAudioUrl != null) {
          _audioAttachSeq++;
          _pendingExternalAudioUrl = null;
        }
        return;
      }
    }
    final epoch = _openEpoch;
    final attachSeq = ++_audioAttachSeq;
    _pendingExternalAudioUrl = audioUrl;
    final isLiveSwitch = _activeExternalAudioUrl != null || _inFlightSetAudioTrackCount > 0;
    try {
      if (!isLiveSwitch) {
        final abortCompleter = Completer<void>();
        _openEpochWaiters.add(abortCompleter);
        final VideoTrackWaitResult waitResult;
        String? fatalError;
        try {
          waitResult = await waitForLoadedVideoTrack(
            initialTracks: _player.state.tracks,
            tracksStream: _player.stream.tracks,
            errorStream: _player.stream.error,
            abortSignal: abortCompleter.future,
            onFatalError: (err) => fatalError = err,
          );
        } finally {
          _openEpochWaiters.remove(abortCompleter);
        }
        if (_disposed || epoch != _openEpoch || attachSeq != _audioAttachSeq) {
          LogService.instance.log(
            '[MYOU_PLAYER] Skipping stale audio-add for $audioUrl (epoch changed)',
          );
          return;
        }
        if (waitResult == VideoTrackWaitResult.aborted ||
            waitResult == VideoTrackWaitResult.error) {
          final detail = fatalError != null ? ': $fatalError' : ' (${waitResult.name})';
          LogService.instance.log(
            '[MYOU_PLAYER] External audio attach failed for $audioUrl$detail',
          );
          throw StateError('External audio attach failed$detail');
        }
        if (waitResult == VideoTrackWaitResult.timedOut) {
          LogService.instance.log(
            '[MYOU_PLAYER] Timed out waiting for video track before audio-add',
          );
        }
      }
      final queuedSwitch = _audioSwitchQueue.then((_) async {
        if (_disposed || epoch != _openEpoch || attachSeq != _audioAttachSeq) return;
        final oldExternalIds = isLiveSwitch
            ? _player.state.tracks.audio
                  .where((t) => t.id != 'auto' && t.id != 'no' && t.title == 'external')
                  .map((t) => t.id)
                  .toList()
            : const <String>[];
        LogService.instance.log(
          '[MYOU_PLAYER] mpv setExternalAudio: $audioUrl (replace=$isLiveSwitch)',
        );
        _inFlightSetAudioTrackCount++;
        try {
          await _player.setAudioTrack(AudioTrack.uri(audioUrl, title: 'external'));
        } finally {
          _inFlightSetAudioTrackCount--;
        }
        if (_disposed || epoch != _openEpoch || attachSeq != _audioAttachSeq) return;
        _activeExternalAudioUrl = audioUrl;
        if (oldExternalIds.isNotEmpty) {
          final platform = _player.platform;
          if (platform is NativePlayer) {
            for (final id in oldExternalIds) {
              if (_disposed || epoch != _openEpoch || attachSeq != _audioAttachSeq) return;
              try {
                await platform.command(['audio-remove', id]);
              } catch (e) {
                LogService.instance.log('[MPV] audio-remove($id) error: $e');
              }
            }
          }
        }
      });
      _audioSwitchQueue = queuedSwitch.catchError((_) {});
      await queuedSwitch;
    } finally {
      if (attachSeq == _audioAttachSeq) {
        _pendingExternalAudioUrl = null;
      }
    }
  }

  @override
  Future<void> play() {
    if (_disposed) return Future<void>.value();
    LogService.instance.log('[MYOU_PLAYER] mpv play()');
    return _player.play();
  }

  @override
  Future<void> pause() {
    if (_disposed) return Future<void>.value();
    LogService.instance.log('[MYOU_PLAYER] mpv pause()');
    return _player.pause();
  }

  @override
  Future<void> playOrPause() {
    if (_disposed) return Future<void>.value();
    LogService.instance.log('[MYOU_PLAYER] mpv playOrPause()');
    return _player.playOrPause();
  }

  @override
  Future<void> setPlaybackSpeed(double speed) =>
      _disposed ? Future<void>.value() : _player.setRate(speed);

  @override
  Future<void> seek(Duration position) {
    if (_disposed) return Future<void>.value();
    LogService.instance.log('[MYOU_PLAYER] mpv seek(${position.inSeconds}s)');
    return _player.seek(position);
  }

  @override
  Future<void> stop() {
    if (_disposed) return Future<void>.value();
    _bumpOpenEpoch();
    _activeExternalAudioUrl = null;
    LogService.instance.log('[MYOU_PLAYER] mpv stop()');
    return _player.stop();
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    if (!kIsWeb && Platform.isAndroid) {
      return NativeSurfaceView(
        onSurfaceCreated: onSurfaceCreated,
        onSurfaceChanged: onSurfaceChanged,
        onSurfaceDestroyed: onSurfaceDestroyed,
      );
    }
    final controller = _videoController;
    if (controller == null) return const SizedBox.shrink();
    return Video(controller: controller, controls: NoVideoControls);
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _bumpOpenEpoch();
    for (final sub in _logSubs) {
      try {
        await sub.cancel();
      } catch (_) {
        // Subscription teardown must not block closing controllers or disposing libmpv.
      }
    }
    _logSubs.clear();
    await _firstFrameCtrl.close();
    await _aspectRatioCtrl.close();
    await _mpvLogCtrl.close();
    await _player.dispose();
  }
}
