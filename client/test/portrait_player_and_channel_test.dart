import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

FakeProxyClient _portraitProxy({
  required ResolvedStreamData resolved,
  required ChannelVideosData channelVideos,
  Exception? Function()? errorProvider,
}) => FakeProxyClient(
  onResolve: (_, _) async => resolved,
  onChannelVideos: (_, _, _) async {
    final err = errorProvider?.call();
    if (err != null) throw err;
    return channelVideos;
  },
);

class _StatefulSurfaceView extends StatefulWidget {
  const _StatefulSurfaceView();

  @override
  State<_StatefulSurfaceView> createState() => _StatefulSurfaceViewState();
}

class _StatefulSurfaceViewState extends State<_StatefulSurfaceView> {
  static int initCount = 0;

  @override
  void initState() {
    super.initState();
    initCount++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: Key('fake_video_surface'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    _StatefulSurfaceViewState.initCount = 0;
  });

  const video = RecommendedVideo(
    id: 'dQw4w9WgXcQ',
    title: 'Never Gonna Give You Up',
    channel: 'Rick Astley',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    thumbnailUrl: '',
    durationSeconds: 213,
    durationText: '3:33',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'dQw4w9WgXcQ',
    isLive: false,
    durationSeconds: 213,
    title: 'Never Gonna Give You Up (4K Remaster)',
    channel: 'Rick Astley',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    description: 'Official remastered music video.\nEnjoy the classics.',
    uploadDate: '20091025',
    videoStreams: [
      VideoStreamOption(
        height: 1080,
        formatId: '137',
        url: 'http://proxy/stream/dQw4w9WgXcQ?itag=137',
      ),
    ],
    audioUrl: 'http://proxy/stream/dQw4w9WgXcQ?itag=140',
  );

  const channelData = ChannelVideosData(
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    channelName: 'Rick Astley',
    avatarUrl: '',
    videos: [
      RecommendedVideo(
        id: 'newest1',
        title: 'Hold Me In Your Arms (2026)',
        channel: 'Rick Astley',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        thumbnailUrl: '',
        durationSeconds: 277,
        durationText: '4:37',
      ),
      RecommendedVideo(
        id: 'older2',
        title: 'Together Forever',
        channel: 'Rick Astley',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        thumbnailUrl: '',
        durationSeconds: 205,
        durationText: '3:25',
      ),
    ],
  );

  testWidgets(
    'ChannelScreen shows header, newest-to-oldest videos, tap callback, and preserves items on refresh error',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Exception? channelError;
      final proxy = _portraitProxy(
        resolved: resolved,
        channelVideos: channelData,
        errorProvider: () => channelError,
      );
      addTearDown(proxy.dispose);
      RecommendedVideo? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
            initialChannelName: 'Rick Astley',
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => picked = v,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('channel_header')), findsOneWidget);
      expect(find.text('Rick Astley'), findsAtLeastNWidgets(1));

      final firstTop = tester.getTopLeft(find.text('Hold Me In Your Arms (2026)')).dy;
      final secondTop = tester.getTopLeft(find.text('Together Forever')).dy;
      expect(firstTop, lessThan(secondTop));

      await tester.tap(find.text('Hold Me In Your Arms (2026)'));
      await tester.pump();
      expect(picked?.id, 'newest1');

      // Refresh error with populated list surfaces SnackBar without wiping items
      channelError = Exception('Channel fetch failed');
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(find.textContaining('Channel fetch failed'), findsOneWidget);
      expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);
    },
  );

  testWidgets('ChannelScreen shows Retry on initial error and recovers when cleared', (
    tester,
  ) async {
    Exception? channelError = Exception('Channel fetch failed');
    final proxy = _portraitProxy(
      resolved: resolved,
      channelVideos: channelData,
      errorProvider: () => channelError,
    );
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UC_EMPTY_ERR',
          initialChannelName: 'Err Channel',
          proxyClient: proxy,
          isTv: false,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    channelError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);
  });

  testWidgets('ChannelScreen renders TV focusable grid', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _portraitProxy(resolved: resolved, channelVideos: channelData);
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
          initialChannelName: 'Rick Astley',
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TvFocusable), findsAtLeastNWidgets(2));
  });

  testWidgets(
    'Portrait phone player pins video at top, shows title, channel button, upload date, description, and opens ChannelScreen',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _portraitProxy(resolved: resolved, channelVideos: channelData);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(videoView: const _StatefulSurfaceView());
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final viewportFinder = find.byKey(const Key('portrait_video_viewport'));
      final detailsFinder = find.byKey(const Key('portrait_video_details'));
      expect(viewportFinder, findsOneWidget);
      expect(detailsFinder, findsOneWidget);

      final viewportRect = tester.getRect(viewportFinder);
      expect(viewportRect.top, lessThanOrEqualTo(60));
      expect(viewportRect.height, closeTo(412 * 9 / 16, 2.0));

      final titleRect = tester.getRect(find.byKey(const Key('portrait_video_title')));
      expect(titleRect.top, greaterThanOrEqualTo(viewportRect.bottom));
      expect(find.text('Never Gonna Give You Up (4K Remaster)'), findsAtLeastNWidgets(1));

      expect(find.byKey(const Key('portrait_channel_button')), findsOneWidget);
      expect(find.textContaining('Oct 25, 2009'), findsOneWidget);
      expect(find.textContaining('Official remastered music video.'), findsOneWidget);

      await tester.tap(find.byKey(const Key('portrait_channel_button')));
      await tester.pumpAndSettle();

      expect(backend.stopCalls, 1);
      expect(find.byType(ChannelScreen), findsOneWidget);
      expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);
    },
  );

  testWidgets('Landscape phone player uses fullscreen layout without portrait details panel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(915, 412);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _portraitProxy(resolved: resolved, channelVideos: channelData);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(videoView: const _StatefulSurfaceView());
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('portrait_video_viewport')), findsNothing);
    expect(find.byKey(const Key('portrait_video_details')), findsNothing);
  });

  testWidgets(
    'Portrait to landscape rotation preserves video view state without stopping playback',
    (tester) async {
      _StatefulSurfaceViewState.initCount = 0;
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _portraitProxy(resolved: resolved, channelVideos: channelData);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(videoView: const _StatefulSurfaceView());
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_StatefulSurfaceViewState.initCount, 1);
      expect(find.byKey(const Key('portrait_video_details')), findsOneWidget);

      tester.view.physicalSize = const Size(915, 412);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_video_details')), findsNothing);
      expect(_StatefulSurfaceViewState.initCount, 1);
      expect(backend.stopCalls, 0);

      tester.view.physicalSize = const Size(412, 915);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_video_details')), findsOneWidget);
      expect(_StatefulSurfaceViewState.initCount, 1);
      expect(backend.stopCalls, 0);
    },
  );

  testWidgets(
    'Default ChannelScreen pushes PlayerScreen when a channel video is tapped and returns on back',
    (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _portraitProxy(resolved: resolved, channelVideos: channelData);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(videoView: const _StatefulSurfaceView());
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: ChannelScreen(
              channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
              initialChannelName: 'Rick Astley',
              proxyClient: proxy,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Hold Me In Your Arms (2026)'));
      await tester.pumpAndSettle();

      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(backend.openUrls, ['http://proxy/stream/dQw4w9WgXcQ?itag=137']);

      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pumpAndSettle();

      expect(find.byType(ChannelScreen), findsOneWidget);
      expect(backend.stopCalls, 1);
    },
  );
}
