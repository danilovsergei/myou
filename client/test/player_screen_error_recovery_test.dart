import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;

  _FakeProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolved;
  }
}

class _NoopMediaBridge extends MediaServiceBridge {
  _NoopMediaBridge() : super(enabledOverride: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> stop() async {}
}

class _ControllablePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 120);
  int openCalls = 0;

  void emitBuffering(bool value) => _bufCtrl.add(value);
  void emitError(String error) => _errCtrl.add(error);
  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
  }

  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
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

  @override
  Future<void> setProperty(String key, String value) async {}

  @override
  Future<void> open(String url, {Duration? start}) async {
    openCalls++;
    _durCtrl.add(_duration);
    _posCtrl.add(_position);
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {}

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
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
    _position = position;
    _posCtrl.add(position);
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    return const SizedBox.expand(key: Key('fake_video_surface'));
  }

  @override
  Future<void> dispose() async {
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid123',
    title: 'Recovery Test Video',
    channel: 'Test Channel',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid123',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/vid123?itag=137'),
    ],
    audioUrl: 'http://proxy/stream/vid123?itag=140',
  );

  testWidgets('auto-retries once on fatal mpv open error and recovers without spinner', (tester) async {
    final proxy = _FakeProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 30),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.openCalls, 1);

    backend.emitBuffering(true);
    backend.emitError('Failed to open http://proxy/stream/vid123?itag=140.');
    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();

    expect(backend.openCalls, 2);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('surfaces error overlay and clears spinner when fatal mpv open error persists after auto-retry', (tester) async {
    final proxy = _FakeProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 30),
        ),
      ),
    );
    await tester.pumpAndSettle();

    backend.emitBuffering(true);
    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(backend.openCalls, 2);

    // Second failure after auto-retry should stop spinning and present error UI
    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pumpAndSettle();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Failed to open'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Logs'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(backend.openCalls, 3);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('ignores non-fatal decoder warnings while playing', (tester) async {
    final proxy = _FakeProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 30),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(backend.openCalls, 1);

    backend.emitError('Packet corrupt (stream = 0)');
    await tester.pump(const Duration(milliseconds: 60));

    expect(backend.openCalls, 1);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('mid-stream fatal error at position > 1s does not loop infinitely and suppresses stray buffering', (tester) async {
    final proxy = _FakeProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 30),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Advance position past 1s and fail mid-stream; open() re-emits pos=30s on retry,
    // which must NOT reset _autoRetryCount before playback advances beyond startAt + 2s.
    backend.emitPosition(const Duration(seconds: 30));
    backend.emitBuffering(true);
    backend.emitError('HTTP error 410 Gone');
    await tester.pump();

    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(backend.openCalls, 2);

    // Persistent failure immediately after retry must surface error overlay, not loop
    backend.emitError('Failed to recognize file format.');
    backend.emitBuffering(true);
    await tester.pumpAndSettle();

    expect(backend.openCalls, 2);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('resets auto-retry budget after genuine playback progress beyond startAt + 2s', (tester) async {
    final proxy = _FakeProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 30),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Consume first auto-retry
    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(backend.openCalls, 2);

    // Genuine forward playback >= 2s clears retry budget
    backend.emitBuffering(false);
    backend.emitPosition(const Duration(seconds: 5));
    await tester.pump();

    // Next transient fatal error gets another auto-retry
    backend.emitError('HTTP error 403 Forbidden');
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(backend.openCalls, 3);
    expect(find.text('Retry'), findsNothing);
  });
}
