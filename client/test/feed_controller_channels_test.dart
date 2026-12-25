import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_chrome_widgets.dart';
import 'package:myou_client/ui/feed_controller.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_app_update_service.dart';

Map<String, dynamic> _channelJson(String id, String name) =>
    WatchedChannelSummary(channelId: id, name: name, watchCount: 5).toJson();

void main() {
  group('FeedController channel mutation races', () {
    test(
      'superseded failed hideChannel defers silent loadTab until active reorder completes',
      () async {
        final hideGate = Completer<http.Response>();
        final orderGate = Completer<http.Response>();
        final orderStarted = Completer<void>();
        final channelsRefetched = Completer<void>();
        addTearDown(() {
          if (!hideGate.isCompleted) hideGate.complete(http.Response('{}', 500));
          if (!orderGate.isCompleted) orderGate.complete(http.Response('{}', 500));
        });
        var channelsFetchCount = 0;
        final httpClient = MockClient((req) async {
          if (req.url.path == '/api/channels') {
            channelsFetchCount++;
            if (channelsFetchCount == 2 && !channelsRefetched.isCompleted) {
              channelsRefetched.complete();
            }
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
          }
          if (req.url.path == '/api/channels/hide') return hideGate.future;
          if (!orderStarted.isCompleted) orderStarted.complete();
          return orderGate.future;
        });
        addTearDown(httpClient.close);
        final proxy = ProxyClient(maxRetries: 0, httpClient: httpClient);
        addTearDown(proxy.dispose);
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.channels);
        expect(channelsFetchCount, 1);

        final hideFut = controller.hideChannel(controller.channels[1]);
        controller.togglePinChannel(controller.channels.first);
        await orderStarted.future;
        hideGate.complete(http.Response(jsonEncode({'error': 'hide fail'}), 500));
        await hideFut;
        await pumpEventQueue();

        // Must NOT trigger silent reload while reorder is still in flight.
        expect(channelsFetchCount, 1);

        orderGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
        await channelsRefetched.future;
        expect(channelsFetchCount, 2);
      },
    );

    test('selectTab leaving Channels prunes confirmed swipe-hidden channels', () async {
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((req) async {
          if (req.url.path == '/api/channels') {
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
          }
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }),
      );
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );
      addTearDown(controller.dispose);

      controller.selectTab(FeedTab.channels);
      await pumpEventQueue();
      expect(await controller.confirmSwipeHideChannel(controller.channels[1]), isTrue);
      // Still visible briefly for Dismissible animation before leaving tab.
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);

      controller.selectTab(FeedTab.home);
      expect(controller.channels.map((c) => c.channelId), ['UC1']);
    });

    test(
      'loadTab preserves hidden channel keys while another channel mutation is in flight',
      () async {
        final hideGate = Completer<http.Response>();
        addTearDown(() {
          if (!hideGate.isCompleted) hideGate.complete(http.Response('{}', 500));
        });
        final proxy = ProxyClient(
          maxRetries: 0,
          httpClient: MockClient((req) async {
            if (req.url.path == '/api/channels') {
              return http.Response(
                jsonEncode({
                  'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
                }),
                200,
              );
            }
            return hideGate.future;
          }),
        );
        addTearDown(proxy.dispose);
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.channels);
        final hideFut = controller.hideChannel(controller.channels[1]);
        expect(controller.channels.map((c) => c.channelId), ['UC1']);

        // Reload while hideChannel is still in flight -> UC2 must remain filtered out.
        await controller.loadTab(FeedTab.channels, refresh: true);
        expect(controller.channels.map((c) => c.channelId), ['UC1']);

        hideGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
        await hideFut;
        expect(controller.channels.map((c) => c.channelId), ['UC1']);
      },
    );

    test(
      'reorder rollback does not drop an in-flight swipe-hide channel before dismissal',
      () async {
        final swipeGate = Completer<http.Response>();
        final orderGate = Completer<http.Response>();
        addTearDown(() {
          if (!swipeGate.isCompleted) swipeGate.complete(http.Response('{}', 500));
          if (!orderGate.isCompleted) orderGate.complete(http.Response('{}', 500));
        });
        final proxy = ProxyClient(
          maxRetries: 0,
          httpClient: MockClient((req) async {
            if (req.url.path == '/api/channels') {
              return http.Response(
                jsonEncode({
                  'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
                }),
                200,
              );
            }
            if (req.url.path == '/api/channels/hide') return swipeGate.future;
            return orderGate.future;
          }),
        );
        addTearDown(proxy.dispose);
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.channels);
        final swipeFut = controller.confirmSwipeHideChannel(controller.channels[1]);
        controller.togglePinChannel(controller.channels.first);
        orderGate.complete(http.Response(jsonEncode({'error': 'order fail'}), 500));
        await pumpEventQueue();
        // In-flight Dismissible target UC2 stays present until dismissal finishes.
        expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);

        swipeGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
        expect(await swipeFut, isTrue);
      },
    );

    test('silent refresh failure clears loading flag when cached channels exist', () async {
      var failChannels = false;
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((req) async {
          if (failChannels) return http.Response(jsonEncode({'error': 'boom'}), 500);
          return http.Response(
            jsonEncode({
              'channels': [_channelJson('UC1', 'One')],
            }),
            200,
          );
        }),
      );
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.channels);
      failChannels = true;
      await controller.loadTab(FeedTab.channels, refresh: true, silent: true);
      expect(controller.isLoading(FeedTab.channels), isFalse);
      expect(controller.channels.map((c) => c.channelId), ['UC1']);
    });

    test('hideChannel rollback restores from confirmed channels', () async {
      final hideStarted = Completer<void>();
      final hideGate = Completer<http.Response>();
      var hideCalls = 0;
      addTearDown(() {
        if (!hideGate.isCompleted) hideGate.complete(http.Response('{}', 500));
      });
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((req) async {
          if (req.url.path == '/api/channels') {
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
          }
          if (req.url.path == '/api/channels/hide') {
            hideCalls++;
            if (!hideStarted.isCompleted) hideStarted.complete();
            return hideGate.future;
          }
          return http.Response('{}', 200);
        }),
      );
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.channels);
      final hideFut = controller.hideChannel(controller.channels.first);
      await hideStarted.future;
      expect(controller.channels.map((c) => c.channelId), ['UC2']);
      hideGate.complete(http.Response(jsonEncode({'error': 'hide fail'}), 500));
      await hideFut;
      expect(hideCalls, 1);
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);
    });

    test('loadTab during pending pin preserves order and defers reconcile', () async {
      final orderGate = Completer<http.Response>();
      final orderStarted = Completer<void>();
      final channelsRefetched = Completer<void>();
      var fetchCalls = 0;
      addTearDown(() {
        if (!orderGate.isCompleted) orderGate.complete(http.Response('{}', 500));
      });
      final httpClient = MockClient((req) async {
        if (req.url.path == '/api/channels') {
          fetchCalls++;
          if (fetchCalls == 3 && !channelsRefetched.isCompleted) {
            channelsRefetched.complete();
          }
          return http.Response(
            jsonEncode({
              'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
            }),
            200,
          );
        }
        if (!orderStarted.isCompleted) orderStarted.complete();
        return orderGate.future;
      });
      addTearDown(httpClient.close);
      final proxy = ProxyClient(maxRetries: 0, httpClient: httpClient);
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.channels);
      controller.togglePinChannel(controller.channels[1]);
      await orderStarted.future;
      expect(controller.channels.map((c) => c.channelId), ['UC2', 'UC1']);

      await controller.loadTab(FeedTab.channels, refresh: true);
      expect(controller.channels.map((c) => c.channelId), ['UC2', 'UC1']);

      orderGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
      await channelsRefetched.future;
      expect(fetchCalls, 3);
    });
  });
}
