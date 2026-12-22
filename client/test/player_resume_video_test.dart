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

class _SimpleProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;

  _SimpleProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;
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

class _ResumeTestPlayerBackend implements PlayerBackend, FirstFrameAwarePlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();
  final _firstFrameCtrl = StreamController<bool>.broadcast();

  final List<String> props = [];
  void Function(int wid)? onSurfaceCreatedCb;
  void Function(int width, int height)? onSurfaceChangedCb;
  FutureOr<void> Function()? onSurfaceDestroyedCb;

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 120);

  void emitFirstFrame(bool ready) => _firstFrameCtrl.add(ready);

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
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;

  @override
  Future<void> setProperty(String key, String value) async {
    props.add('$key=$value');
  }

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
    onSurfaceCreatedCb = onSurfaceCreated;
    onSurfaceChangedCb = onSurfaceChanged;
    onSurfaceDestroyedCb = onSurfaceDestroyed;
    return const SizedBox.expand(key: Key('resume_test_surface'));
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
    id: 'vid_resume',
    title: 'Resume Video',
    channel: 'Test Channel',
    thumbnailUrl: 'https://i.ytimg.com/vi/vid_resume/hqdefault.jpg',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_resume',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid_resume?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/vid_resume?itag=140',
  );

  test('MediaKitPlayerBackend.shouldResetFirstFrameNotification resets on vid=auto and vo=gpu only', () {
    expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'auto'), isTrue);
    expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'gpu'), isTrue);
    expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'null'), isFalse);
    expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'no'), isFalse);
    expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('wid', '42'), isFalse);
    expect(
      MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'auto', voDetached: true),
      isFalse,
    );
    expect(
      MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'gpu', configuringOpen: true),
      isFalse,
    );
  });

  testWidgets('quick phone resume on directSurface disables video immediately and holds cover until firstFrame', (tester) async {
    final proxy = _SimpleProxyClient(resolved);
    final backend = _ResumeTestPlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
          backgroundVideoDisableDelay: const Duration(seconds: 60),
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(42);
    await tester.pump();
    backend.emitFirstFrame(true);
    backend.emitPosition(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    backend.props.clear();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump();

    expect(backend.props, ['vid=no', 'vo=null', 'wid=0']);
    backend.props.clear();

    // Return via hidden -> inactive -> onSurfaceCreated -> resumed
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.onSurfaceCreatedCb?.call(99);
    await tester.pump();

    expect(backend.props, ['android-surface-size=1920x1080', 'wid=99', 'vid=auto', 'vo=mediacodec_embed']);
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
  });

  testWidgets('long background resume holds cover across audio position ticks until firstFrame emits during inactive', (tester) async {
    final proxy = _SimpleProxyClient(resolved);
    final backend = _ResumeTestPlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
          backgroundVideoDisableDelay: const Duration(milliseconds: 20),
          resumeCoverTimeout: const Duration(seconds: 5),
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(42);
    await tester.pump();
    backend.emitFirstFrame(true);
    backend.emitPosition(const Duration(seconds: 15));
    await tester.pumpAndSettle();
    backend.props.clear();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();

    expect(backend.props, contains('vid=no'));
    backend.props.clear();

    // Return via hidden -> inactive -> onSurfaceCreated
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.onSurfaceCreatedCb?.call(99);
    await tester.pump();

    expect(backend.props, [
      'android-surface-size=1920x1080',
      'wid=99',
      'vid=auto',
      'vo=mediacodec_embed',
    ]);
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    // Audio continues ticking while video decoder restarts; cover must NOT lift early
    backend.emitPosition(const Duration(seconds: 40));
    backend.emitPosition(const Duration(seconds: 41));
    await tester.pump();
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    // First decoded frame during inactive lifts the cover cleanly
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
  });

  testWidgets('long background resume cover clears via safety timeout if firstFrame never emits', (tester) async {
    final proxy = _SimpleProxyClient(resolved);
    final backend = _ResumeTestPlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
          backgroundVideoDisableDelay: const Duration(milliseconds: 20),
          resumeCoverTimeout: const Duration(milliseconds: 50),
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(42);
    await tester.pump();
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.onSurfaceCreatedCb?.call(99);
    await tester.pump();
    expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
  });

  testWidgets('paused phone long background resume does not hide play button behind loading cover', (tester) async {
    final proxy = _SimpleProxyClient(resolved);
    final backend = _ResumeTestPlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
          backgroundVideoDisableDelay: const Duration(milliseconds: 20),
          resumeCoverTimeout: const Duration(seconds: 5),
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(42);
    await tester.pump();
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    await backend.pause();
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.onSurfaceCreatedCb?.call(99);
    await tester.pump();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
    expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
  });

  testWidgets('TV mode background and resume does not hide play button behind loading cover', (tester) async {
    final proxy = _SimpleProxyClient(resolved);
    final backend = _ResumeTestPlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
          resumeCoverTimeout: const Duration(seconds: 5),
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(42);
    await tester.pump();
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump();
    expect(backend.isPlaying, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    backend.onSurfaceCreatedCb?.call(99);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();

    expect(find.byKey(const Key('player_loading_cover')), findsNothing);
    expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
  });
}
