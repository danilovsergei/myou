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

class _ConfigurableProxyClient extends ProxyClient {
  ResolvedStreamData resolved;
  Completer<ResolvedStreamData>? pendingResolve;

  _ConfigurableProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (pendingResolve != null) {
      return pendingResolve!.future;
    }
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

class _FirstFramePlayerBackend implements PlayerBackend, FirstFrameAwarePlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();
  final _firstFrameCtrl = StreamController<bool>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 120);

  void emitFirstFrame(bool ready) => _firstFrameCtrl.add(ready);
  void emitBuffering(bool value) => _bufCtrl.add(value);
  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
  }

  void emitError(String err) => _errCtrl.add(err);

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
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;

  @override
  Future<void> setProperty(String key, String value) async {}

  @override
  Future<void> open(String url, {Duration? start}) async {
    _firstFrameCtrl.add(false);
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
    await _firstFrameCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid123',
    title: 'Cover Test Video',
    channel: 'Test Channel',
    thumbnailUrl: 'https://i.ytimg.com/vi/vid123/hqdefault.jpg',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid123',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/vid123?itag=137'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid123?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/vid123?itag=140',
  );

  test('MediaKitPlayerBackend.isFirstFrameLog matches mpv first-frame and restart-complete logs', () {
    expect(
      MediaKitPlayerBackend.isFirstFrameLog('cplayer', 'first video frame after restart shown'),
      isTrue,
    );
    expect(
      MediaKitPlayerBackend.isFirstFrameLog(
        'cplayer',
        'playback restart complete @ 0.000000, audio=playing, video=playing',
      ),
      isTrue,
    );
    expect(
      MediaKitPlayerBackend.isFirstFrameLog(
        'cplayer',
        'playback restart complete @ 0.000000, audio=playing, video=no',
      ),
      isFalse,
    );
    expect(MediaKitPlayerBackend.isFirstFrameLog('vd', 'Opening decoder h264'), isFalse);
    expect(MediaKitPlayerBackend.isFirstFrameLog('curl', 'Opening http://192.168.31.49:8090/stream/x'), isFalse);
  });

  testWidgets('holds opaque thumbnail loading cover and spinner until first frame renders, then lifts cleanly', (tester) async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = _ConfigurableProxyClient(resolved)..pendingResolve = pending;
    final backend = _FirstFramePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);
    expect(find.byKey(const Key('player_loading_thumbnail')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const Key('player_play_pause_button')), findsNothing);

    pending.complete(resolved);
    await tester.pump();
    await tester.pump();

    // open() & play() finished, but first frame has not rendered yet -> cover stays up
    expect(backend.isPlaying, isTrue);
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const Key('player_play_pause_button')), findsNothing);

    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);

    // Mid-playback seek buffering shows spinner WITHOUT bringing back thumbnail cover
    backend.emitBuffering(true);
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);

    backend.emitBuffering(false);
    await tester.pumpAndSettle();
  });

  testWidgets('re-shows loading thumbnail cover on quality switch until new stream renders first frame', (tester) async {
    final proxy = _ConfigurableProxyClient(resolved);
    final backend = _FirstFramePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);

    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p'));
    await tester.pump();

    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
  });

  testWidgets('clears loading thumbnail cover via position-advance fallback when firstFrameStream does not emit', (tester) async {
    final proxy = _ConfigurableProxyClient(resolved);
    final backend = _FirstFramePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    backend.emitPosition(Duration.zero);
    backend.emitPosition(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('hides loading cover and shows opaque error overlay when fatal open error persists', (tester) async {
    final proxy = _ConfigurableProxyClient(resolved);
    final backend = _FirstFramePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          errorRetryDelay: const Duration(milliseconds: 20),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();

    backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('ignores pre-seek position jump on quality switch and clears only after advancing past startAt', (tester) async {
    final proxy = _ConfigurableProxyClient(resolved);
    final backend = _FirstFramePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();
    backend.emitFirstFrame(true);
    backend.emitPosition(const Duration(seconds: 30));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p'));
    await tester.pump();
    await tester.pump();

    // Jumping from stale 0s -> startAt (30s) must NOT lift cover before advancing past 30s
    backend.emitPosition(Duration.zero);
    backend.emitPosition(const Duration(seconds: 30));
    await tester.pump();
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    backend.emitPosition(const Duration(seconds: 30, milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
  });
}
