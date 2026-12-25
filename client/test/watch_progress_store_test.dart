import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/watch_progress_store.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_proxy_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('WatchProgressStore core behavior', () {
    const base = RecommendedVideo(
      id: 'v1',
      title: 'Video 1',
      channel: 'Chan',
      thumbnailUrl: '',
      durationSeconds: 1000,
      durationText: '16:40',
      watchedPercent: 10,
      resumePositionSeconds: 100,
    );

    test('records mid-video progress and completion thresholds', () {
      final store = WatchProgressStore();
      addTearDown(store.dispose);
      var notifications = 0;
      store.addListener(() => notifications++);

      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 245),
        duration: const Duration(seconds: 1000),
      );
      final mid = store.applyTo(base);
      expect(mid.resumePositionSeconds, 245);
      expect(mid.watchedPercent, 25);
      expect(mid.effectiveResumePosition, const Duration(seconds: 245));
      expect(notifications, 1);

      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 996),
        duration: const Duration(seconds: 1000),
      );
      final completed = store.applyTo(base);
      expect(completed.watchedPercent, 100);
      expect(completed.effectiveResumePosition, isNull);
      expect(notifications, 2);
    });

    test('rewind to zero overrides stale server progress and deduplicates repeats', () {
      final store = WatchProgressStore();
      addTearDown(store.dispose);
      var notifications = 0;
      store.addListener(() => notifications++);

      const staleServer = RecommendedVideo(
        id: 'v1',
        title: 'Video 1',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 50,
        resumePositionSeconds: 300,
      );
      store.record(videoId: 'v1', position: Duration.zero, duration: const Duration(seconds: 600));
      final rewound = store.applyTo(staleServer);
      expect(rewound.resumePositionSeconds, isNull);
      expect(rewound.watchedPercent, isNull);
      expect(rewound.effectiveResumePosition, isNull);
      expect(notifications, 1);

      store.record(videoId: 'v1', position: Duration.zero, duration: const Duration(seconds: 600));
      expect(notifications, 1);
    });

    test(
      'ignores live streams, avoids completing short videos at 0s, and keeps unknown-duration percent',
      () {
        final store = WatchProgressStore();
        addTearDown(store.dispose);

        const liveVideo = RecommendedVideo(
          id: 'live1',
          title: 'Live',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: null,
          durationText: 'LIVE',
          isLive: true,
        );
        store.record(
          videoId: 'live1',
          position: const Duration(seconds: 120),
          duration: const Duration(seconds: 600),
          isLive: true,
        );
        expect(store.progressFor('live1'), isNull);
        expect(identical(store.applyTo(liveVideo), liveVideo), isTrue);

        const shortVideo = RecommendedVideo(
          id: 'short1',
          title: 'Short',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 4,
          durationText: '0:04',
        );
        store.record(
          videoId: 'short1',
          position: Duration.zero,
          duration: const Duration(seconds: 4),
        );
        final shortApplied = store.applyTo(shortVideo);
        expect(shortApplied.watchedPercent, isNull);
        expect(shortApplied.resumePositionSeconds, isNull);

        store.record(
          videoId: 'v_unknown_dur',
          position: const Duration(seconds: 120),
          duration: Duration.zero,
        );
        const serverWithPct = RecommendedVideo(
          id: 'v_unknown_dur',
          title: 'Unknown dur',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: null,
          durationText: '',
          watchedPercent: 40,
          resumePositionSeconds: 60,
        );
        final keptPct = store.applyTo(serverWithPct);
        expect(keptPct.resumePositionSeconds, 120);
        expect(keptPct.watchedPercent, 40);
      },
    );

    test('clear() resets state and dispose() suppresses further notifications', () {
      final store = WatchProgressStore();
      var notifications = 0;
      store.addListener(() => notifications++);

      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 245),
        duration: const Duration(seconds: 1000),
      );
      store.clear();
      expect(store.progressFor('v1'), isNull);
      expect(store.applyTo(base).resumePositionSeconds, 100);
      expect(notifications, 2);

      store.dispose();
      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 50),
        duration: const Duration(seconds: 600),
      );
      store.clear();
      expect(notifications, 2);
    });

    test('reconcileWithServer drops expired local overrides while keeping recent ones', () {
      var now = DateTime.utc(2026, 12, 22, 12, 0, 0);
      final store = WatchProgressStore(clock: () => now);
      addTearDown(store.dispose);

      store.record(
        videoId: 'old_vid',
        position: const Duration(seconds: 120),
        duration: const Duration(seconds: 600),
      );
      now = now.add(const Duration(minutes: 2));
      store.record(
        videoId: 'new_vid',
        position: const Duration(seconds: 240),
        duration: const Duration(seconds: 600),
      );

      // At t+3m: old_vid is 3m old (>= 2m cutoff -> dropped), new_vid is 1m old (kept)
      now = now.add(const Duration(minutes: 1));
      store.reconcileWithServer(const [
        RecommendedVideo(
          id: 'old_vid',
          title: 'Old',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 600,
          durationText: '10:00',
          watchedPercent: 90,
          resumePositionSeconds: 540,
        ),
        RecommendedVideo(
          id: 'new_vid',
          title: 'New',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 600,
          durationText: '10:00',
          watchedPercent: 10,
          resumePositionSeconds: 60,
        ),
      ]);

      expect(store.progressFor('old_vid'), isNull);
      expect(store.progressFor('new_vid')?.resumePositionSeconds, 240);
    });

    test('short videos stopped mid-way use percentage threshold instead of 5s margin', () {
      final store = WatchProgressStore();
      addTearDown(store.dispose);

      store.record(
        videoId: 's4',
        position: const Duration(seconds: 1),
        duration: const Duration(seconds: 4),
      );
      expect(store.progressFor('s4')?.watchedPercent, 25);

      store.record(
        videoId: 's10',
        position: const Duration(seconds: 5),
        duration: const Duration(seconds: 10),
      );
      expect(store.progressFor('s10')?.watchedPercent, 50);

      store.record(
        videoId: 's20',
        position: const Duration(seconds: 19),
        duration: const Duration(seconds: 20),
      );
      expect(store.progressFor('s20')?.watchedPercent, 100);

      store.record(
        videoId: 's60',
        position: const Duration(seconds: 56),
        duration: const Duration(seconds: 60),
      );
      expect(store.progressFor('s60')?.watchedPercent, 100);
    });
  });

  group('WatchProgressStore reconciliation', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    double? progressWidthFactor(WidgetTester tester, String videoId) {
      final barFinder = find.byKey(Key('video_progress_bar_$videoId'));
      if (barFinder.evaluate().isEmpty) return null;
      final frac = tester.widget<FractionallySizedBox>(
        find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
      );
      return frac.widthFactor;
    }

    testWidgets(
      'Playlist, Search, and Channel explicit refreshes reconcile expired local overrides',
      (tester) async {
        var now = DateTime.utc(2026, 12, 22, 13, 0, 0);
        const serverUpdated = RecommendedVideo(
          id: 'rv1',
          title: 'Refresh Video',
          channel: 'Chan',
          channelId: 'UC_1',
          thumbnailUrl: '',
          durationSeconds: 600,
          durationText: '10:00',
          watchedPercent: 80,
          resumePositionSeconds: 480,
        );

        Future<void> verifyScreenReconciles(
          Widget Function(ProxyClient proxy) builder, {
          bool isSearch = false,
        }) async {
          now = DateTime.utc(2026, 12, 22, 13, 0, 0);
          final store = WatchProgressStore(clock: () => now);
          final proxy = _ReconcileProxyClient(customStore: store, serverVideo: serverUpdated);
          addTearDown(proxy.dispose);

          store.record(
            videoId: 'rv1',
            position: const Duration(seconds: 60),
            duration: const Duration(seconds: 600),
          );

          await tester.pumpWidget(MaterialApp(home: builder(proxy)));
          if (isSearch) {
            await tester.enterText(find.byKey(const Key('search_query_field')), 'refresh');
            await tester.testTextInput.receiveAction(TextInputAction.search);
          }
          await tester.pumpAndSettle();

          expect(progressWidthFactor(tester, 'rv1'), closeTo(0.10, 0.001));

          now = now.add(const Duration(minutes: 3));
          if (isSearch) {
            await tester.drag(find.byKey(const Key('search_video_list')), const Offset(0, 300));
          } else {
            await tester.tap(find.byTooltip('Refresh'));
          }
          await tester.pumpAndSettle();

          expect(store.progressFor('rv1'), isNull);
          expect(progressWidthFactor(tester, 'rv1'), closeTo(0.80, 0.001));
        }

        await verifyScreenReconciles(
          (p) => PlaylistVideosScreen(
            playlist: const PlaylistSummary(id: 'PL1', title: 'Playlist'),
            proxyClient: p,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        );
        await verifyScreenReconciles(
          (p) => SearchScreen(proxyClient: p, isTv: false, onSelectVideo: (_) {}),
          isSearch: true,
        );
        await verifyScreenReconciles(
          (p) => ChannelScreen(
            channelId: 'UC_1',
            initialChannelName: 'Channel',
            proxyClient: p,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        );
      },
    );
  });
}

class _ReconcileProxyClient extends FakeProxyClient {
  final WatchProgressStore customStore;

  _ReconcileProxyClient({required this.customStore, required RecommendedVideo serverVideo})
    : super(
        onPlaylistVideos: (playlistId, _, _) async =>
            PlaylistVideosData(playlistId: playlistId, title: 'Playlist', videos: [serverVideo]),
        onSearch: (_, _, _) async => SearchResults(videos: [serverVideo]),
        onChannelVideos: (channelId, _, _) async => ChannelVideosData(
          channelId: channelId,
          channelName: 'Channel',
          avatarUrl: '',
          videos: [serverVideo],
        ),
      );

  @override
  WatchProgressStore get watchProgress => customStore;
}
