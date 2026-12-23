import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/watch_progress_store.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ReconcileProxyClient extends ProxyClient {
  final WatchProgressStore customStore;
  RecommendedVideo serverVideo;

  _ReconcileProxyClient({required this.customStore, required this.serverVideo})
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  WatchProgressStore get watchProgress => customStore;

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
    bool refresh = false,
  }) async =>
      PlaylistVideosData(playlistId: playlistId, title: 'Playlist', videos: [serverVideo]);

  @override
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      [serverVideo];

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      ChannelVideosData(
        channelId: channelId,
        channelName: 'Channel',
        avatarUrl: '',
        videos: [serverVideo],
      );
}

double? _progressWidthFactor(WidgetTester tester, String videoId) {
  final barFinder = find.byKey(Key('video_progress_bar_$videoId'));
  if (barFinder.evaluate().isEmpty) return null;
  final frac = tester.widget<FractionallySizedBox>(
    find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
  );
  return frac.widthFactor;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('short videos stopped mid-way use percentage threshold instead of 5s margin', () {
    final store = WatchProgressStore();
    addTearDown(store.dispose);

    // 1s / 4s -> 25% (NOT 100%)
    store.record(
      videoId: 's4',
      position: const Duration(seconds: 1),
      duration: const Duration(seconds: 4),
    );
    expect(store.progressFor('s4')?.watchedPercent, 25);

    // 5s / 10s -> 50% (NOT 100%)
    store.record(
      videoId: 's10',
      position: const Duration(seconds: 5),
      duration: const Duration(seconds: 10),
    );
    expect(store.progressFor('s10')?.watchedPercent, 50);

    // 95% on short clip (e.g. 19s / 20s) -> 100%
    store.record(
      videoId: 's20',
      position: const Duration(seconds: 19),
      duration: const Duration(seconds: 20),
    );
    expect(store.progressFor('s20')?.watchedPercent, 100);

    // > 10s clip within 5s of end (e.g. 56s / 60s) -> 100%
    store.record(
      videoId: 's60',
      position: const Duration(seconds: 56),
      duration: const Duration(seconds: 60),
    );
    expect(store.progressFor('s60')?.watchedPercent, 100);
  });

  testWidgets('Playlist, Search, and Channel explicit refreshes reconcile expired local overrides', (tester) async {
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

      // Seed local override at 10%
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

      // Local override wins initially (10%)
      expect(_progressWidthFactor(tester, 'rv1'), closeTo(0.10, 0.001));

      // Advance clock past 2m reconciliation window and trigger explicit refresh
      now = now.add(const Duration(minutes: 3));
      if (isSearch) {
        await tester.drag(find.byKey(const Key('search_video_list')), const Offset(0, 300));
      } else {
        await tester.tap(find.byTooltip('Refresh'));
      }
      await tester.pumpAndSettle();

      // Server progress (80%) now wins
      expect(store.progressFor('rv1'), isNull);
      expect(_progressWidthFactor(tester, 'rv1'), closeTo(0.80, 0.001));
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
  });
}
