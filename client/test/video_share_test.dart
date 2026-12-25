import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/video_share_service.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/device_channel_mock.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

FakeProxyClient _shareProxy({
  required List<RecommendedVideo> videos,
  required ResolvedStreamData resolved,
}) => FakeProxyClient(
  onCheckHealth: (_) async => true,
  onRecommendations: (_, _) async => videos,
  onSearch: (_, _, _) async => SearchResults(videos: videos),
  onChannelVideos: (channelId, _, _) async => ChannelVideosData(
    channelId: channelId,
    channelName: 'Test Channel',
    avatarUrl: '',
    videos: videos,
  ),
  onResolve: (_, _) async => resolved,
);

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
      VideoStreamOption(
        height: 720,
        formatId: '136',
        url: 'http://proxy/stream/_qiwIU7-lR4?itag=136',
      ),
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
      VideoStreamOption(
        height: 720,
        formatId: '95',
        url: 'http://proxy/hls/live123/95.m3u8',
        hasAudio: true,
      ),
    ],
    audioUrl: '',
  );

  late List<({String text, String? subject})> sharedCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sharedCalls = [];
    mockDeviceChannel((call) async {
      if (call.method == 'shareText') {
        final args = call.arguments as Map;
        sharedCalls.add((text: args['text'] as String, subject: args['subject'] as String?));
      }
      return true;
    });
  });

  group('video_share_service', () {
    test('buildYouTubeUrl formats plain and timestamped URLs cleanly', () {
      expect(buildYouTubeUrl('_qiwIU7-lR4'), 'https://youtu.be/_qiwIU7-lR4');
      expect(
        buildYouTubeUrl('_qiwIU7-lR4', timestamp: const Duration(seconds: 125)),
        'https://youtu.be/_qiwIU7-lR4?t=125',
      );
      expect(
        buildYouTubeUrl('_qiwIU7-lR4', timestamp: Duration.zero),
        'https://youtu.be/_qiwIU7-lR4',
      );
      expect(
        buildYouTubeUrl('_qiwIU7-lR4', timestamp: const Duration(seconds: -5)),
        'https://youtu.be/_qiwIU7-lR4',
      );
      expect(buildYouTubeUrl('   '), '');
      expect(buildYouTubeUrl('  ab/c?d  '), 'https://youtu.be/ab%2Fc%3Fd');
    });

    test('shareVideo invokes myou/device shareText method and rejects blank videoId', () async {
      MethodCall? captured;
      mockDeviceChannel((call) async {
        captured = call;
        return true;
      });

      await shareVideo(
        videoId: '_qiwIU7-lR4',
        title: 'Test Video',
        timestamp: const Duration(seconds: 90),
      );

      expect(captured?.method, 'shareText');
      expect(captured?.arguments, {
        'text': 'https://youtu.be/_qiwIU7-lR4?t=90',
        'subject': 'Test Video',
      });

      await shareVideo(videoId: '_qiwIU7-lR4', title: '   ');
      expect(captured?.arguments, {'text': 'https://youtu.be/_qiwIU7-lR4'});

      await expectLater(() => shareVideo(videoId: '   '), throwsA(isA<ArgumentError>()));
    });
  });

  group('Feed, Search, and Channel share icons', () {
    testWidgets('FeedScreen shows share icon on phone and shares without selecting video', (
      tester,
    ) async {
      RecommendedVideo? selected;
      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (v) => selected = v),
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

      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('video_share_button__qiwIU7-lR4')), findsNothing);
    });

    testWidgets('SearchScreen shows share icon on phone and hides it on TV', (tester) async {
      RecommendedVideo? selected;
      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: proxy, isTv: false, onSelectVideo: (v) => selected = v),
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
      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);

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
    testWidgets('shares plain link immediately at 0:00', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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
    });

    testWidgets('shares plain link immediately on live video with non-zero position', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final liveProxy = _shareProxy(videos: const [liveVideo], resolved: resolvedLive);
      addTearDown(liveProxy.dispose);
      final liveBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(liveBackend.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => liveBackend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: liveVideo, proxyClient: liveProxy, isTv: false),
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

      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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

    testWidgets(
      'uses resolved isLive=true to skip timestamp chooser even when widget video isLive=false',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());
        addTearDown(() => tester.view.resetDevicePixelRatio());

        final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedLive);
        addTearDown(proxy.dispose);
        final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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
      },
    );

    testWidgets('shows SnackBar when sharing fails', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      mockDeviceChannel((call) async {
        throw PlatformException(code: 'SHARE_FAILED', message: 'No app to share');
      });

      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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
      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(backend.dispose);

      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_share_button')), findsNothing);

      tester.view.physicalSize = const Size(1920, 1080);
      final tvBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(tvBackend.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => tvBackend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(
              key: const ValueKey('player_tv'),
              video: sampleVideo,
              proxyClient: proxy,
              isTv: true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_share_button')), findsNothing);
    });

    testWidgets('portrait share button is icon-only and inline beside channel row at 360x800', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _shareProxy(videos: const [sampleVideo], resolved: resolvedVod);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final shareBtn = find.byKey(const Key('portrait_share_button'));
      final channelBtn = find.byKey(const Key('portrait_channel_button'));
      expect(shareBtn, findsOneWidget);
      expect(
        find.descendant(of: shareBtn, matching: find.byIcon(Icons.share_outlined)),
        findsOneWidget,
      );
      expect(find.descendant(of: shareBtn, matching: find.text('Share')), findsNothing);

      final shareCenter = tester.getCenter(shareBtn);
      final channelCenter = tester.getCenter(channelBtn);
      expect((shareCenter.dy - channelCenter.dy).abs(), lessThan(8.0));
      expect(shareCenter.dx, greaterThan(channelCenter.dx));
      expect(tester.takeException(), isNull);
    });
  });
}
