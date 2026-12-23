import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';

AppUpdateService _createNoopUpdateService() => AppUpdateService(
      httpClient: MockClient((_) async => http.Response('', 404)),
      versionDetailsProvider: () async => const AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: '1',
        gitCommit: 'test',
        formattedBuildTime: 'Dec 22, 12:00',
      ),
      deviceTargetProvider: () async => const {'target': 'arm64'},
    );

class _FakeSettingsService extends AppSettingsService {
  @override
  Future<void> load() async {}
}

class _DragPinProxyClient extends ProxyClient {
  List<WatchedChannelSummary> serverChannels;
  final List<List<String>> orderCalls = [];

  _DragPinProxyClient(this.serverChannels)
      : super(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async =>
      const [];

  @override
  Future<List<WatchedChannelSummary>> fetchWatchedChannels({
    int limit = 100,
    bool refresh = false,
  }) async =>
      serverChannels;

  @override
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) async {
    orderCalls.add(List<String>.from(pinnedChannelIds));
    final pinnedSet = pinnedChannelIds.toSet();
    final byKey = {for (final c in serverChannels) c.stableKey: c};
    serverChannels = [
      for (final id in pinnedChannelIds)
        if (byKey.containsKey(id)) byKey[id]!.copyWith(isPinned: true),
      for (final c in serverChannels)
        if (!pinnedSet.contains(c.stableKey)) c.copyWith(isPinned: false),
    ];
  }
}

void main() {
  const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
  const chC = 'UCcccccccccccccccccccccc';
  const chD = 'UCdddddddddddddddddddddd';

  List<WatchedChannelSummary> makeList({bool aPinned = false}) => [
        WatchedChannelSummary(channelId: chA, name: 'Alpha', watchCount: 40, isPinned: aPinned),
        const WatchedChannelSummary(channelId: chB, name: 'Beta', watchCount: 20),
        const WatchedChannelSummary(channelId: chC, name: 'Gamma', watchCount: 10),
        const WatchedChannelSummary(channelId: chD, name: 'Delta', watchCount: 5),
      ];

  group('computeReorderedPinnedChannels drag-up promotion regressions', () {
    test('pins unpinned channel dropped right below a single pinned channel', () {
      final result = computeReorderedPinnedChannels(makeList(aPinned: true), 2, 1);
      expect(result.pinnedIds, [chA, chC]);
      expect(result.channels.take(2).map((c) => c.channelId).toList(), [chA, chC]);
      expect(result.channels[1].isPinned, isTrue);
    });

    test('promotes and pins unpinned channel dragged up with zero existing pins', () {
      final result = computeReorderedPinnedChannels(makeList(), 3, 1);
      expect(result.pinnedIds, [chD]);
      expect(result.channels.first.channelId, chD);
      expect(result.channels.first.isPinned, isTrue);
    });

    test('promotes and pins unpinned channel dragged up past unpinned neighbors below pinned zone', () {
      final result = computeReorderedPinnedChannels(makeList(aPinned: true), 3, 2);
      expect(result.pinnedIds, [chA, chD]);
      expect(result.channels.take(2).map((c) => c.channelId).toList(), [chA, chD]);
      expect(result.channels[1].isPinned, isTrue);
    });

    test('dragging an unpinned channel down leaves list unchanged', () {
      final initial = makeList(aPinned: true);
      final result = computeReorderedPinnedChannels(initial, 1, 4);
      expect(identical(result.channels, initial), isTrue);
      expect(result.pinnedIds, [chA]);
    });
  });

  testWidgets('Phone dragging 1st channel to top then 2nd right below keeps both pinned after reload',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _DragPinProxyClient(makeList());
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: proxy,
          settingsService: _FakeSettingsService(),
          updateService: _createNoopUpdateService(),
          isTv: false,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('feed_tab_channels')));
    await tester.pumpAndSettle();

    // Drag Gamma (index 2) to top (index 0) -> pins [chC].
    var list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
    list.onReorder?.call(2, 0);
    await tester.pumpAndSettle();
    expect(proxy.orderCalls.last, [chC]);
    expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);

    // Drag Delta (index 3) right below Gamma (index 1) -> pins [chC, chD].
    list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
    list.onReorder?.call(3, 1);
    await tester.pumpAndSettle();
    expect(proxy.orderCalls.last, [chC, chD]);
    expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);
    expect(find.byKey(const Key('channel_pin_$chD')), findsOneWidget);

    // Verify rendered order keeps both Gamma and Delta at the top.
    final gammaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chC'))).dy;
    final deltaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chD'))).dy;
    final alphaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chA'))).dy;
    expect(gammaDy, lessThan(deltaDy));
    expect(deltaDy, lessThan(alphaDy));
  });
}
