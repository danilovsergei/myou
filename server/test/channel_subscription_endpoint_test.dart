import 'dart:async';
import 'dart:io';

import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

class _FakeChannelSubscriptionRunner implements ChannelSubscriptionRunner {
  ChannelSubscriptionInfo nextInfo;
  Object? fetchError;
  Object? setError;
  final List<({String channelId, bool forceRefresh})> fetchCalls = [];
  final List<({String channelId, bool subscribed})> setCalls = [];

  _FakeChannelSubscriptionRunner({required this.nextInfo});

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  }) async {
    fetchCalls.add((channelId: channelId, forceRefresh: forceRefresh));
    final err = fetchError;
    if (err != null) throwTestError(err);
    return nextInfo;
  }

  @override
  Future<void> setChannelSubscription(String channelId, {required bool subscribed}) async {
    setCalls.add((channelId: channelId, subscribed: subscribed));
    final err = setError;
    if (err != null) throwTestError(err);
    nextInfo = nextInfo.copyWith(subscribed: subscribed, authenticated: true);
  }
}

void main() {
  const channelId = 'UCuAXFkgsw1L7xaCfnd5JJOw';

  group('ChannelStatsStore.setChannelSubscribed', () {
    test('updates existing record, upserts new channel, and persists across reload', () {
      final dir = Directory.systemTemp.createTempSync('myou_sub_store_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/channel_stats.json';

      final store = ChannelStatsStore(storagePath: path);
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: channelId, name: 'Rick Astley', isSubscribed: true),
      ]);
      expect(store.orderedChannels(limit: 10).single.isSubscribed, isTrue);

      store.setChannelSubscribed(channelId: channelId, subscribed: false);
      expect(store.orderedChannels(limit: 10).single.isSubscribed, isFalse);

      store.setChannelSubscribed(
        channelId: 'UCnewchan000000000000001',
        name: 'New Chan',
        avatarUrl: 'https://example.com/a.jpg',
        subscribed: true,
      );
      store.save();

      final reloaded = ChannelStatsStore(storagePath: path)..load();
      final byId = {for (final c in reloaded.orderedChannels(limit: 10)) c.channelId: c};
      expect(byId[channelId]?.isSubscribed, isFalse);
      expect(byId['UCnewchan000000000000001']?.isSubscribed, isTrue);
      expect(byId['UCnewchan000000000000001']?.name, 'New Chan');
    });
  });

  group('GET/POST /api/channel/<id>/subscription', () {
    test('validates channelId, method, and missing runner', () async {
      final bareServer = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await bareServer.start();
      addTearDown(bareServer.stop);
      final bareBase = 'http://127.0.0.1:${bareServer.boundHttpPort}';

      final handleResp =
          await requestJson('GET', Uri.parse('$bareBase/api/channel/@rickastley/subscription'));
      expect(handleResp.statusCode, HttpStatus.badRequest);

      final badMethod =
          await requestJson('DELETE', Uri.parse('$bareBase/api/channel/$channelId/subscription'));
      expect(badMethod.statusCode, HttpStatus.methodNotAllowed);

      final noRunner =
          await requestJson('GET', Uri.parse('$bareBase/api/channel/$channelId/subscription'));
      expect(noRunner.statusCode, HttpStatus.serviceUnavailable);
    });

    test('validates subscribed bool and maps runner errors to 503/502', () async {
      final runner = _FakeChannelSubscriptionRunner(
        nextInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner(), channelSubscription: runner),
      );
      await server.start();
      addTearDown(server.stop);
      final url =
          Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/channel/$channelId/subscription');

      expect(
        (await requestJson('POST', url, body: {'subscribed': 'yes'})).statusCode,
        HttpStatus.badRequest,
      );
      for (final (err, expected) in [
        (StateError('not logged in'), HttpStatus.serviceUnavailable),
        (const HttpException('upstream 500'), HttpStatus.badGateway),
        (const FormatException('bad json'), HttpStatus.badGateway),
        (TimeoutException('timeout'), HttpStatus.badGateway),
      ]) {
        runner.setError = err;
        expect(
          (await requestJson('POST', url, body: {'subscribed': true})).statusCode,
          expected,
        );
      }
    });

    test('syncs ChannelStatsStore and invalidates /api/subscriptions cache on mutation', () async {
      var subsFetches = 0;
      final subRunner = _FakeChannelSubscriptionRunner(
        nextInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          channelSubscription: subRunner,
          browse: MyouBrowseFetchers(subscriptions: ({required int limit}) async {
            subsFetches++;
            return const [
              RecommendedVideo(
                id: 'subvid1',
                title: 'Sub Video',
                channel: 'Rick Astley',
                channelId: channelId,
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ];
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // GET forwards refresh=1.
      final statusResp = await requestJson(
          'GET', Uri.parse('$base/api/channel/$channelId/subscription?refresh=1'));
      expect(statusResp.statusCode, HttpStatus.ok);
      expect(statusResp.json, {
        'channelId': channelId,
        'subscribed': false,
        'authenticated': true,
      });
      expect(subRunner.fetchCalls.single.forceRefresh, isTrue);

      // Warm /api/subscriptions cache.
      await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      expect(subsFetches, 1);

      // Subscribe updates /api/channels and invalidates /api/subscriptions cache.
      final subResp = await requestJson(
        'POST',
        Uri.parse('$base/api/channel/$channelId/subscription'),
        body: {'subscribed': true, 'channelName': 'Rick Astley'},
      );
      expect(subResp.statusCode, HttpStatus.ok);
      expect(subResp.json, {
        'channelId': channelId,
        'subscribed': true,
        'authenticated': true,
      });

      final chans = await requestJson('GET', Uri.parse('$base/api/channels'));
      final rick = (chans.json['channels'] as List).firstWhere((c) => c['channelId'] == channelId);
      expect(rick['isSubscribed'], isTrue);

      final subsAfter = await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      expect(subsAfter.json['cached'], isFalse);
      expect(subsFetches, 2);
    });

    test(
        'stale in-flight /api/subscriptions fetch does not overwrite cache after subscription POST',
        () async {
      final subsStarted = Completer<void>();
      final completer = Completer<List<RecommendedVideo>>();
      addTearDown(() {
        if (!completer.isCompleted) completer.complete(const []);
      });
      var calls = 0;
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          channelSubscription: _FakeChannelSubscriptionRunner(
            nextInfo: const ChannelSubscriptionInfo(
              channelId: channelId,
              subscribed: false,
              authenticated: true,
            ),
          ),
          browse: MyouBrowseFetchers(subscriptions: ({required int limit}) {
            calls++;
            if (calls == 1) {
              if (!subsStarted.isCompleted) subsStarted.complete();
              return completer.future;
            }
            return Future.value(const [
              RecommendedVideo(
                id: 'fresh_sub_vid',
                title: 'Fresh Sub',
                channel: 'Rick Astley',
                channelId: channelId,
                thumbnailUrl: '',
                durationSeconds: 30,
                durationText: '0:30',
              ),
            ]);
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final subsFuture = requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      await subsStarted.future;

      final postResp = await requestJson(
        'POST',
        Uri.parse('$base/api/channel/$channelId/subscription'),
        body: {'subscribed': true, 'channelName': 'Rick Astley'},
      );
      expect(postResp.statusCode, HttpStatus.ok);

      completer.complete(const [
        RecommendedVideo(
          id: 'stale_sub_vid',
          title: 'Stale Sub',
          channel: 'Rick Astley',
          channelId: channelId,
          thumbnailUrl: '',
          durationSeconds: 30,
          durationText: '0:30',
        ),
      ]);
      await subsFuture;

      final after = await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      expect((after.json['videos'] as List).map((v) => v['id']), ['fresh_sub_vid']);
    });
  });
}
