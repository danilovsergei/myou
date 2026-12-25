import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_chrome_widgets.dart';
import 'package:myou_client/ui/feed_controller.dart';

import 'test_helpers/fake_app_update_service.dart';

Map<String, dynamic> _videoJson(
  String id, {
  String channelId = 'UC1',
  String channel = 'Chan 1',
  bool canMarkNotInterested = true,
  bool canDontRecommendChannel = true,
}) => RecommendedVideo(
  id: id,
  title: 'Video $id',
  channel: channel,
  channelId: channelId,
  thumbnailUrl: '',
  durationSeconds: 60,
  durationText: '1:00',
  uploadDate: '1d ago',
  canMarkNotInterested: canMarkNotInterested,
  canDontRecommendChannel: canDontRecommendChannel,
).toJson();

Map<String, dynamic> _channelJson(String id, String name, {bool isPinned = false}) =>
    WatchedChannelSummary(
      channelId: id,
      name: name,
      avatarUrl: '',
      isSubscribed: true,
      watchCount: 5,
      isPinned: isPinned,
    ).toJson();

AppUpdateInfo _updateInfo({required bool hasUpdate, required String version}) => AppUpdateInfo(
  currentDetails: const AppVersionDetails(
    versionName: '1.0.0',
    buildNumber: '1',
    formattedBuildTime: '',
  ),
  latestVersionDisplay: version,
  latestBuildNumber: '2',
  apkName: 'myou-arm64.apk',
  sizeBytes: 100,
  hasUpdate: hasUpdate,
  downloadUrl: 'http://127.0.0.1:8090/download/myou-arm64.apk',
);

void main() {
  group('FeedController', () {
    test('constructor does not start loading until start() is called', () async {
      var hits = 0;
      var updateChecks = 0;
      final proxy = ProxyClient(
        httpClient: MockClient((_) async {
          hits++;
          return http.Response(
            jsonEncode({
              'videos': [_videoJson('v1')],
            }),
            200,
          );
        }),
      );
      final updates = FakeAppUpdateService.noop(
        onCheckForUpdates: (_) async {
          updateChecks++;
          return _updateInfo(hasUpdate: false, version: '1.0.0');
        },
      );
      final controller = FeedController(proxyClient: proxy, updateService: updates);

      addTearDown(proxy.dispose);
      addTearDown(controller.dispose);

      expect(hits, 0);
      expect(updateChecks, 0);
      expect(controller.activeTab, FeedTab.home);
      expect(controller.isLoaded(FeedTab.home), isFalse);

      controller.start();
      await pumpEventQueue();
      expect(hits, 1);
      expect(updateChecks, 1);
    });

    test('loadTab caches results, reports errors, and retries on handleAppResumed', () async {
      var homeCalls = 0;
      var failPlaylists = true;
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/recommendations') {
            homeCalls++;
            return http.Response(
              jsonEncode({
                'videos': [_videoJson('v1')],
              }),
              200,
            );
          }
          if (request.url.path == '/api/playlists') {
            if (failPlaylists) return http.Response(jsonEncode({'error': 'boom'}), 500);
            return http.Response(jsonEncode({'playlists': []}), 200);
          }
          return http.Response('{}', 200);
        }),
      );
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );

      addTearDown(proxy.dispose);
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.home);
      expect(controller.isLoaded(FeedTab.home), isTrue);
      expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['v1']);

      controller.selectTab(FeedTab.home);
      await pumpEventQueue();
      expect(homeCalls, 1);

      controller.selectTab(FeedTab.playlists);
      await pumpEventQueue();
      expect(controller.errorFor(FeedTab.playlists), contains('boom'));
      expect(controller.isLoading(FeedTab.playlists), isFalse);

      failPlaylists = false;
      controller.handleAppResumed();
      await pumpEventQueue();
      expect(controller.errorFor(FeedTab.playlists), isNull);
      expect(controller.isLoaded(FeedTab.playlists), isTrue);
    });

    test('resetForServerChange ignores stale loadTab and stale checkForUpdatesSilent', () async {
      final staleHome = Completer<http.Response>();
      final staleUpdate = Completer<AppUpdateInfo>();
      var homeCall = 0;
      var updateCall = 0;

      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/recommendations') {
            homeCall++;
            if (homeCall == 1) return staleHome.future;
            return http.Response(
              jsonEncode({
                'videos': [_videoJson('fresh_v')],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );
      final updates = FakeAppUpdateService.noop(
        onCheckForUpdates: (_) {
          updateCall++;
          if (updateCall == 1) return staleUpdate.future;
          return Future.value(_updateInfo(hasUpdate: true, version: '2.0.0'));
        },
      );
      final controller = FeedController(proxyClient: proxy, updateService: updates);

      addTearDown(proxy.dispose);
      addTearDown(controller.dispose);

      final firstLoad = controller.loadTab(FeedTab.home);
      final firstUpdate = controller.checkForUpdatesSilent();

      await controller.resetForServerChange();
      expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['fresh_v']);
      expect(controller.updateInfo?.latestVersionDisplay, '2.0.0');

      staleHome.complete(
        http.Response(
          jsonEncode({
            'videos': [_videoJson('stale_v')],
          }),
          200,
        ),
      );
      staleUpdate.complete(_updateInfo(hasUpdate: true, version: '0.9.0'));
      await Future.wait([firstLoad, firstUpdate]);

      expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['fresh_v']);
      expect(controller.updateInfo?.latestVersionDisplay, '2.0.0');
    });

    test('checkForUpdatesSilent clears existing updateInfo on transient error', () async {
      var fail = false;
      final updates = FakeAppUpdateService.noop(
        onCheckForUpdates: (_) async {
          if (fail) throw StateError('offline');
          return _updateInfo(hasUpdate: true, version: '1.2.0');
        },
      );
      final proxy = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      final controller = FeedController(proxyClient: proxy, updateService: updates);

      addTearDown(proxy.dispose);
      addTearDown(controller.dispose);

      await controller.checkForUpdatesSilent();
      expect(controller.updateInfo?.hasUpdate, isTrue);

      fail = true;
      await controller.checkForUpdatesSilent();
      expect(controller.updateInfo, isNull);
    });

    test('submitHomeVideoFeedback removes optimistically and rolls back on error', () async {
      final failCompleter = Completer<http.Response>();
      var failNext = false;
      final messages = <String>[];
      final errors = <String>[];

      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/recommendations') {
            return http.Response(
              jsonEncode({
                'videos': [
                  _videoJson('v1', channelId: 'UC1', channel: 'Chan 1'),
                  _videoJson('v2', channelId: 'UC2', channel: 'Chan 2'),
                ],
              }),
              200,
            );
          }
          if (request.url.path.endsWith('/feedback')) {
            if (failNext) return failCompleter.future;
            return http.Response('{}', 200);
          }
          return http.Response('{}', 200);
        }),
      );
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
        onShowMessage: messages.add,
        onActionError: (action, _) => errors.add(action),
      );

      addTearDown(proxy.dispose);
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.home);
      final v1 = controller.videosFor(FeedTab.home).first;
      expect(v1.canMarkNotInterested, isTrue);
      expect(v1.canDontRecommendChannel, isTrue);
      await controller.submitHomeVideoFeedback(v1, VideoFeedbackAction.notInterested);

      expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['v2']);
      expect(messages, ['Removed from Home feed']);

      failNext = true;
      final v2 = controller.videosFor(FeedTab.home).first;
      final pending = controller.submitHomeVideoFeedback(
        v2,
        VideoFeedbackAction.dontRecommendChannel,
      );
      expect(controller.videosFor(FeedTab.home), isEmpty);

      failCompleter.complete(http.Response(jsonEncode({'error': 'denied'}), 500));
      await pending;

      expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['v2']);
      expect(errors, ['hide channel recommendations']);
    });

    test(
      'overlapping reorderPhoneChannel calls serialize through queue and keep final order',
      () async {
        final firstOrderGate = Completer<http.Response>();
        final postedOrders = <List<String>>[];
        var serverChannels = <Map<String, dynamic>>[
          _channelJson('UC1', 'One', isPinned: true),
          _channelJson('UC2', 'Two'),
          _channelJson('UC3', 'Three'),
        ];
        final proxy = ProxyClient(
          maxRetries: 0,
          httpClient: MockClient((request) async {
            if (request.url.path == '/api/channels') {
              return http.Response(jsonEncode({'channels': serverChannels}), 200);
            }
            if (request.url.path == '/api/channels/order') {
              final body = jsonDecode(request.body) as Map<String, dynamic>;
              final pinned = List<String>.from(body['pinnedChannelIds'] as List<dynamic>);
              postedOrders.add(pinned);
              final byId = {for (final c in serverChannels) c['channelId'] as String: c};
              serverChannels = [
                for (final id in pinned)
                  if (byId.containsKey(id)) {...byId[id]!, 'isPinned': true},
                for (final c in serverChannels)
                  if (!pinned.contains(c['channelId'])) {...c, 'isPinned': false},
              ];
              if (postedOrders.length == 1) return firstOrderGate.future;
              return http.Response('{}', 200);
            }
            return http.Response('{}', 200);
          }),
        );
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );

        addTearDown(proxy.dispose);
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.channels);
        controller.reorderPhoneChannel(2, 0);
        controller.reorderPhoneChannel(2, 0);
        await pumpEventQueue();

        // Second POST must not start until first finishes.
        expect(postedOrders, hasLength(1));
        firstOrderGate.complete(http.Response('{}', 200));
        await pumpEventQueue();
        expect(postedOrders, [
          ['UC3', 'UC1'],
          ['UC2', 'UC3', 'UC1'],
        ]);
        expect(controller.channels.map((c) => c.channelId), ['UC2', 'UC3', 'UC1']);
      },
    );

    test('togglePinChannel and movePinnedChannel reorder pinned channels', () async {
      var serverChannels = <Map<String, dynamic>>[
        _channelJson('UC1', 'One', isPinned: true),
        _channelJson('UC2', 'Two'),
        _channelJson('UC3', 'Three'),
      ];
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/channels') {
            return http.Response(jsonEncode({'channels': serverChannels}), 200);
          }
          if (request.url.path == '/api/channels/order') {
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            final pinned = List<String>.from(body['pinnedChannelIds'] as List<dynamic>);
            final byId = {for (final c in serverChannels) c['channelId'] as String: c};
            serverChannels = [
              for (final id in pinned)
                if (byId.containsKey(id)) {...byId[id]!, 'isPinned': true},
              for (final c in serverChannels)
                if (!pinned.contains(c['channelId'])) {...c, 'isPinned': false},
            ];
            return http.Response('{}', 200);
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

      controller.togglePinChannel(controller.channels[1]);
      await pumpEventQueue();
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2', 'UC3']);
      expect(controller.channels[1].isPinned, isTrue);

      controller.movePinnedChannel(controller.channels[1], -1);
      await pumpEventQueue();
      expect(controller.channels.map((c) => c.channelId), ['UC2', 'UC1', 'UC3']);
    });

    test('swipe hide removes channel immediately and failed hide rolls back', () async {
      final errors = <String>[];
      var failHide = false;
      final hideGate = Completer<http.Response>();
      var serverChannels = <Map<String, dynamic>>[
        _channelJson('UC1', 'One', isPinned: true),
        _channelJson('UC2', 'Two'),
        _channelJson('UC3', 'Three'),
      ];
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/channels') {
            return http.Response(jsonEncode({'channels': serverChannels}), 200);
          }
          if (request.url.path == '/api/channels/hide') {
            if (failHide) return hideGate.future;
            final body = jsonDecode(request.body) as Map<String, dynamic>;
            serverChannels = serverChannels
                .where((c) => c['channelId'] != body['channelId'])
                .toList();
            return http.Response('{}', 200);
          }
          return http.Response('{}', 200);
        }),
      );
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
        onActionError: (action, _) => errors.add(action),
      );
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.channels);

      final swipeTarget = controller.channels.last;
      expect(await controller.confirmSwipeHideChannel(swipeTarget), isTrue);
      controller.completeSwipeHideChannel(swipeTarget);
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);

      failHide = true;
      final hideFuture = controller.hideChannel(controller.channels.first);
      expect(controller.channels.map((c) => c.channelId), ['UC2']);
      hideGate.complete(http.Response(jsonEncode({'error': 'fail'}), 500));
      await hideFuture;
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);
      expect(errors, contains('hide channel'));
    });

    test('dispose during pending tab load finishes cleanly without error', () async {
      final gate = Completer<http.Response>();
      final proxy = ProxyClient(maxRetries: 0, httpClient: MockClient((_) => gate.future));
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );

      var notificationsAfterDispose = 0;
      final pendingLoad = controller.loadTab(FeedTab.home);
      controller.addListener(() => notificationsAfterDispose++);
      controller.dispose();
      gate.complete(
        http.Response(
          jsonEncode({
            'videos': [_videoJson('v1')],
          }),
          200,
        ),
      );
      await pendingLoad;
      expect(notificationsAfterDispose, 0);
      expect(controller.videosFor(FeedTab.home), isEmpty);
    });

    test('hideChannel followed by failed pin/reorder does not resurrect hidden channel', () async {
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/channels') {
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
          }
          if (request.url.path == '/api/channels/hide') {
            return http.Response(jsonEncode({'status': 'ok'}), 200);
          }
          return http.Response(jsonEncode({'error': 'order failed'}), 500);
        }),
      );
      addTearDown(proxy.dispose);
      final controller = FeedController(
        proxyClient: proxy,
        updateService: FakeAppUpdateService.noop(),
      );
      addTearDown(controller.dispose);

      await controller.loadTab(FeedTab.channels);
      await controller.hideChannel(controller.channels.first);
      expect(controller.channels.map((c) => c.channelId), ['UC2']);

      controller.togglePinChannel(controller.channels.first);
      await pumpEventQueue();
      expect(controller.channels.map((c) => c.channelId), ['UC2']);
    });

    test(
      'concurrent reorder finishing after hideChannel does not resurrect hidden channel',
      () async {
        final orderGate = Completer<http.Response>();
        var orderCall = 0;
        final proxy = ProxyClient(
          maxRetries: 0,
          httpClient: MockClient((request) async {
            if (request.url.path == '/api/channels') {
              return http.Response(
                jsonEncode({
                  'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
                }),
                200,
              );
            }
            if (request.url.path == '/api/channels/hide') {
              return http.Response(jsonEncode({'status': 'ok'}), 200);
            }
            if (++orderCall == 1) return orderGate.future;
            return http.Response(jsonEncode({'error': 'order failed'}), 500);
          }),
        );
        addTearDown(proxy.dispose);
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.channels);
        // Start reorder while UC2 is still present, then hide UC2 before reorder finishes.
        controller.togglePinChannel(controller.channels.first);
        await controller.hideChannel(controller.channels[1]);
        orderGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
        await pumpEventQueue();

        // Failing the next pin must NOT resurrect UC2.
        controller.togglePinChannel(controller.channels.first);
        await pumpEventQueue();
        expect(controller.channels.map((c) => c.channelId), ['UC1']);
      },
    );

    test('completeSwipeHideChannel ignores stale server generation', () async {
      final proxy = ProxyClient(
        maxRetries: 0,
        httpClient: MockClient((request) async {
          if (request.url.path == '/api/channels') {
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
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
      final staleGen = controller.serverGeneration;
      final target = controller.channels.first;

      await controller.resetForServerChange();
      await controller.loadTab(FeedTab.channels);
      controller.completeSwipeHideChannel(target, generation: staleGen);
      expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);
    });

    test(
      'hideChannel clears isLoading(FeedTab.channels) when a Channels load is in flight',
      () async {
        final pendingChannels = Completer<http.Response>();
        addTearDown(() {
          if (!pendingChannels.isCompleted) {
            pendingChannels.complete(http.Response(jsonEncode({'channels': []}), 200));
          }
        });
        final proxy = ProxyClient(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((req) async {
            if (req.url.path == '/api/channels/hide') {
              return http.Response(jsonEncode({'ok': true}), 200);
            }
            if (req.url.path == '/api/channels') {
              return pendingChannels.future;
            }
            return http.Response(jsonEncode({'videos': []}), 200);
          }),
        );
        addTearDown(proxy.dispose);
        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        final loadFuture = controller.loadTab(FeedTab.channels, refresh: true);
        expect(controller.isLoading(FeedTab.channels), isTrue);
        await controller.hideChannel(
          const WatchedChannelSummary(channelId: 'UC1', name: 'Alpha', watchCount: 5),
        );
        expect(controller.isLoading(FeedTab.channels), isFalse);

        pendingChannels.complete(http.Response(jsonEncode({'channels': []}), 200));
        await loadFuture;
        expect(controller.isLoading(FeedTab.channels), isFalse);
      },
    );

    test(
      'failed hideChannel during succeeding reorder keeps channel in confirmedChannels',
      () async {
        final hideGate = Completer<http.Response>();
        final orderGate = Completer<http.Response>();
        final orderStarted = Completer<void>();
        addTearDown(() {
          if (!hideGate.isCompleted) hideGate.complete(http.Response('{}', 500));
          if (!orderGate.isCompleted) orderGate.complete(http.Response('{}', 500));
        });
        var orderCall = 0;
        final httpClient = MockClient((req) async {
          if (req.url.path == '/api/channels') {
            return http.Response(
              jsonEncode({
                'channels': [_channelJson('UC1', 'One'), _channelJson('UC2', 'Two')],
              }),
              200,
            );
          }
          if (req.url.path == '/api/channels/hide') return hideGate.future;
          orderCall++;
          if (orderCall == 1) {
            if (!orderStarted.isCompleted) orderStarted.complete();
            return orderGate.future;
          }
          return http.Response(jsonEncode({'error': 'fail'}), 500);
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
        final hideFut = controller.hideChannel(controller.channels[1]);
        controller.togglePinChannel(controller.channels.first);
        await orderStarted.future;
        orderGate.complete(http.Response(jsonEncode({'status': 'ok'}), 200));
        await pumpEventQueue();
        hideGate.complete(http.Response(jsonEncode({'error': 'hide fail'}), 500));
        await hideFut;
        await pumpEventQueue();

        controller.togglePinChannel(controller.channels.first);
        await pumpEventQueue();
        expect(orderCall, 2);
        expect(controller.channels.map((c) => c.channelId), ['UC1', 'UC2']);
      },
    );
  });
}
