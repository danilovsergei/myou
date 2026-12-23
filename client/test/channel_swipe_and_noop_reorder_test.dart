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

class _SwipeFailProxyClient extends ProxyClient {
  int orderCalls = 0;
  final List<WatchedChannelSummary> channels;

  _SwipeFailProxyClient(this.channels)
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
      channels;

  @override
  Future<void> hideWatchedChannel({required String channelId, required String name}) async {
    throw const ProxyHttpException(500, 'swipe error');
  }

  @override
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) async {
    orderCalls++;
  }
}

void main() {
  const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';

  final sample = [
    const WatchedChannelSummary(channelId: chA, name: 'Alpha Channel', watchCount: 20),
    const WatchedChannelSummary(channelId: chB, name: 'Beta Channel', watchCount: 10),
  ];

  test('computeReorderedPinnedChannels treats no-op drag on item 0 with zero pins as unchanged', () {
    final noop0 = computeReorderedPinnedChannels(sample, 0, 0);
    expect(identical(noop0.channels, sample), isTrue);
    expect(noop0.pinnedIds, isEmpty);

    final noop1 = computeReorderedPinnedChannels(sample, 0, 1);
    expect(identical(noop1.channels, sample), isTrue);
    expect(noop1.pinnedIds, isEmpty);
  });

  testWidgets('swipe-to-hide fast failure keeps row mounted cleanly and no-op drag skips POST',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _SwipeFailProxyClient(sample);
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

    // No-op drag on item 0 must NOT pin or call POST /api/channels/order.
    final list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
    list.onReorder?.call(0, 0);
    list.onReorder?.call(0, 1);
    await tester.pumpAndSettle();
    expect(proxy.orderCalls, 0);
    expect(find.byKey(const Key('channel_pin_$chA')), findsNothing);

    // Fast-failing swipe-to-hide animates back cleanly with zero framework exceptions.
    await tester.drag(find.byKey(const Key('watched_channel_$chA')), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('watched_channel_$chA')), findsOneWidget);
    expect(find.textContaining('swipe error'), findsOneWidget);
  });
}
