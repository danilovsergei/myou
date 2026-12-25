import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_controller.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const mainVideo = RecommendedVideo(
    id: 'main_vid',
    title: 'Main Video',
    channel: 'Main Channel',
    channelId: 'UC_MAIN',
    thumbnailUrl: '',
    durationSeconds: 180,
    durationText: '3:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'main_vid',
    isLive: false,
    durationSeconds: 180,
    description: 'Main description',
    videoStreams: [
      VideoStreamOption(
        height: 1080,
        formatId: '137',
        url: 'http://proxy/stream/main_vid?itag=137',
      ),
    ],
    audioUrl: 'http://proxy/stream/main_vid?itag=140',
  );

  const related = [
    RecommendedVideo(
      id: 'rel_1',
      title: 'Related One',
      channel: 'Channel One',
      thumbnailUrl: '',
      durationSeconds: 245,
      durationText: '4:05',
      uploadDate: '1d ago',
    ),
    RecommendedVideo(
      id: 'rel_2',
      title: 'Related Two',
      channel: 'Channel Two',
      thumbnailUrl: '',
      durationSeconds: 600,
      durationText: '10:00',
      uploadDate: '3d ago',
    ),
  ];

  testWidgets(
    'Portrait phone shows related videos below description and tapping flushes progress and selects video',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final watchReports = <({String videoId, Map<String, dynamic> payload})>[];
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => resolved,
        onRelatedVideos: (_, _, _) async => related,
        onReportWatchProgress: (videoId, payload) async {
          watchReports.add((videoId: videoId, payload: Map<String, dynamic>.from(payload)));
        },
      );
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      RecommendedVideo? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(
              video: mainVideo,
              proxyClient: proxy,
              isTv: false,
              onSelectRelatedVideo: (v) => selected = v,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('portrait_related_videos')), findsOneWidget);
      expect(find.text('Related One'), findsOneWidget);
      expect(find.text('Related Two'), findsOneWidget);

      backend.emitPosition(const Duration(seconds: 8));
      await tester.pump();
      backend.emitPosition(const Duration(seconds: 15));
      await tester.pump();

      await tester.tap(find.byKey(const Key('related_video_card_rel_1')));
      await tester.pumpAndSettle();

      expect(selected?.id, 'rel_1');
      expect(watchReports.any((r) => r.payload['event'] == 'exit'), isTrue);
    },
  );

  testWidgets('Landscape phone swipe-up opens related carousel, swipe-down closes, tap selects', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = FakeProxyClient(
      onResolve: (_, _) async => resolved,
      onRelatedVideos: (_, _, _) async => related,
    );
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            onSelectRelatedVideo: (v) => selected = v,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    // Swipe up opens carousel
    await tester.fling(find.byKey(const Key('fake_player_surface')), const Offset(0, -160), 600);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);
    expect(find.text('Related One'), findsOneWidget);

    // Swipe down dismisses carousel
    await tester.fling(
      find.byKey(const Key('fullscreen_related_carousel')),
      const Offset(0, 160),
      600,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    // Tap Up next pill to open and select second card
    await tester.tap(find.byKey(const Key('fullscreen_up_next_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);

    await tester.tap(find.byKey(const Key('related_video_card_rel_2')));
    await tester.pumpAndSettle();
    expect(selected?.id, 'rel_2');
  });

  Future<({FocusNode progressFocus, RecommendedVideo? Function() selected})> pumpTvCarouselPlayer(
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = FakeProxyClient(
      onResolve: (_, _) async => resolved,
      onRelatedVideos: (_, _, _) async => related,
    );
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerEnvironment(
                      backendFactory: () => backend,
                      mediaServiceBridge: NoopMediaServiceBridge(),
                      child: PlayerScreen(
                        video: mainVideo,
                        proxyClient: proxy,
                        isTv: true,
                        onSelectRelatedVideo: (v) => selected = v,
                      ),
                    ),
                  ),
                );
              },
              child: const Text('Launch'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Launch'));
    await tester.pumpAndSettle();

    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    final progressFocus = tester
        .widget<Focus>(find.descendant(of: progressFinder, matching: find.byType(Focus)).first)
        .focusNode!;
    return (progressFocus: progressFocus, selected: () => selected);
  }

  testWidgets('Google TV carousel closes via Back, close button, and Up without exiting player', (
    tester,
  ) async {
    final ctx = await pumpTvCarouselPlayer(tester);
    Future<void> openCarousel() async {
      ctx.progressFocus.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);
    }

    await openCarousel();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);
    expect(find.byKey(const Key('fake_player_surface')), findsOneWidget);

    await openCarousel();
    await tester.tap(find.byKey(const Key('close_related_carousel_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    await openCarousel();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);
  });

  testWidgets('Google TV D-pad Down opens carousel and tapping a card selects it', (tester) async {
    final ctx = await pumpTvCarouselPlayer(tester);
    ctx.progressFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('related_video_card_rel_1')));
    await tester.pumpAndSettle();
    expect(ctx.selected()?.id, 'rel_1');
  });

  testWidgets('Related fetch failure does not break playback', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = FakeProxyClient(
      onResolve: (_, _) async => resolved,
      onRelatedVideos: (_, _, _) async =>
          throw const ProxyHttpException(502, 'related unavailable'),
    );
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.isPlaying, isTrue);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byKey(const Key('portrait_related_videos')), findsOneWidget);
  });

  group('PlayerController related videos', () {
    PlayerController makeRelatedController(FakeProxyClient proxy) {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      return PlayerController(
        video: const RecommendedVideo(
          id: 'vid_rel',
          title: 'Main',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 120,
          durationText: '2:00',
        ),
        proxyClient: proxy,
        isTv: false,
        playerBackend: backend,
        mediaServiceBridge: NoopMediaServiceBridge(),
        isAndroid: false,
      );
    }

    test('loads videos, surfaces errors, and ignores inactive completions', () async {
      const rel = RecommendedVideo(
        id: 'r1',
        title: 'Related 1',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );
      var notifications = 0;
      late Future<List<RecommendedVideo>> Function(String, int, bool) handler;

      final proxy = FakeProxyClient(
        onRelatedVideos: (id, limit, refresh) => handler(id, limit, refresh),
      );
      addTearDown(proxy.dispose);
      final controller = makeRelatedController(proxy);
      addTearDown(controller.dispose);
      controller.addListener(() => notifications++);

      handler = (_, _, _) async => const [rel];
      await controller.engagement.loadRelatedVideos();
      expect(controller.engagement.relatedVideos.map((v) => v.id), ['r1']);
      expect(controller.engagement.relatedLoading, isFalse);
      expect(controller.engagement.relatedError, isNull);

      handler = (_, _, _) async => throw StateError('boom');
      await controller.engagement.loadRelatedVideos(refresh: true);
      expect(controller.engagement.relatedLoading, isFalse);
      expect(controller.engagement.relatedError, contains('boom'));

      final pending = Completer<List<RecommendedVideo>>();
      addTearDown(() {
        if (!pending.isCompleted) pending.complete(const []);
      });
      handler = (_, _, _) => pending.future;
      final loadFuture = controller.engagement.loadRelatedVideos(refresh: true);
      controller.dispose();
      final beforeComplete = notifications;
      pending.complete(const [rel]);
      await loadFuture;
      expect(notifications, beforeComplete);
    });

    test('ignores stale overlapping load responses', () async {
      final firstGate = Completer<List<RecommendedVideo>>();
      addTearDown(() {
        if (!firstGate.isCompleted) firstGate.complete(const []);
      });
      const freshVideo = RecommendedVideo(
        id: 'fresh',
        title: 'Fresh Related',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );
      const staleVideo = RecommendedVideo(
        id: 'stale',
        title: 'Stale Related',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );
      var call = 0;
      final proxy = FakeProxyClient(
        onRelatedVideos: (_, _, _) {
          call++;
          if (call == 1) return firstGate.future;
          return Future.value([freshVideo]);
        },
      );
      addTearDown(proxy.dispose);
      final controller = makeRelatedController(proxy);
      addTearDown(controller.dispose);

      final f1 = controller.engagement.loadRelatedVideos();
      await controller.engagement.loadRelatedVideos(refresh: true);
      firstGate.complete([staleVideo]);
      await f1;

      expect(controller.engagement.relatedVideos.map((v) => v.id), ['fresh']);
      expect(controller.engagement.relatedLoading, isFalse);
    });
  });
}
