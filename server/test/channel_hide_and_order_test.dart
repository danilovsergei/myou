import 'dart:convert';
import 'dart:io';

import 'package:myou_server/channel_feed_checker.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

RecommendedVideo _video(String id, String channel, String channelId) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      channelId: channelId,
      thumbnailUrl: '',
      durationSeconds: 120,
      durationText: '2:00',
    );

void main() {
  const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
  const chC = 'UCcccccccccccccccccccccc';
  const chD = 'UCdddddddddddddddddddddd';

  group('ChannelStatsStore.hideChannel & setPinnedChannels', () {
    test(
        'hides by channelId or name, persists, survives new watches, compacts pins, keeps in voice search',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('myou_hide_');
      addTearDown(() => tmpDir.delete(recursive: true));
      final path = '${tmpDir.path}/stats.json';
      final now = DateTime.utc(2026, 12, 22, 12);

      final store = ChannelStatsStore(storagePath: path, logger: (_) {});
      store.recordWatchHistory([
        _video('a1', 'Alpha', chA),
        _video('a2', 'Alpha', chA),
        _video('b1', 'Beta', chB),
        _video('c1', 'Gamma', ''),
      ], now: now);

      expect(store.setPinnedChannels([chA, chB, 'Gamma']), 3);
      expect(store.hideChannel(channelId: chB), isTrue);
      expect(store.hideChannel(name: 'gamma'), isTrue);
      expect(store.hideChannel(channelId: 'UCmissing000000000000000', name: 'Alpha'), isFalse);
      store.save();

      // Reload from disk and verify persistence + staying hidden after new watches & subscriptions.
      final reloaded = ChannelStatsStore(storagePath: path, logger: (_) {});
      reloaded.load();
      reloaded.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: chB, name: 'Beta', isSubscribed: true),
      ], now: now.add(const Duration(minutes: 1)));
      reloaded.recordWatchHistory([
        _video('b2', 'Beta', chB),
        _video('b3', 'Beta', chB),
      ], now: now.add(const Duration(minutes: 2)));

      expect(reloaded.visibleLength, 1);
      final visible = reloaded.orderedChannels(prioritizeNew: true, excludeHidden: true, now: now);
      expect(visible.map((c) => c.channelId).toList(), [chA]);
      expect(visible.single.isPinned, isTrue);

      // Voice search (excludeHidden: false) still includes hidden channels.
      final all = reloaded.orderedChannels(excludeHidden: false, now: now);
      expect(all.map((c) => c.name).toSet(), {'Alpha', 'Beta', 'Gamma'});
    });

    test('hidden or pinned passive channels are never evicted by passive overflow', () {
      final store = ChannelStatsStore(logger: (_) {});
      const hiddenPassive = 'UChiddenpassive000000000';
      const pinnedPassive = 'UCpinnedpassive000000000';

      store.recordPassiveChannels([
        (channelId: hiddenPassive, name: 'Hidden Passive', avatarUrl: ''),
        (channelId: pinnedPassive, name: 'Pinned Passive', avatarUrl: ''),
      ]);
      expect(store.hideChannel(channelId: hiddenPassive), isTrue);
      expect(store.setPinnedChannels([pinnedPassive]), 1);

      store.recordPassiveChannels([
        for (var i = 0; i < ChannelStatsStore.maxPassiveChannels + 20; i++)
          (channelId: 'UC${i.toString().padLeft(22, 'x')}', name: 'Passive $i', avatarUrl: ''),
      ]);

      final all = store.orderedChannels(excludeHidden: false);
      expect(all.any((c) => c.channelId == hiddenPassive), isTrue);
      expect(all.any((c) => c.channelId == pinnedPassive), isTrue);
    });

    test(
        'pinned channels stay at Tier 0 in exact manual order even over higher watchCount with NEW videos',
        () async {
      final tmpDir = await Directory.systemTemp.createTemp('myou_pin_');
      addTearDown(() => tmpDir.delete(recursive: true));
      final path = '${tmpDir.path}/stats.json';
      final now = DateTime.utc(2026, 12, 22, 12);

      final store = ChannelStatsStore(storagePath: path, logger: (_) {});
      store.recordWatchHistory([
        for (var i = 0; i < 10; i++) _video('top_$i', 'Top Unpinned', chA),
        for (var i = 0; i < 2; i++) _video('mid_$i', 'Mid Pinned', chB),
        _video('low_0', 'Low Pinned', chC),
      ], now: now);
      store.recordPassiveChannels([
        (channelId: chD, name: 'Hidden Candidate', avatarUrl: ''),
      ]);
      store.hideChannel(channelId: chD);

      expect(store.setPinnedChannels([chC, chB, chD, chC]), 2); // ignores hidden & deduplicates
      store.recordRecentUploads(chA, [
        ChannelFeedVideo(videoId: 'a_new', publishedAt: now.subtract(const Duration(hours: 1))),
      ]);
      store.recordRecentUploads(chC, [
        ChannelFeedVideo(videoId: 'c_new', publishedAt: now.subtract(const Duration(hours: 2))),
      ]);
      store.save();

      final reloaded = ChannelStatsStore(storagePath: path, logger: (_) {});
      reloaded.load();
      // recentUploads is intentionally ephemeral/unserialized, so re-record after reload.
      reloaded.recordRecentUploads(chA, [
        ChannelFeedVideo(videoId: 'a_new', publishedAt: now.subtract(const Duration(hours: 1))),
      ]);
      reloaded.recordRecentUploads(chC, [
        ChannelFeedVideo(videoId: 'c_new', publishedAt: now.subtract(const Duration(hours: 2))),
      ]);

      final ranked = reloaded.orderedChannels(prioritizeNew: true, excludeHidden: true, now: now);
      expect(ranked.map((c) => c.channelId).toList(), [chC, chB, chA]);
      expect(ranked[0].isPinned, isTrue);
      expect(ranked[0].hasNewVideos, isTrue);
      expect(ranked[0].newVideoCount, 1);
      expect(ranked[1].isPinned, isTrue);
      expect(ranked[1].hasNewVideos, isFalse);
      expect(ranked[2].isPinned, isFalse);
      expect(ranked[2].hasNewVideos, isTrue);

      // Clearing pins restores normal two-tier order (chA is Tier 1 with NEW; chB watchCount=2 > chC watchCount=1 in Tier 2).
      expect(reloaded.setPinnedChannels(const []), 0);
      final cleared = reloaded.orderedChannels(prioritizeNew: true, excludeHidden: true, now: now);
      expect(cleared.map((c) => c.channelId).toList(), [chA, chB, chC]);
      expect(cleared.every((c) => !c.isPinned), isTrue);
    });
  });

  group('MyouProxyServer /api/channels/hide and /api/channels/order', () {
    Future<
        ({
          int port,
          String base,
          HttpClient client,
          List<String> fetchedFeedIds,
        })> startHideOrderServer() async {
      final now = DateTime.now().toUtc();
      final recentIso = now.subtract(const Duration(hours: 2)).toIso8601String();
      final tmpDir = await Directory.systemTemp.createTemp('myou_srv_ho_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final fetchedFeedIds = <String>[];
      final checker = ChannelFeedChecker(
        clock: () => now,
        ttl: Duration.zero,
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id'] ?? '';
          fetchedFeedIds.add(id);
          return (
            statusCode: 200,
            body: atomFeedXml([(id: 'vid_$id', published: recentIso, href: null, title: null)]),
          );
        },
      );

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          channelStatsPath: '${tmpDir.path}/channel_stats.json',
          voiceContextRefreshInterval: Duration.zero,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          channelFeedChecker: checker,
          browse: MyouBrowseFetchers(
              history: ({required int limit}) async => [
                    _video('a1', 'Alpha', chA),
                    _video('a2', 'Alpha', chA),
                    _video('b1', 'Beta', chB),
                    _video('c1', 'Gamma', chC),
                  ]),
        ),
      );
      await server.start();
      addTearDown(() async {
        await server.stop();
        checker.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      return (
        port: server.boundHttpPort,
        base: base,
        client: client,
        fetchedFeedIds: fetchedFeedIds
      );
    }

    test('returns 405 on GET for hide and order endpoints', () async {
      final ctx = await startHideOrderServer();
      for (final path in ['/api/channels/hide', '/api/channels/order']) {
        final getReq = await ctx.client.getUrl(Uri.parse('${ctx.base}$path'));
        final getResp = await getReq.close();
        expect(getResp.statusCode, HttpStatus.methodNotAllowed);
        await getResp.drain<void>();
      }
    });

    test('validates hide and order payloads with 400, 404, and 413', () async {
      final ctx = await startHideOrderServer();
      await getJson(ctx.port, '/api/channels', client: ctx.client);

      Future<int> postStatus(String path, Object? body, {String? contentType}) async =>
          (await requestJson(
            'POST',
            Uri.parse('${ctx.base}$path'),
            body: body,
            contentType: contentType,
            client: ctx.client,
          ))
              .statusCode;

      expect(await postStatus('/api/channels/hide', 'not-json', contentType: 'application/json'),
          HttpStatus.badRequest);
      expect(await postStatus('/api/channels/hide', '[]', contentType: 'application/json'),
          HttpStatus.badRequest);
      expect(await postStatus('/api/channels/hide', {'channelId': 123}), HttpStatus.badRequest);
      expect(await postStatus('/api/channels/hide', {'channelId': '', 'name': ''}),
          HttpStatus.badRequest);
      expect(await postStatus('/api/channels/hide', {'channelId': chD}), HttpStatus.notFound);
      expect(await postStatus('/api/channels/hide', {'channelId': chD, 'name': 'Alpha'}),
          HttpStatus.notFound);
      expect(await postStatus('/api/channels/order', {'pinnedChannelIds': 'bad'}),
          HttpStatus.badRequest);
      expect(
        await postStatus('/api/channels/order', {
          'pinnedChannelIds': [123],
        }),
        HttpStatus.badRequest,
      );
      expect(
        await postStatus('/api/channels/order', {
          'pinnedChannelIds': List.generate(101, (i) => 'UC$i'),
        }),
        HttpStatus.badRequest,
      );
      expect(
        await postStatus('/api/channels/hide', {'name': 'x' * 5000}),
        HttpStatus.requestEntityTooLarge,
      );
    });

    test('pins, hides, and checks RSS eligibility for pinned vs hidden channels', () async {
      final ctx = await startHideOrderServer();
      await getJson(ctx.port, '/api/channels', client: ctx.client);

      final orderRes = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/channels/order'),
        body: {
          'pinnedChannelIds': [chC],
        },
        client: ctx.client,
      );
      expect(orderRes.statusCode, HttpStatus.ok);
      expect(orderRes.json['pinnedCount'], 1);

      final hideRes = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/channels/hide'),
        body: {'channelId': chA, 'name': 'Alpha'},
        client: ctx.client,
      );
      expect(hideRes.statusCode, HttpStatus.ok);

      ctx.fetchedFeedIds.clear();
      final getRes = await getJson(ctx.port, '/api/channels?refresh=1', client: ctx.client);
      expect(getRes.statusCode, HttpStatus.ok);
      final channels = (getRes.json['channels'] as List).cast<Map<String, dynamic>>();

      expect(getRes.json['total'], 2);
      expect(channels.map((c) => c['channelId']).toList(), [chC, chB]);
      expect(channels[0]['isPinned'], isTrue);
      expect(channels[0]['hasNewVideos'], isTrue);
      expect(channels[1]['isPinned'], isFalse);

      expect(ctx.fetchedFeedIds, contains(chC));
      expect(ctx.fetchedFeedIds, isNot(contains(chA)));
    });

    test('rejects cross-origin POST requests on hide and order routes', () async {
      final ctx = await startHideOrderServer();
      for (final entry in {
        '/api/channels/hide': {'channelId': chA},
        '/api/channels/order': {
          'pinnedChannelIds': [chC],
        },
      }.entries) {
        for (final origin in const ['https://evil.example', '']) {
          final req = await ctx.client.postUrl(Uri.parse('${ctx.base}${entry.key}'));
          req.headers.set('origin', origin);
          req.headers.contentType = ContentType.json;
          req.write(jsonEncode(entry.value));
          final resp = await req.close();
          await resp.drain<void>();
          expect(resp.statusCode, HttpStatus.forbidden, reason: '${entry.key} origin="$origin"');
        }
      }
    });
  });
}
