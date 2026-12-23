import 'dart:convert';
import 'dart:io';

import 'package:myou_server/channel_feed_checker.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _NoopYtDlpRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};
}

RecommendedVideo _video(String id, String channel, String channelId) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      channelId: channelId,
      thumbnailUrl: '',
      durationSeconds: 120,
      durationText: '2:00',
    );

String _atomFeed(List<({String id, String published})> entries) {
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">');
  for (final e in entries) {
    buffer
      ..writeln('  <entry>')
      ..writeln('    <yt:videoId>${e.id}</yt:videoId>')
      ..writeln('    <title>${e.id}</title>')
      ..writeln('    <link rel="alternate" href="https://www.youtube.com/watch?v=${e.id}"/>')
      ..writeln('    <published>${e.published}</published>')
      ..writeln('  </entry>');
  }
  buffer.writeln('</feed>');
  return buffer.toString();
}

void main() {
  const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
  const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
  const chC = 'UCcccccccccccccccccccccc';
  const chD = 'UCdddddddddddddddddddddd';

  group('ChannelStatsStore.hideChannel & setPinnedChannels', () {
    test('hides by channelId or name, persists, survives new watches, compacts pins, keeps in voice search', () async {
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
        const ChannelSummary(channelId: chB, name: 'Beta', isSubscribed: true),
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

    test('pinned channels stay at Tier 0 in exact manual order even over higher watchCount with NEW videos', () async {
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
    test('handles hide, order, RSS eligibility for pinned/hidden, and error status codes', () async {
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
            body: _atomFeed([(id: 'vid_$id', published: recentIso)]),
          );
        },
      );

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
        channelStatsPath: '${tmpDir.path}/channel_stats.json',
        voiceContextRefreshInterval: Duration.zero,
        channelFeedChecker: checker,
        historyFetcher: ({required int limit}) async => [
          _video('a1', 'Alpha', chA),
          _video('a2', 'Alpha', chA),
          _video('b1', 'Beta', chB),
          _video('c1', 'Gamma', chC),
        ],
      );
      await server.start();
      addTearDown(() async {
        await server.stop();
        checker.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      Future<({int status, Map<String, dynamic> body})> postJson(String path, Object? payload) async {
        final req = await client.postUrl(Uri.parse('$base$path'));
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(payload is String ? payload : jsonEncode(payload)));
        final resp = await req.close();
        final text = await utf8.decodeStream(resp);
        return (status: resp.statusCode, body: jsonDecode(text) as Map<String, dynamic>);
      }

      // 405 on GET for both endpoints.
      for (final path in ['/api/channels/hide', '/api/channels/order']) {
        final getReq = await client.getUrl(Uri.parse('$base$path'));
        final getResp = await getReq.close();
        expect(getResp.statusCode, HttpStatus.methodNotAllowed);
        await getResp.drain<void>();
      }

      // Wait for initial voice context refresh to populate history.
      final seedReq = await client.getUrl(Uri.parse('$base/api/channels'));
      final seedResp = await seedReq.close();
      expect(seedResp.statusCode, HttpStatus.ok);
      await seedResp.drain<void>();

      // Validation errors.
      expect((await postJson('/api/channels/hide', 'not-json')).status, HttpStatus.badRequest);
      expect((await postJson('/api/channels/hide', '[]')).status, HttpStatus.badRequest);
      expect((await postJson('/api/channels/hide', {'channelId': 123})).status, HttpStatus.badRequest);
      expect((await postJson('/api/channels/hide', {'channelId': '', 'name': ''})).status, HttpStatus.badRequest);
      expect((await postJson('/api/channels/hide', {'channelId': chD})).status, HttpStatus.notFound);
      expect((await postJson('/api/channels/hide', {'channelId': chD, 'name': 'Alpha'})).status, HttpStatus.notFound);
      expect((await postJson('/api/channels/order', {'pinnedChannelIds': 'bad'})).status, HttpStatus.badRequest);
      expect((await postJson('/api/channels/order', {'pinnedChannelIds': [123]})).status, HttpStatus.badRequest);
      expect(
        (await postJson('/api/channels/order', {
          'pinnedChannelIds': List.generate(101, (i) => 'UC$i'),
        })).status,
        HttpStatus.badRequest,
      );
      expect(
        (await postJson('/api/channels/hide', {'name': 'x' * 5000})).status,
        HttpStatus.requestEntityTooLarge,
      );

      // Pin chC (watchCount == 1, unsubscribed) and hide chA (watchCount == 2).
      final orderRes = await postJson('/api/channels/order', {
        'pinnedChannelIds': [chC],
      });
      expect(orderRes.status, HttpStatus.ok);
      expect(orderRes.body['pinnedCount'], 1);

      final hideRes = await postJson('/api/channels/hide', {'channelId': chA, 'name': 'Alpha'});
      expect(hideRes.status, HttpStatus.ok);

      fetchedFeedIds.clear();
      final getReq = await client.getUrl(Uri.parse('$base/api/channels?refresh=1'));
      final getResp = await getReq.close();
      expect(getResp.statusCode, HttpStatus.ok);
      final data = jsonDecode(await utf8.decodeStream(getResp)) as Map<String, dynamic>;
      final channels = (data['channels'] as List).cast<Map<String, dynamic>>();

      expect(data['total'], 2);
      expect(channels.map((c) => c['channelId']).toList(), [chC, chB]);
      expect(channels[0]['isPinned'], isTrue);
      expect(channels[0]['hasNewVideos'], isTrue);
      expect(channels[1]['isPinned'], isFalse);

      // RSS checked pinned chC even with watchCount == 1 and skipped hidden chA.
      expect(fetchedFeedIds, contains(chC));
      expect(fetchedFeedIds, isNot(contains(chA)));
    });
  });
}
