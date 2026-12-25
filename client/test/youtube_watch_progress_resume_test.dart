import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/ui/related_videos_widgets.dart';
import 'package:myou_client/ui/video_thumbnail_card.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

FakeProxyClient _resumeProxy({
  List<({String videoId, Map<String, dynamic> payload})>? watchReports,
}) => FakeProxyClient(
  onReportWatchProgress: watchReports == null
      ? null
      : (videoId, payload) async {
          watchReports.add((videoId: videoId, payload: payload));
        },
  onResolve: (videoId, _) async => ResolvedStreamData(
    youtubeId: videoId,
    title: 'Title $videoId',
    channel: 'Chan',
    channelId: 'UC_1',
    durationSeconds: 1718,
    isLive: false,
    videoStreams: [
      VideoStreamOption(
        height: 720,
        formatId: '22',
        url: 'https://example.com/$videoId.mp4',
        hasAudio: true,
      ),
    ],
    audioUrl: '',
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Thumbnail red watch progress bar', () {
    testWidgets('VideoThumbnailCard renders red bar for partial and full VOD', (tester) async {
      const partial = RecommendedVideo(
        id: 'p1',
        title: 'Partial',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 36,
        resumePositionSeconds: 360,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: VideoThumbnailCard(video: partial, compact: true)),
        ),
      );
      final barFinder = find.byKey(const Key('video_progress_bar_p1'));
      expect(barFinder, findsOneWidget);
      final frac = tester.widget<FractionallySizedBox>(
        find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
      );
      expect(frac.widthFactor, closeTo(0.36, 0.001));

      const done = RecommendedVideo(
        id: 'p_done',
        title: 'Done',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 100,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: VideoThumbnailCard(video: done, compact: true)),
        ),
      );
      final doneBar = find.byKey(const Key('video_progress_bar_p_done'));
      expect(doneBar, findsOneWidget);
      final doneFrac = tester.widget<FractionallySizedBox>(
        find.descendant(of: doneBar, matching: find.byType(FractionallySizedBox)),
      );
      expect(doneFrac.widthFactor, closeTo(1.0, 0.001));
    });

    testWidgets('VideoThumbnailCard hides red bar for unwatched and live videos', (tester) async {
      const unwatched = RecommendedVideo(
        id: 'p_new',
        title: 'New',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: VideoThumbnailCard(video: unwatched, compact: true)),
        ),
      );
      expect(find.byKey(const Key('video_progress_bar_p_new')), findsNothing);

      const live = RecommendedVideo(
        id: 'p_live',
        title: 'Live',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: 'LIVE',
        isLive: true,
        watchedPercent: 40,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: VideoThumbnailCard(video: live, compact: true)),
        ),
      );
      expect(find.byKey(const Key('video_progress_bar_p_live')), findsNothing);
    });

    testWidgets('PortraitRelatedVideosSection renders red progress bar on related thumbnails', (
      tester,
    ) async {
      const related = RecommendedVideo(
        id: 'rel_1',
        title: 'Related Partial',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 55,
        resumePositionSeconds: 330,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PortraitRelatedVideosSection(
                videos: const [related],
                loading: false,
                error: null,
                onRetry: () {},
                onSelectVideo: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('video_progress_bar_rel_1')), findsOneWidget);
    });
  });

  group('PlayerScreen auto-resume from YouTube watch progress', () {
    testWidgets('resumes partial VOD and starts WatchProgressTracker at resumePositionSeconds', (
      tester,
    ) async {
      final watchReports = <({String videoId, Map<String, dynamic> payload})>[];
      final proxy = _resumeProxy(watchReports: watchReports);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 1718));
      addTearDown(backend.dispose);

      const video = RecommendedVideo(
        id: 'sZ657Uon6jc',
        title: 'Partial VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1718,
        durationText: '28:38',
        watchedPercent: 36,
        resumePositionSeconds: 624,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.opens, hasLength(1));
      expect(backend.opens.first.start, const Duration(seconds: 624));

      backend.emitPosition(const Duration(seconds: 627));
      backend.emitPosition(const Duration(seconds: 630));
      await tester.pump();

      final startReport = watchReports.firstWhere(
        (r) => r.videoId == 'sZ657Uon6jc' && r.payload['event'] == 'start',
      );
      expect(startReport.payload['st'], 624.0);
    });

    Future<FakePlayerBackend> pumpResumePlayer(
      WidgetTester tester, {
      required String key,
      required RecommendedVideo video,
      Duration? initialPosition,
    }) async {
      final proxy = _resumeProxy();
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 1718));
      addTearDown(backend.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(
              key: ValueKey(key),
              video: video,
              initialPosition: initialPosition,
              proxyClient: proxy,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      return backend;
    }

    testWidgets('starts finished video from beginning', (tester) async {
      const finished = RecommendedVideo(
        id: 'done_1',
        title: 'Finished VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 100,
        resumePositionSeconds: 595,
      );
      final backend = await pumpResumePlayer(tester, key: 'done', video: finished);
      expect(backend.opens.first.start, isNull);
    });

    testWidgets('honors explicit initialPosition and Duration.zero overrides', (tester) async {
      const partial = RecommendedVideo(
        id: 'override_1',
        title: 'Override VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 30,
        resumePositionSeconds: 300,
      );
      final explicitBackend = await pumpResumePlayer(
        tester,
        key: 'override',
        video: partial,
        initialPosition: const Duration(seconds: 45),
      );
      expect(explicitBackend.opens.first.start, const Duration(seconds: 45));

      final zeroBackend = await pumpResumePlayer(
        tester,
        key: 'zero_override',
        video: partial,
        initialPosition: Duration.zero,
      );
      expect(zeroBackend.opens.first.start, isNull);
    });
  });
}
