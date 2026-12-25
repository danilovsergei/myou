import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/settings_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_proxy_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const homeVideo = RecommendedVideo(
    id: 'home1',
    title: 'Home Feed Video',
    channel: 'Home Chan',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );
  const subVideo = RecommendedVideo(
    id: 'sub1',
    title: 'Subscription Video',
    channel: 'Sub Chan',
    thumbnailUrl: '',
    durationSeconds: 180,
    durationText: '3:00',
  );
  const histVideo = RecommendedVideo(
    id: 'hist1',
    title: 'Watched History Video',
    channel: 'Hist Chan',
    thumbnailUrl: '',
    durationSeconds: 300,
    durationText: '5:00',
    watchedPercent: 40,
    resumePositionSeconds: 120,
  );
  const samplePlaylist = PlaylistSummary(
    id: 'WL',
    title: 'Watch later',
    subtitle: 'Private • Updated today',
    thumbnailUrl: '',
    videoCountText: '2 videos',
  );
  const playlistVideo = RecommendedVideo(
    id: 'pv1',
    title: 'Saved Playlist Video',
    channel: 'Saved Chan',
    thumbnailUrl: '',
    durationSeconds: 90,
    durationText: '1:30',
  );

  group('Playlist models', () {
    test('PlaylistSummary and PlaylistVideosData parse from JSON', () {
      final summary = PlaylistSummary.fromJson({
        'id': 'PL123',
        'title': 'Favorites',
        'subtitle': 'Public',
        'thumbnailUrl': 'https://example.com/t.jpg',
        'videoCountText': '10 videos',
      });
      expect(summary.id, 'PL123');
      expect(summary.title, 'Favorites');
      expect(summary.subtitle, 'Public');
      expect(summary.thumbnailUrl, 'https://example.com/t.jpg');
      expect(summary.videoCountText, '10 videos');

      final data = PlaylistVideosData.fromJson({
        'playlistId': 'PL123',
        'title': 'Favorites',
        'subtitle': '10 videos',
        'videos': [
          {
            'id': 'v1',
            'title': 'Video One',
            'channel': 'Chan',
            'thumbnailUrl': '',
            'durationSeconds': 60,
            'durationText': '1:00',
          },
        ],
      });
      expect(data.playlistId, 'PL123');
      expect(data.title, 'Favorites');
      expect(data.videos, hasLength(1));
      expect(data.videos.first.id, 'v1');
    });
  });

  group('FeedScreen navigation tabs', () {
    testWidgets('Phone lazy-loads tabs, caches on switch, and refreshes active tab', (
      tester,
    ) async {
      var homeCalls = 0, subCalls = 0, histCalls = 0, playlistsCalls = 0;
      var lastSubRefresh = false;
      final client = FakeProxyClient(
        onRecommendations: (_, _) async {
          homeCalls++;
          return const [homeVideo];
        },
        onSubscriptions: (_, refresh) async {
          subCalls++;
          lastSubRefresh = refresh;
          return const [subVideo];
        },
        onHistory: (_, _) async {
          histCalls++;
          return const [histVideo];
        },
        onPlaylists: (_, _) async {
          playlistsCalls++;
          return const [samplePlaylist];
        },
      );
      addTearDown(client.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      final bottomBar = find.byKey(const Key('phone_bottom_nav'));
      expect(find.descendant(of: bottomBar, matching: find.byType(Text)), findsNothing);
      expect((homeCalls, subCalls, histCalls, playlistsCalls), (1, 0, 0, 0));

      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect((homeCalls, subCalls), (1, 1));

      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(subCalls, 2);
      expect(lastSubRefresh, isTrue);
    });

    testWidgets('Phone loads History and Playlists tabs on selection', (tester) async {
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => const [homeVideo],
        onHistory: (_, _) async => const [histVideo],
        onPlaylists: (_, _) async => const [samplePlaylist],
      );
      addTearDown(client.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_history')));
      await tester.pumpAndSettle();
      expect(find.text('Watched History Video'), findsOneWidget);
      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      expect(find.text('Watch later'), findsOneWidget);
      expect(find.text('2 videos'), findsOneWidget);
    });

    testWidgets('Per-tab error state displays Retry button and recovers cleanly', (tester) async {
      Exception? subError = Exception('Cookies missing');
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => const [homeVideo],
        onSubscriptions: (_, _) async {
          if (subError != null) throw subError;
          return const [subVideo];
        },
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cookies missing'), findsOneWidget);

      subError = null;
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Subscription Video'), findsOneWidget);
    });

    testWidgets('Tapping a playlist opens PlaylistVideosScreen and invokes onSelectVideo', (
      tester,
    ) async {
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => const [homeVideo],
        onPlaylists: (_, _) async => const [samplePlaylist],
        onPlaylistVideos: (_, _, _) async => const PlaylistVideosData(
          playlistId: 'WL',
          title: 'Watch later',
          subtitle: '2 videos',
          videos: [playlistVideo],
        ),
      );
      addTearDown(client.dispose);
      RecommendedVideo? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (v) => selected = v),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Watch later'));
      await tester.pumpAndSettle();

      expect(find.byType(PlaylistVideosScreen), findsOneWidget);
      expect(find.text('Saved Playlist Video'), findsOneWidget);
      await tester.tap(find.text('Saved Playlist Video'));
      await tester.pump();
      expect(selected?.id, 'pv1');
    });

    testWidgets(
      'TV renders left D-pad navigation rail with TvFocusable tab items and switches tabs',
      (tester) async {
        tester.view.physicalSize = const Size(1920, 1080);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final client = FakeProxyClient(
          onRecommendations: (_, _) async => const [homeVideo],
          onPlaylists: (_, _) async => const [samplePlaylist],
        );
        addTearDown(client.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(proxyClient: client, isTv: true, onSelectVideo: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        final rail = find.byKey(const Key('tv_nav_rail'));
        expect(rail, findsOneWidget);
        expect(find.descendant(of: rail, matching: find.byType(TvFocusable)), findsNWidgets(5));
        expect(find.byKey(const Key('phone_bottom_nav')), findsNothing);

        await tester.tap(find.byKey(const Key('feed_tab_playlists')));
        await tester.pumpAndSettle();
        expect(find.text('Watch later'), findsOneWidget);
      },
    );

    testWidgets('TV playlists grid renders without overflow at 960x540 logical viewport', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = FakeProxyClient(
        onRecommendations: (_, _) async => const [homeVideo],
        onPlaylists: (_, _) async => const [
          PlaylistSummary(
            id: 'PL1',
            title: 'A Very Long Playlist Title That Wraps Across Two Lines Cleanly',
            subtitle: 'Private • Updated today',
            videoCountText: '1,234 videos',
          ),
        ],
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('A Very Long Playlist Title'), findsOneWidget);
    });

    testWidgets('Tab buttons expose Tooltip and Semantics labels', (tester) async {
      final client = FakeProxyClient(onRecommendations: (_, _) async => const [homeVideo]);
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Home', 'Subscriptions', 'History', 'Playlists']) {
        expect(find.byTooltip(label), findsOneWidget);
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
    });

    testWidgets('Discards stale tab response when server changes while fetch is in flight', (
      tester,
    ) async {
      final staleCompleter = Completer<List<RecommendedVideo>>();
      var call = 0;
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => const [homeVideo],
        onSubscriptions: (_, refresh) {
          call++;
          if (call == 1) return staleCompleter.future;
          return Future.value(const [
            RecommendedVideo(
              id: 'sub_fresh',
              title: 'Fresh Sub Video',
              channel: 'Chan',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ]);
        },
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      // Start slow Subscriptions fetch from old server
      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pump();
      expect(call, 1);

      // Simulate changing server URL in Settings while old fetch is still in flight
      await tester.tap(find.byKey(const Key('feed_settings_button')));
      await tester.pumpAndSettle();
      final settingsNav = Navigator.of(tester.element(find.byType(SettingsScreen)));
      settingsNav.pop(true);
      await tester.pumpAndSettle();

      expect(call, 2);
      expect(find.text('Fresh Sub Video'), findsOneWidget);

      // Now complete the stale first fetch and confirm it does NOT overwrite new server data
      staleCompleter.complete(const [subVideo]);
      await tester.pumpAndSettle();
      expect(find.text('Fresh Sub Video'), findsOneWidget);
      expect(find.text('Subscription Video'), findsNothing);
    });

    testWidgets(
      'PlaylistVideosScreen shows error/retry, empty state, and refresh-failure SnackBar',
      (tester) async {
        Exception? playlistVideosError = Exception('Proxy 503');
        var playlistData = const PlaylistVideosData(
          playlistId: 'WL',
          title: 'Watch later',
          videos: [],
        );
        final client = FakeProxyClient(
          onPlaylistVideos: (_, _, _) async {
            if (playlistVideosError != null) throw playlistVideosError;
            return playlistData;
          },
        );
        addTearDown(client.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlaylistVideosScreen(
              playlist: samplePlaylist,
              proxyClient: client,
              isTv: false,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.textContaining('Proxy 503'), findsOneWidget);

        // Retry -> empty state
        playlistVideosError = null;
        playlistData = const PlaylistVideosData(playlistId: 'WL', title: 'Watch later', videos: []);
        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();
        expect(find.text('No playable videos in this playlist.'), findsOneWidget);

        // Refresh -> populated -> failing refresh surfaces SnackBar
        playlistData = const PlaylistVideosData(
          playlistId: 'WL',
          title: 'Watch later',
          videos: [playlistVideo],
        );
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pumpAndSettle();
        expect(find.text('Saved Playlist Video'), findsOneWidget);

        playlistVideosError = Exception('Network dropped');
        await tester.tap(find.byIcon(Icons.refresh));
        await tester.pumpAndSettle();
        expect(find.text('Saved Playlist Video'), findsOneWidget);
        expect(find.textContaining('Network dropped'), findsOneWidget);
      },
    );
  });
}
