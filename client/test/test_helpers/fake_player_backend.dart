import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:myou_client/player/player_backend.dart';

/// Shared configurable [PlayerBackend] fake for client tests.
class FakePlayerBackend extends PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  final List<String> ops = [];
  final List<String> props = [];
  final List<({String url, Duration? start})> opens = [];
  final List<String> externalAudioUrls = [];
  final List<Duration> seeks = [];
  final Widget? videoView;
  int stopCalls = 0;
  bool throwOnNextSpeed = false;
  bool throwOnNextExternalAudio = false;
  Future<void> Function(double speed)? onSetSpeed;
  Future<void> Function(Duration position)? onSeek;
  Future<void> Function(String key, String value)? onSetProperty;
  Future<void> Function(String url, Duration? start)? onOpen;
  void Function(int wid)? onSurfaceCreatedCb;
  FutureOr<void> Function()? onSurfaceDestroyedCb;

  bool _disposed = false;
  bool _playing = false;
  Duration currentPosition;
  Duration currentDuration;

  FakePlayerBackend({
    this.currentPosition = Duration.zero,
    this.currentDuration = const Duration(seconds: 120),
    this.videoView,
    this.onSeek,
  });

  int get openCalls => opens.length;
  List<String> get openUrls => opens.map((o) => o.url).toList();
  bool get disposed => _disposed;

  @override
  bool get isPlaying => _playing;

  @override
  Duration get position => currentPosition;

  @override
  Duration get duration => currentDuration;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<Duration> get positionStream => _posCtrl.stream;

  @override
  Stream<Duration> get durationStream => _durCtrl.stream;

  @override
  Stream<bool> get bufferingStream => _bufCtrl.stream;

  @override
  Stream<String> get errorStream => _errCtrl.stream;

  void emitPlaying(bool playing) {
    _playing = playing;
    if (!_disposed) _playingCtrl.add(playing);
  }

  void emitPosition(Duration pos) {
    currentPosition = pos;
    if (!_disposed) _posCtrl.add(pos);
  }

  void emitDuration(Duration dur) {
    currentDuration = dur;
    if (!_disposed) _durCtrl.add(dur);
  }

  void emitBuffering(bool buffering) {
    if (!_disposed) _bufCtrl.add(buffering);
  }

  void emitError(String message) {
    if (!_disposed) _errCtrl.add(message);
  }

  @override
  Future<void> setProperty(String key, String value) async {
    props.add('$key=$value');
    ops.add('prop:$key=$value');
    if (key == 'speed') {
      final parsed = double.tryParse(value);
      if (parsed != null && onSetSpeed != null) {
        await onSetSpeed!(parsed);
      } else if (throwOnNextSpeed) {
        throwOnNextSpeed = false;
        throw Exception('mpv speed failed');
      }
    }
    if (onSetProperty != null) {
      await onSetProperty!(key, value);
    }
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    if (onOpen != null) await onOpen!(url, start);
    opens.add((url: url, start: start));
    ops.add('open:$url');
    if (start != null) currentPosition = start;
    if (!_disposed) {
      _durCtrl.add(currentDuration);
      _posCtrl.add(currentPosition);
    }
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (throwOnNextExternalAudio) {
      throwOnNextExternalAudio = false;
      throw Exception('audio switch failed');
    }
    externalAudioUrls.add(audioUrl);
    ops.add('audio:$audioUrl');
  }

  @override
  Future<void> play() async {
    ops.add('play');
    _playing = true;
    if (!_disposed) _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    ops.add('pause');
    _playing = false;
    if (!_disposed) _playingCtrl.add(false);
  }

  @override
  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    if (onSeek != null) {
      await onSeek!(position);
      return;
    }
    seeks.add(position);
    ops.add('seek:${position.inSeconds}');
    currentPosition = position;
    if (!_disposed) _posCtrl.add(position);
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    ops.add('stop');
    _playing = false;
    if (!_disposed) _playingCtrl.add(false);
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    onSurfaceCreatedCb = onSurfaceCreated;
    onSurfaceDestroyedCb = onSurfaceDestroyed;
    return videoView ?? const SizedBox.expand(key: Key('fake_player_surface'));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await Future.wait([
      _playingCtrl.close(),
      _posCtrl.close(),
      _durCtrl.close(),
      _bufCtrl.close(),
      _errCtrl.close(),
    ]);
  }
}

class FakeFirstFramePlayerBackend extends FakePlayerBackend {
  final _firstFrameCtrl = StreamController<bool>.broadcast();

  FakeFirstFramePlayerBackend({super.currentPosition, super.currentDuration});

  @override
  bool get tracksFirstFrame => true;

  @override
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;

  void emitFirstFrame(bool ready) {
    if (!disposed) _firstFrameCtrl.add(ready);
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    if (!disposed) _firstFrameCtrl.add(false);
    await super.open(url, start: start);
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    await _firstFrameCtrl.close();
    await super.dispose();
  }
}

class FakeDiagnosticsPlayerBackend extends FakeFirstFramePlayerBackend {
  final _aspectRatioCtrl = StreamController<double>.broadcast();
  final _mpvLogCtrl = StreamController<({String prefix, String text})>.broadcast();

  final List<String> hwdecCalls = [];
  final Map<String, String?> propValues = {};
  int? mockVideoHeight;

  FakeDiagnosticsPlayerBackend({
    super.currentPosition,
    super.currentDuration,
    this.mockVideoHeight,
  });

  @override
  Stream<double> get aspectRatioStream => _aspectRatioCtrl.stream;

  @override
  Stream<({String prefix, String text})> get mpvLogStream => _mpvLogCtrl.stream;

  @override
  int? get videoHeight => mockVideoHeight;

  void emitAspectRatio(double ratio) {
    if (!disposed) _aspectRatioCtrl.add(ratio);
  }

  void emitLog(String prefix, String text) {
    if (!disposed) _mpvLogCtrl.add((prefix: prefix, text: text));
  }

  @override
  Future<String?> getProperty(String key) async => propValues[key];

  @override
  void setAndroidHwdec(String hwdec) {
    hwdecCalls.add(hwdec);
  }

  @override
  Future<void> dispose() async {
    if (disposed) return;
    await Future.wait([_aspectRatioCtrl.close(), _mpvLogCtrl.close()]);
    await super.dispose();
  }
}
