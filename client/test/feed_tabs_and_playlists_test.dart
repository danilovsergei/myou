import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/settings_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeTabsProxyClient extends ProxyClient {
  List<RecommendedVideo> homeVideos = const [];
  List<RecommendedVideo> subVideos = const [];
  List<RecommendedVideo> histVideos = const [];
  List<PlaylistSummary> playlists = const [];
  Map<String, PlaylistVideosData> playlistVideosById = {};

  Object? subError;
  Object? histError;
  Object? playlistsError;
  Object? playlistVideosError;
  Future<List<RecommendedVideo>> Function(bool refresh)? onFetchSubscriptions;

  int homeCalls = 0;
  int subCalls = 0;
  int histCalls = 0;
  int playlistsCalls = 0;
  int playlistVideosCalls = 0;
  bool lastSubRefresh = false;

  _FakeTabsProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async {
    homeCalls++;
    return homeVideos;
  }

  @override
  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30, bool refresh = false}) async {
    subCalls++;
    lastSubRefresh = refresh;
    final override = onFetchSubscriptions;
    if (override != null) return override(refresh);
    if (subError != null) throw subError!;
    return subVideos;
  }

  @override
  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, bool refresh = false}) async {
    histCalls++;
    if (histError != null) throw histError!;
    return histVideos;
  }

  @override
  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50, bool refresh = false}) async {
    playlistsCalls++;
    if (playlistsError != null) throw playlistsError!;
    return playlists;
  }

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
    bool refresh = false,
  }) async {
    playlistVideosCalls++;
    if (playlistVideosError != null) throw playlistVideosError!;
    return playlistVideosById[playlistId] ??
        PlaylistVideosData(playlistId: playlistId, title: playlistId, videos: const []);
  }
}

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

  group('ProxyClient browse methods', () {
    test('calls expected endpoints with query params, URL encoding, and propagates HTTP errors', () async {
      final requestedUris = <Uri>[];
      final mockClient = MockClient((req) async {
        requestedUris.add(req.url);
        if (req.url.path == '/api/subscriptions') {
          return http.Response(jsonEncode({'videos': [{'id': 's1', 'title': 'S'}]}), 200);
        }
        if (req.url.path == '/api/history') {
          return http.Response(jsonEncode({'videos': [{'id': 'h1', 'title': 'H'}]}), 200);
        }
        if (req.url.path == '/api/playlists') {
          return http.Response(jsonEncode({'playlists': [{'id': 'WL', 'title': 'Watch later'}]}), 200);
        }
        if (req.url.path == '/api/playlists/PL_123/videos' ||
            req.url.path == '/api/playlists/PL%201%2F2/videos') {
          return http.Response(
            jsonEncode({'playlistId': 'PL_123', 'title': 'My List', 'videos': [{'id': 'p1', 'title': 'P'}]}),
            200,
          );
        }
        return http.Response(jsonEncode({'error': 'cookie expired'}), 503);
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);

      final subs = await client.fetchSubscriptions(limit: 12, refresh: true);
      expect(subs.single.id, 's1');
      expect(requestedUris.last.queryParameters, {'limit': '12', 'refresh': '1'});

      final hist = await client.fetchHistory(limit: 15);
      expect(hist.single.id, 'h1');
      expect(requestedUris.last.queryParameters, {'limit': '15'});

      final pls = await client.fetchPlaylists(limit: 20, refresh: true);
      expect(pls.single.id, 'WL');
      expect(requestedUris.last.queryParameters, {'limit': '20', 'refresh': '1'});

      final pv = await client.fetchPlaylistVideos('PL_123', limit: 25);
      expect(pv.playlistId, 'PL_123');
      expect(pv.videos.single.id, 'p1');
      expect(requestedUris.last.queryParameters, {'limit': '25'});

      await client.fetchPlaylistVideos('PL 1/2');
      expect(requestedUris.last.path, '/api/playlists/PL%201%2F2/videos');

      await expectLater(
        client.fetchPlaylistVideos('BAD_ID'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });
  });

  group('FeedScreen navigation tabs', () {
    testWidgets('Phone renders icon-only bottom bar, lazy-loads tabs, caches on switch, and refreshes active tab', (tester) async {
      final client = _FakeTabsProxyClient()
        ..homeVideos = const [homeVideo]
        ..subVideos = const [subVideo]
        ..histVideos = const [histVideo]
        ..playlists = const [samplePlaylist];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Icon-only bottom bar present with no visible label Text widgets inside it
      final bottomBar = find.byKey(const Key('phone_bottom_nav'));
      expect(bottomBar, findsOneWidget);
      expect(find.descendant(of: bottomBar, matching: find.byType(Text)), findsNothing);
      expect(find.byKey(const Key('feed_tab_home')), findsOneWidget);
      expect(find.byKey(const Key('feed_tab_subscriptions')), findsOneWidget);
      expect(find.byKey(const Key('feed_tab_history')), findsOneWidget);
      expect(find.byKey(const Key('feed_tab_playlists')), findsOneWidget);

      // Only Home loaded initially
      expect(client.homeCalls, 1);
      expect(client.subCalls, 0);
      expect(client.histCalls, 0);
      expect(client.playlistsCalls, 0);
      expect(find.text('Home Feed Video'), findsOneWidget);

      // Switch to Subscriptions -> fetches once
      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect(client.subCalls, 1);
      expect(find.text('Subscription Video'), findsOneWidget);

      // Switch back to Home and again to Subscriptions -> cached, no refetch
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect(client.homeCalls, 1);
      expect(client.subCalls, 1);

      // Refresh button refreshes active tab (Subscriptions)
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(client.subCalls, 2);
      expect(client.lastSubRefresh, isTrue);

      // Switch to History
      await tester.tap(find.byKey(const Key('feed_tab_history')));
      await tester.pumpAndSettle();
      expect(client.histCalls, 1);
      expect(find.text('Watched History Video'), findsOneWidget);

      // Switch to Playlists
      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      expect(client.playlistsCalls, 1);
      expect(find.text('Watch later'), findsOneWidget);
      expect(find.text('2 videos'), findsOneWidget);
    });

    testWidgets('Per-tab error state displays Retry button and recovers cleanly', (tester) async {
      final client = _FakeTabsProxyClient()
        ..homeVideos = const [homeVideo]
        ..subError = Exception('Cookies missing');

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Cookies missing'), findsOneWidget);

      client.subError = null;
      client.subVideos = const [subVideo];
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Subscription Video'), findsOneWidget);
    });

    testWidgets('Tapping a playlist opens PlaylistVideosScreen and invokes onSelectVideo', (tester) async {
      final client = _FakeTabsProxyClient()
        ..homeVideos = const [homeVideo]
        ..playlists = const [samplePlaylist]
        ..playlistVideosById = {
          'WL': const PlaylistVideosData(
            playlistId: 'WL',
            title: 'Watch later',
            subtitle: '2 videos',
            videos: [playlistVideo],
          ),
        };
      RecommendedVideo? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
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

    testWidgets('TV renders left D-pad navigation rail with TvFocusable tab items and switches tabs', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final client = _FakeTabsProxyClient()
        ..homeVideos = const [homeVideo]
        ..playlists = const [samplePlaylist];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rail = find.byKey(const Key('tv_nav_rail'));
      expect(rail, findsOneWidget);
      expect(find.descendant(of: rail, matching: find.byType(TvFocusable)), findsNWidgets(4));
      expect(find.byKey(const Key('phone_bottom_nav')), findsNothing);

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      expect(find.text('Watch later'), findsOneWidget);
    });

    testWidgets('TV playlists grid renders without overflow at 960x540 logical viewport', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakeTabsProxyClient()
        ..homeVideos = const [homeVideo]
        ..playlists = const [
          PlaylistSummary(
            id: 'PL1',
            title: 'A Very Long Playlist Title That Wraps Across Two Lines Cleanly',
            subtitle: 'Private • Updated today',
            videoCountText: '1,234 videos',
          ),
        ];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.textContaining('A Very Long Playlist Title'), findsOneWidget);
    });

    testWidgets('Tab buttons expose Tooltip and Semantics labels', (tester) async {
      final client = _FakeTabsProxyClient()..homeVideos = const [homeVideo];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      for (final label in ['Home', 'Subscriptions', 'History', 'Playlists']) {
        expect(find.byTooltip(label), findsOneWidget);
        expect(find.bySemanticsLabel(label), findsOneWidget);
      }
    });

    testWidgets('Discards stale tab response when server changes while fetch is in flight', (tester) async {
      final staleCompleter = Completer<List<RecommendedVideo>>();
      final client = _FakeTabsProxyClient()..homeVideos = const [homeVideo];
      var call = 0;
      client.onFetchSubscriptions = (refresh) {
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
      };

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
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

    testWidgets('PlaylistVideosScreen shows error/retry, empty state, and refresh-failure SnackBar', (tester) async {
      final client = _FakeTabsProxyClient()..playlistVideosError = Exception('Proxy 503');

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
      client.playlistVideosError = null;
      client.playlistVideosById = {
        'WL': const PlaylistVideosData(playlistId: 'WL', title: 'Watch later', videos: []),
      };
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('No playable videos in this playlist.'), findsOneWidget);

      // Refresh -> populated -> failing refresh surfaces SnackBar
      client.playlistVideosById = {
        'WL': const PlaylistVideosData(
          playlistId: 'WL',
          title: 'Watch later',
          videos: [playlistVideo],
        ),
      };
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(find.text('Saved Playlist Video'), findsOneWidget);

      client.playlistVideosError = Exception('Network dropped');
      await tester.tap(find.byIcon(Icons.refresh));
      await tester.pumpAndSettle();
      expect(find.text('Saved Playlist Video'), findsOneWidget);
      expect(find.textContaining('Network dropped'), findsOneWidget);
    });
  });
}
