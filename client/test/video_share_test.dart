import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/video_share_service.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeShareProxyClient extends ProxyClient {
  final List<RecommendedVideo> videos;
  final ResolvedStreamData resolved;

  _FakeShareProxyClient({
    required this.videos,
    required this.resolved,
  }) : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async => true;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async =>
      videos;

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30, bool refresh = false}) async =>
      videos;

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      ChannelVideosData(
        channelId: channelId,
        channelName: 'Test Channel',
        avatarUrl: '',
        videos: videos,
      );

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

class _FakePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 600);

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
    emitPosition(position);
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
    return const SizedBox.expand(key: Key('share_test_surface'));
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

  const sampleVideo = RecommendedVideo(
    id: '_qiwIU7-lR4',
    title: 'Test Video',
    channel: 'Test Channel',
    channelId: 'UCtest123',
    thumbnailUrl: 'https://i.ytimg.com/vi/_qiwIU7-lR4/hqdefault.jpg',
    durationSeconds: 600,
    durationText: '10:00',
  );

  const liveVideo = RecommendedVideo(
    id: 'live123',
    title: 'Live Stream',
    channel: 'Live Channel',
    channelId: 'UClive123',
    thumbnailUrl: 'https://i.ytimg.com/vi/live123/hqdefault.jpg',
    durationSeconds: null,
    durationText: 'LIVE',
    isLive: true,
  );

  const resolvedVod = ResolvedStreamData(
    youtubeId: '_qiwIU7-lR4',
    isLive: false,
    durationSeconds: 600,
    title: 'Test Video',
    channel: 'Test Channel',
    channelId: 'UCtest123',
    videoStreams: [
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/_qiwIU7-lR4?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/_qiwIU7-lR4?itag=140',
  );

  const resolvedLive = ResolvedStreamData(
    youtubeId: 'live123',
    isLive: true,
    durationSeconds: null,
    title: 'Live Stream',
    channel: 'Live Channel',
    channelId: 'UClive123',
    videoStreams: [
      VideoStreamOption(height: 720, formatId: '95', url: 'http://proxy/hls/live123/95.m3u8', hasAudio: true),
    ],
    audioUrl: '',
  );

  late List<({String text, String? subject})> sharedCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sharedCalls = [];
    VideoShareService.debugShareOverride = (text, {subject}) async {
      sharedCalls.add((text: text, subject: subject));
    };
  });

  tearDown(() {
    VideoShareService.debugShareOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('myou/device'), null);
  });

  group('VideoShareService', () {
    test('buildYouTubeUrl formats plain and timestamped URLs cleanly', () {
      expect(
        VideoShareService.buildYouTubeUrl('_qiwIU7-lR4'),
        'https://youtu.be/_qiwIU7-lR4',
      );
      expect(
        VideoShareService.buildYouTubeUrl('_qiwIU7-lR4', timestamp: const Duration(seconds: 125)),
        'https://youtu.be/_qiwIU7-lR4?t=125',
      );
      expect(
        VideoShareService.buildYouTubeUrl('_qiwIU7-lR4', timestamp: Duration.zero),
        'https://youtu.be/_qiwIU7-lR4',
      );
      expect(
        VideoShareService.buildYouTubeUrl('_qiwIU7-lR4', timestamp: const Duration(seconds: -5)),
        'https://youtu.be/_qiwIU7-lR4',
      );
      expect(VideoShareService.buildYouTubeUrl('   '), '');
      expect(
        VideoShareService.buildYouTubeUrl('  ab/c?d  '),
        'https://youtu.be/ab%2Fc%3Fd',
      );
    });

    test('shareVideo invokes myou/device shareText method and rejects blank videoId', () async {
      VideoShareService.debugShareOverride = null;
      MethodCall? captured;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('myou/device'), (call) async {
        captured = call;
        return true;
      });

      await VideoShareService.shareVideo(
        videoId: '_qiwIU7-lR4',
        title: 'Test Video',
        timestamp: const Duration(seconds: 90),
      );

      expect(captured?.method, 'shareText');
      expect(captured?.arguments, {
        'text': 'https://youtu.be/_qiwIU7-lR4?t=90',
        'subject': 'Test Video',
      });

      await VideoShareService.shareVideo(
        videoId: '_qiwIU7-lR4',
        title: '   ',
      );
      expect(captured?.arguments, {
        'text': 'https://youtu.be/_qiwIU7-lR4',
      });

      expect(
        () => VideoShareService.shareVideo(videoId: '   '),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('Feed, Search, and Channel share icons', () {
    testWidgets('FeedScreen shows share icon on phone and shares without selecting video', (tester) async {
      RecommendedVideo? selected;
      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('video_share_button__qiwIU7-lR4'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(selected, isNull);
      expect(sharedCalls, [(text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Test Video')]);
    });

    testWidgets('FeedScreen hides share icon on TV', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('video_share_button__qiwIU7-lR4')), findsNothing);
    });

    testWidgets('SearchScreen shows share icon on phone and hides it on TV', (tester) async {
      RecommendedVideo? selected;
      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.enterText(find.byType(TextField), 'oled');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('video_share_button__qiwIU7-lR4'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(selected, isNull);
      expect(sharedCalls, [(text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Test Video')]);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            key: const ValueKey('search_tv'),
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('search_query_button')));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'oled');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('video_share_button__qiwIU7-lR4')), findsNothing);
    });

    testWidgets('ChannelScreen shows share icon on phone and hides it on TV', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      RecommendedVideo? selected;
      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: 'UCtest123',
            initialChannelName: 'Test Channel',
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('video_share_button__qiwIU7-lR4'));
      expect(btn, findsOneWidget);
      await tester.ensureVisible(btn);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(selected, isNull);
      expect(sharedCalls, [(text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Test Video')]);

      tester.view.physicalSize = const Size(1920, 1080);
      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            key: const ValueKey('channel_tv'),
            channelId: 'UCtest123',
            initialChannelName: 'Test Channel',
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('video_share_button__qiwIU7-lR4')), findsNothing);
    });
  });

  group('Portrait PlayerScreen share button', () {
    testWidgets('shares plain link immediately at 0:00 and on live video', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('portrait_share_button'));
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('share_option_plain')), findsNothing);
      expect(sharedCalls, [(text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Test Video')]);

      // Live video with non-zero position also shares plain link immediately
      sharedCalls.clear();
      final liveProxy = _FakeShareProxyClient(videos: const [liveVideo], resolved: resolvedLive);
      final liveBackend = _FakePlayerBackend();
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('live_player'),
            video: liveVideo,
            proxyClient: liveProxy,
            isTv: false,
            playerBackend: liveBackend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      liveBackend.emitPosition(const Duration(seconds: 75));
      await tester.pump();

      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('share_option_timestamp')), findsNothing);
      expect(sharedCalls, [(text: 'https://youtu.be/live123', subject: 'Live Stream')]);
    });

    testWidgets('offers plain link and current timestamp when VOD position > 0', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      backend.emitPosition(const Duration(seconds: 125));
      await tester.pump();

      // Choose plain link
      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('share_option_plain')), findsOneWidget);
      expect(find.text('Share starting at 2:05'), findsOneWidget);

      await tester.tap(find.byKey(const Key('share_option_plain')));
      await tester.pumpAndSettle();
      expect(sharedCalls.last, (text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Test Video'));

      // Choose timestamped link
      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('share_option_timestamp')));
      await tester.pumpAndSettle();
      expect(sharedCalls.last, (text: 'https://youtu.be/_qiwIU7-lR4?t=125', subject: 'Test Video'));

      // Dismissing bottom sheet does not trigger share
      sharedCalls.clear();
      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(sharedCalls, isEmpty);
    });

    testWidgets('uses resolved isLive=true to skip timestamp chooser even when widget video isLive=false', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedLive);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      backend.emitPosition(const Duration(seconds: 75));
      await tester.pump();

      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('share_option_timestamp')), findsNothing);
      expect(sharedCalls, [(text: 'https://youtu.be/_qiwIU7-lR4', subject: 'Live Stream')]);
    });

    testWidgets('shows SnackBar when sharing fails', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      VideoShareService.debugShareOverride = (_, {subject}) async {
        throw PlatformException(code: 'SHARE_FAILED', message: 'No app to share');
      };

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('portrait_share_button')));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('No app to share'), findsOneWidget);
    });

    testWidgets('hides portrait share button in landscape phone and TV mode', (tester) async {
      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      final backend = _FakePlayerBackend();

      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_share_button')), findsNothing);

      tester.view.physicalSize = const Size(1920, 1080);
      final tvBackend = _FakePlayerBackend();
      addTearDown(tvBackend.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('player_tv'),
            video: sampleVideo,
            proxyClient: proxy,
            isTv: true,
            playerBackend: tvBackend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_share_button')), findsNothing);
    });

    testWidgets('portrait share button is icon-only and inline beside channel row at 360x800', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeShareProxyClient(videos: const [sampleVideo], resolved: resolvedVod);
      final backend = _FakePlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final shareBtn = find.byKey(const Key('portrait_share_button'));
      final channelBtn = find.byKey(const Key('portrait_channel_button'));
      expect(shareBtn, findsOneWidget);
      expect(find.descendant(of: shareBtn, matching: find.byIcon(Icons.share_outlined)), findsOneWidget);
      expect(find.descendant(of: shareBtn, matching: find.text('Share')), findsNothing);

      final shareCenter = tester.getCenter(shareBtn);
      final channelCenter = tester.getCenter(channelBtn);
      expect((shareCenter.dy - channelCenter.dy).abs(), lessThan(8.0));
      expect(shareCenter.dx, greaterThan(channelCenter.dx));
      expect(tester.takeException(), isNull);
    });
  });
}
