import 'dart:convert';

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

class _FakeProxyClient extends ProxyClient {
  List<WatchedChannelSummary> channelsToReturn;
  final List<({String channelId, String name})> hideCalls = [];
  final List<List<String>> orderCalls = [];
  Object? hideError;
  Object? orderError;

  _FakeProxyClient({required this.channelsToReturn})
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
      channelsToReturn;

  @override
  Future<void> hideWatchedChannel({required String channelId, required String name}) async {
    hideCalls.add((channelId: channelId, name: name));
    final err = hideError;
    if (err != null) throw err;
    channelsToReturn =
        channelsToReturn.where((c) => c.channelId != channelId && c.name != name).toList();
  }

  @override
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) async {
    orderCalls.add(List<String>.from(pinnedChannelIds));
    final err = orderError;
    if (err != null) throw err;
    final pinnedSet = pinnedChannelIds.toSet();
    final byKey = {for (final c in channelsToReturn) c.stableKey: c};
    channelsToReturn = [
      for (final id in pinnedChannelIds)
        if (byKey.containsKey(id)) byKey[id]!.copyWith(isPinned: true),
      for (final c in channelsToReturn)
        if (!pinnedSet.contains(c.stableKey)) c.copyWith(isPinned: false),
    ];
  }
}

void main() {
  const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
  const chC = 'UCcccccccccccccccccccccc';
  const chD = 'UCdddddddddddddddddddddd';

  List<WatchedChannelSummary> sample({bool aPinned = false, bool bPinned = false}) => [
        WatchedChannelSummary(
          channelId: chA,
          name: 'Alpha Channel',
          watchCount: 40,
          isPinned: aPinned,
          hasNewVideos: true,
          newVideoCount: 2,
        ),
        WatchedChannelSummary(
          channelId: chB,
          name: 'Beta Channel',
          watchCount: 20,
          isPinned: bPinned,
        ),
        const WatchedChannelSummary(
          channelId: chC,
          name: 'Gamma Channel',
          watchCount: 10,
          isSubscribed: true,
        ),
        const WatchedChannelSummary(
          channelId: chD,
          name: 'Delta Channel',
          watchCount: 5,
        ),
      ];

  group('WatchedChannelSummary.isPinned & stableKey', () {
    test('parses isPinned with false default and computes stableKey', () {
      final pinned = WatchedChannelSummary.fromJson({
        'channelId': chA,
        'name': 'Alpha',
        'isPinned': true,
      });
      expect(pinned.isPinned, isTrue);
      expect(pinned.stableKey, chA);

      final nameOnly = WatchedChannelSummary.fromJson({
        'name': 'Name Only',
      });
      expect(nameOnly.isPinned, isFalse);
      expect(nameOnly.stableKey, 'Name Only');
    });
  });

  group('ProxyClient hide & order endpoints', () {
    test('sends POST /api/channels/hide and POST /api/channels/order and throws on error', () async {
      final seen = <({String path, Map<String, dynamic> body})>[];
      var statusToReturn = 200;
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          seen.add((path: req.url.path, body: jsonDecode(req.body) as Map<String, dynamic>));
          return http.Response(
            statusToReturn == 200 ? '{"status":"ok"}' : '{"error":"bad"}',
            statusToReturn,
          );
        }),
      );
      addTearDown(client.dispose);

      await client.hideWatchedChannel(channelId: chA, name: 'Alpha');
      await client.updatePinnedChannels([chB, chA]);

      expect(seen[0].path, '/api/channels/hide');
      expect(seen[0].body, {'channelId': chA, 'name': 'Alpha'});
      expect(seen[1].path, '/api/channels/order');
      expect(seen[1].body, {'pinnedChannelIds': [chB, chA]});

      statusToReturn = 500;
      expect(
        () => client.hideWatchedChannel(channelId: chA, name: 'Alpha'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 500)),
      );
      expect(
        () => client.updatePinnedChannels([chA]),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 500)),
      );
    });
  });

  group('computeReorderedPinnedChannels', () {
    test('pins unpinned dragged to top, inserts between pins, reorders pins, and unpins below zone', () {
      // Drag unpinned chC (index 2) to top (index 0) -> pins chC.
      final step1 = computeReorderedPinnedChannels(sample(), 2, 0);
      expect(step1.pinnedIds, [chC]);
      expect(step1.channels.first.channelId, chC);
      expect(step1.channels.first.isPinned, isTrue);

      // Drag unpinned chD (index 3) to top (index 0) -> pins [chD, chC].
      final step2 = computeReorderedPinnedChannels(step1.channels, 3, 0);
      expect(step2.pinnedIds, [chD, chC]);
      expect(step2.channels.take(2).map((c) => c.channelId).toList(), [chD, chC]);

      // Drag unpinned chB (index 3) between chD and chC (newIndex = 1) -> pins [chD, chB, chC].
      final step3 = computeReorderedPinnedChannels(step2.channels, 3, 1);
      expect(step3.pinnedIds, [chD, chB, chC]);

      // Reorder pinned chC (index 2) to index 0 -> pins [chC, chD, chB].
      final step4 = computeReorderedPinnedChannels(step3.channels, 2, 0);
      expect(step4.pinnedIds, [chC, chD, chB]);

      // Drag pinned chC (index 0) below pinned zone (Flutter newIndex = 4 -> adjusted 3) -> unpins chC.
      final step5 = computeReorderedPinnedChannels(step4.channels, 0, 4);
      expect(step5.pinnedIds, [chD, chB]);
      expect(step5.channels.firstWhere((c) => c.channelId == chC).isPinned, isFalse);
    });
  });

  group('FeedScreen Phone Channels hide & reorder', () {
    testWidgets('hides via button and swipe, reorders, unpins, and rolls back on error at 360x800',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeProxyClient(channelsToReturn: sample());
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
      expect(tester.takeException(), isNull);

      // Click Hide button on Alpha Channel.
      await tester.tap(find.byKey(const Key('channel_hide_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.single.channelId, chA);
      expect(find.byKey(const Key('watched_channel_$chA')), findsNothing);

      // Swipe left on Delta Channel to hide.
      await tester.drag(find.byKey(const Key('watched_channel_$chD')), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.last.channelId, chD);
      expect(find.byKey(const Key('watched_channel_$chD')), findsNothing);

      // Trigger ReorderableListView.onReorder directly to drag Gamma (1) to top (0).
      final list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
      list.onReorder?.call(1, 0);
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chC]);
      expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);

      // Tap pin icon on Gamma to unpin.
      await tester.tap(find.byKey(const Key('channel_pin_$chC')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, isEmpty);
      expect(find.byKey(const Key('channel_pin_$chC')), findsNothing);

      // Reorder error rolls back order and shows SnackBar.
      proxy.orderError = const ProxyHttpException(500, 'order failed');
      final listForErr = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
      listForErr.onReorder?.call(1, 0);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('channel_pin_$chC')), findsNothing);
      expect(find.textContaining('order failed'), findsOneWidget);
      proxy.orderError = null;

      // Hide error rolls back item and shows SnackBar.
      proxy.hideError = const ProxyHttpException(500, 'disk error');
      await tester.tap(find.byKey(const Key('channel_hide_$chB')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('watched_channel_$chB')), findsOneWidget);
      expect(find.textContaining('disk error'), findsOneWidget);
    });
  });

  group('FeedScreen TV Channels manage mode', () {
    testWidgets('toggles manage mode, pins, moves, hides, and resets on tab switch at 1280x720',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeProxyClient(channelsToReturn: sample());
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: _FakeSettingsService(),
            updateService: _createNoopUpdateService(),
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tv_channels_manage_toggle')), findsOneWidget);
      expect(find.byKey(const Key('tv_channel_hide_$chA')), findsNothing);

      // Enter Manage mode.
      await tester.tap(find.byKey(const Key('tv_channels_manage_toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_channel_pin_$chA')), findsOneWidget);
      expect(find.byKey(const Key('tv_channel_hide_$chA')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Pin Beta then Alpha -> [chB, chA].
      await tester.tap(find.byKey(const Key('tv_channel_pin_$chB')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB]);

      await tester.tap(find.byKey(const Key('tv_channel_pin_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB, chA]);

      // Move Alpha left -> [chA, chB].
      await tester.tap(find.byKey(const Key('tv_channel_move_up_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chA, chB]);

      // Move Alpha right -> [chB, chA].
      await tester.tap(find.byKey(const Key('tv_channel_move_down_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB, chA]);

      // Unpin Alpha -> [chB].
      await tester.tap(find.byKey(const Key('tv_channel_pin_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB]);

      // Hide Gamma.
      await tester.tap(find.byKey(const Key('tv_channel_hide_$chC')));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.last.channelId, chC);
      expect(find.byKey(const Key('watched_channel_$chC')), findsNothing);

      // Switching away from Channels resets Manage mode.
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_channel_hide_$chA')), findsNothing);
    });
  });
}
