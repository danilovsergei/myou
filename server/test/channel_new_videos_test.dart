import 'dart:async';
import 'dart:io';

import 'package:myou_server/channel_feed_checker.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('ChannelFeedChecker.parseAtomFeed', () {
    test('parses normal videos, skips /shorts/, and ignores malformed entries', () {
      final xml = '''
<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">
  <entry>
    <yt:videoId>vidNormal1</yt:videoId>
    <title>Match Highlights</title>
    <link rel="alternate" href="https://www.youtube.com/watch?v=vidNormal1"/>
    <published>2026-12-20T12:00:00+00:00</published>
  </entry>
  <entry>
    <yt:videoId>vidShort1</yt:videoId>
    <title>Quick Trick</title>
    <link rel="alternate" href="https://www.youtube.com/shorts/vidShort1"/>
    <published>2026-12-21T12:00:00+00:00</published>
  </entry>
  <entry>
    <yt:videoId>vidNormal2</yt:videoId>
    <title>Tutorial</title>
    <link href='https://www.youtube.com/watch?v=vidNormal2' rel='alternate'/>
    <published>2026-12-19T08:30:00Z</published>
  </entry>
  <entry>
    <title>Missing videoId</title>
    <link rel="alternate" href="https://www.youtube.com/watch?v=missing"/>
    <published>2026-12-21T12:00:00+00:00</published>
  </entry>
  <entry>
    <yt:videoId>vidBadDate</yt:videoId>
    <link rel="alternate" href="https://www.youtube.com/watch?v=vidBadDate"/>
    <published>not-a-date</published>
  </entry>
  <entry>
    <yt:videoId>vidMissingDate</yt:videoId>
    <link rel="alternate" href="https://www.youtube.com/watch?v=vidMissingDate"/>
  </entry>
</feed>
''';

      final parsed = ChannelFeedChecker.parseAtomFeed(xml);
      expect(parsed.map((v) => v.videoId).toList(), ['vidNormal1', 'vidNormal2']);
      expect(parsed[0].publishedAt, DateTime.utc(2026, 12, 20, 12));
      expect(parsed[1].publishedAt, DateTime.utc(2026, 12, 19, 8, 30));
    });
  });

  group('ChannelFeedChecker.fetchLatestUploads', () {
    const chA = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const chB = 'UCbbbbbbbbbbbbbbbbbbbbbb';
    const chC = 'UCcccccccccccccccccccccc';

    test('caches results for TTL, bypasses on forceRefresh, isolates errors, skips non-UC IDs',
        () async {
      var now = DateTime.utc(2026, 12, 22, 12);
      final calls = <String>[];
      var chAFail = false;

      final checker = ChannelFeedChecker(
        clock: () => now,
        ttl: const Duration(minutes: 15),
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id'] ?? '';
          calls.add(id);
          if (id == chA && chAFail) {
            throw HttpException('500 error');
          }
          if (id == chB) {
            return (statusCode: 500, body: 'boom');
          }
          return (
            statusCode: 200,
            body: atomFeedXml([
              (
                id: 'vid_$id',
                published: '2026-12-22T10:00:00Z',
                href: 'https://www.youtube.com/watch?v=vid_$id',
                title: 'Upload',
              ),
            ]),
          );
        },
      );
      addTearDown(checker.close);

      final first = await checker.fetchLatestUploads([chA, chB, '@handle', '', chA]);
      expect(calls, containsAll([chA, chB]));
      expect(calls.length, 2); // deduplicated and skipped @handle & empty
      expect(first.containsKey(chA), isTrue);
      expect(first[chA]!.single.videoId, 'vid_$chA');
      expect(first.containsKey(chB), isFalse); // error isolated

      // Within TTL: returns cached chA without new fetch; failed chB not cached as success.
      calls.clear();
      final second = await checker.fetchLatestUploads([chA]);
      expect(calls, isEmpty);
      expect(second[chA]!.single.videoId, 'vid_$chA');

      // Force refresh bypasses TTL and fetches again.
      calls.clear();
      await checker.fetchLatestUploads([chA, chC], forceRefresh: true);
      expect(calls.toSet(), {chA, chC});

      // Advance past TTL: refetches chA; error on chA still isolates chC.
      calls.clear();
      chAFail = true;
      now = now.add(const Duration(minutes: 16));
      final fourth = await checker.fetchLatestUploads([chA, chC]);
      expect(calls.toSet(), {chA, chC});
      expect(fourth.containsKey(chA), isFalse);
      expect(fourth[chC]!.single.videoId, 'vid_$chC');
    });

    test('non-Atom 200 response does not overwrite cached feed', () async {
      var now = DateTime.utc(2026, 12, 22, 12);
      final nonAtomChecker = ChannelFeedChecker(
        clock: () => now,
        ttl: const Duration(minutes: 15),
        logger: (_) {},
        getTransport: (uri) async {
          if (now.isAfter(DateTime.utc(2026, 12, 22, 12, 10))) {
            return (statusCode: 200, body: '<html>Consent page</html>');
          }
          return (
            statusCode: 200,
            body: atomFeedXml([
              (
                id: 'good_vid',
                published: '2026-12-22T10:00:00Z',
                href: 'https://www.youtube.com/watch?v=good_vid',
                title: 'Good',
              ),
            ]),
          );
        },
      );
      addTearDown(nonAtomChecker.close);
      final seeded = await nonAtomChecker.fetchLatestUploads([chC]);
      expect(seeded[chC]!.single.videoId, 'good_vid');
      now = DateTime.utc(2026, 12, 22, 12, 20);
      final afterHtml = await nonAtomChecker.fetchLatestUploads([chC]);
      expect(afterHtml.containsKey(chC), isFalse);
    });

    test('bounds concurrency to configured limit and isolates timeouts', () async {
      final ids = [
        for (var i = 0; i < 8; i++) 'UC${i.toString().padLeft(22, 'a')}',
      ];
      var inFlight = 0;
      var maxInFlight = 0;
      final fiveConcurrent = Completer<void>();
      addTearDown(() {
        if (!fiveConcurrent.isCompleted) fiveConcurrent.complete();
      });
      final slowRequestRelease = Completer<void>();
      addTearDown(() {
        if (!slowRequestRelease.isCompleted) slowRequestRelease.complete();
      });
      final checker = ChannelFeedChecker(
        concurrency: 5,
        requestTimeout: const Duration(milliseconds: 50),
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id'] ?? '';
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          if (inFlight == 5 && !fiveConcurrent.isCompleted) {
            fiveConcurrent.complete();
          }
          try {
            if (id == ids[0]) {
              await slowRequestRelease.future;
            } else {
              await fiveConcurrent.future;
            }
            return (statusCode: 200, body: atomFeedXml(const []));
          } finally {
            inFlight--;
          }
        },
      );
      addTearDown(checker.close);

      final result = await checker.fetchLatestUploads(ids);
      expect(maxInFlight, 5);
      expect(result.containsKey(ids[0]), isFalse); // timed out
      expect(result.length, 7);
    });

    test('bounds RSS cache to maxCacheEntries', () async {
      final calls = <String>[];
      final checker = ChannelFeedChecker(
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id']!;
          calls.add(id);
          return (statusCode: 200, body: atomFeedXml(const []));
        },
      );
      addTearDown(checker.close);

      final ids = [
        for (var i = 0; i < ChannelFeedChecker.maxCacheEntries + 3; i++)
          'UC${i.toString().padLeft(22, '0')}',
      ];
      await checker.fetchLatestUploads(ids);
      calls.clear();

      await checker.fetchLatestUploads([ids.last]);
      expect(calls, isEmpty);

      await checker.fetchLatestUploads([ids.first]);
      expect(calls, [ids.first]);
    });

    test('stale fetch completing after forceRefresh does not overwrite newer cache entry',
        () async {
      final firstGate = Completer<({int statusCode, String body})>();
      final firstStarted = Completer<void>();
      addTearDown(() {
        if (!firstGate.isCompleted) firstGate.complete((statusCode: 500, body: ''));
      });
      var call = 0;
      const ch = 'UCdddddddddddddddddddddd';
      final checker = ChannelFeedChecker(
        logger: (_) {},
        getTransport: (uri) async {
          call++;
          if (call == 1) {
            if (!firstStarted.isCompleted) firstStarted.complete();
            return firstGate.future;
          }
          return (
            statusCode: 200,
            body: atomFeedXml([
              (
                id: 'fresh_vid',
                published: '2026-12-22T12:00:00Z',
                href: 'https://www.youtube.com/watch?v=fresh_vid',
                title: 'Fresh',
              ),
            ]),
          );
        },
      );
      addTearDown(checker.close);

      final staleFetch = checker.fetchLatestUploads([ch]);
      await firstStarted.future;
      await checker.fetchLatestUploads([ch], forceRefresh: true);
      firstGate.complete((
        statusCode: 200,
        body: atomFeedXml([
          (
            id: 'stale_vid',
            published: '2026-12-22T10:00:00Z',
            href: 'https://www.youtube.com/watch?v=stale_vid',
            title: 'Stale',
          ),
        ]),
      ));
      await staleFetch;

      final cached = await checker.fetchLatestUploads([ch]);
      expect(cached[ch]!.single.videoId, 'fresh_vid');
    });

    test('applies failure cooldown, bypasses on forceRefresh, and retries after expiry', () async {
      var now = DateTime.utc(2026, 12, 22, 12);
      var calls = 0;
      var shouldFail = true;
      const ch = 'UCffffffffffffffffffffff';
      final checker = ChannelFeedChecker(
        clock: () => now,
        failureCooldown: const Duration(minutes: 5),
        logger: (_) {},
        getTransport: (uri) async {
          calls++;
          if (shouldFail) {
            return (statusCode: 503, body: 'unavailable');
          }
          return (
            statusCode: 200,
            body: atomFeedXml([
              (
                id: 'recovered_vid',
                published: '2026-12-22T12:00:00Z',
                href: 'https://www.youtube.com/watch?v=recovered_vid',
                title: 'Recovered',
              ),
            ]),
          );
        },
      );
      addTearDown(checker.close);

      expect(await checker.fetchLatestUploads([ch]), isEmpty);
      expect(calls, 1);

      // Within cooldown: skipped without hitting upstream.
      expect(await checker.fetchLatestUploads([ch]), isEmpty);
      expect(calls, 1);

      // forceRefresh bypasses cooldown immediately.
      shouldFail = false;
      final forced = await checker.fetchLatestUploads([ch], forceRefresh: true);
      expect(calls, 2);
      expect(forced[ch]!.single.videoId, 'recovered_vid');

      // Re-fail then advance past cooldown window -> retried automatically.
      shouldFail = true;
      now = now.add(const Duration(minutes: 16));
      expect(await checker.fetchLatestUploads([ch]), isEmpty);
      expect(calls, 3);
      shouldFail = false;
      now = now.add(const Duration(minutes: 6));
      final afterExpiry = await checker.fetchLatestUploads([ch]);
      expect(calls, 4);
      expect(afterExpiry[ch]!.single.videoId, 'recovered_vid');
    });

    test('concurrent non-forced fetchLatestUploads calls coalesce and return results to both',
        () async {
      final gate = Completer<({int statusCode, String body})>();
      final firstStarted = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete((statusCode: 500, body: ''));
      });
      var calls = 0;
      const ch = 'UCeeeeeeeeeeeeeeeeeeeeee';
      final checker = ChannelFeedChecker(
        logger: (_) {},
        getTransport: (uri) async {
          calls++;
          if (!firstStarted.isCompleted) firstStarted.complete();
          return gate.future;
        },
      );
      addTearDown(checker.close);

      final f1 = checker.fetchLatestUploads([ch]);
      await firstStarted.future;
      final f2 = checker.fetchLatestUploads([ch]);
      gate.complete((
        statusCode: 200,
        body: atomFeedXml([
          (
            id: 'coalesced_vid',
            published: '2026-12-22T12:00:00Z',
            href: 'https://www.youtube.com/watch?v=coalesced_vid',
            title: 'Coalesced',
          ),
        ]),
      ));
      final results = await Future.wait([f1, f2]);
      expect(calls, 1);
      expect(results[0][ch]!.single.videoId, 'coalesced_vid');
      expect(results[1][ch]!.single.videoId, 'coalesced_vid');
    });
  });

  group('ChannelStatsStore new-videos tracking and two-tier ordering', () {
    const chTop = 'UC1111111111111111111111';
    const chMid = 'UC2222222222222222222222';
    const chSub = 'UC3333333333333333333333';
    const chOnce = 'UC4444444444444444444444';

    RecommendedVideo vid(String id, String channel, String channelId) => RecommendedVideo(
          id: id,
          title: id,
          channel: channel,
          channelId: channelId,
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        );

    test('applies 7-day window and orders two-tier only when prioritizeNew=true', () {
      final now = DateTime.utc(2026, 12, 22, 12);
      final store = ChannelStatsStore(logger: (_) {});

      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: chSub, name: 'Sub Channel', isSubscribed: true),
      ], now: now);
      store.recordWatchHistory([
        for (var i = 0; i < 10; i++) vid('top_$i', 'Top Channel', chTop),
        for (var i = 0; i < 3; i++) vid('mid_$i', 'Mid Channel', chMid),
        vid('once_0', 'Once Channel', chOnce),
      ], now: now);

      store.recordRecentUploads(chTop, [
        ChannelFeedVideo(videoId: 'top_0', publishedAt: now.subtract(const Duration(days: 1))),
        ChannelFeedVideo(videoId: 'top_old', publishedAt: now.subtract(const Duration(days: 8))),
      ]);
      store.recordRecentUploads(chMid, [
        ChannelFeedVideo(videoId: 'mid_new_1', publishedAt: now.subtract(const Duration(hours: 2))),
        ChannelFeedVideo(videoId: 'mid_new_2', publishedAt: now.subtract(const Duration(days: 2))),
      ]);
      store.recordRecentUploads(chSub, [
        ChannelFeedVideo(videoId: 'sub_new_1', publishedAt: now.subtract(const Duration(days: 3))),
      ]);
      store.recordRecentUploads(chOnce, [
        ChannelFeedVideo(
            videoId: 'once_new_1', publishedAt: now.subtract(const Duration(hours: 1))),
      ]);

      expect(store.orderedChannels(now: now).map((c) => c.channelId).toList(),
          [chTop, chMid, chOnce, chSub]);

      final prioritized = store.orderedChannels(prioritizeNew: true, now: now);
      expect(prioritized.map((c) => c.channelId).toList(), [chMid, chSub, chTop, chOnce]);
      expect(prioritized[0].hasNewVideos, isTrue);
      expect(prioritized[0].newVideoCount, 2);
      expect(prioritized[0].latestUploadAt, now.subtract(const Duration(hours: 2)));
      expect(prioritized[1].newVideoCount, 1);
      expect(prioritized[2].hasNewVideos, isFalse);
      expect(prioritized[2].latestUploadAt, isNull);
    });

    test('clears watched badge immediately while FEhistory still increments watchCount', () {
      final now = DateTime.utc(2026, 12, 22, 12);
      final store = ChannelStatsStore(logger: (_) {});
      store.recordWatchHistory([
        for (var i = 0; i < 3; i++) vid('mid_$i', 'Mid Channel', chMid),
      ], now: now);
      store.recordRecentUploads(chMid, [
        ChannelFeedVideo(videoId: 'mid_new_1', publishedAt: now.subtract(const Duration(hours: 2))),
        ChannelFeedVideo(videoId: 'mid_new_2', publishedAt: now.subtract(const Duration(days: 2))),
      ]);

      expect(store.isVideoWatched('mid_new_1'), isFalse);
      store.markVideoWatched('mid_new_1');
      expect(store.isVideoWatched('mid_new_1'), isTrue);
      expect(
        store.orderedChannels(prioritizeNew: true, now: now).single.newVideoCount,
        1,
      );

      store.markVideoWatched('mid_new_2');
      expect(store.orderedChannels(prioritizeNew: true, now: now).single.hasNewVideos, isFalse);

      store.recordWatchHistory(
        [vid('mid_new_1', 'Mid Channel', chMid)],
        now: now.add(const Duration(minutes: 5)),
      );
      expect(store.orderedChannels(now: now).single.watchCount, 4);
    });
  });

  group('MyouProxyServer /api/channels new videos and watch-progress clearing', () {
    const chTop = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const chSecond = 'UCbbbbbbbbbbbbbbbbbbbbbb';

    Future<({int port, List<String> feedCalls})> startNewVideosServer() async {
      final now = DateTime.now().toUtc();
      final recentIso = now.subtract(const Duration(hours: 4)).toIso8601String();
      final tmpDir = await Directory.systemTemp.createTemp('myou_ch_new_');
      addTearDown(() => tmpDir.delete(recursive: true));

      final feedCalls = <String>[];
      final checker = ChannelFeedChecker(
        clock: () => now,
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id'] ?? '';
          feedCalls.add(id);
          if (id == chSecond) {
            return (
              statusCode: 200,
              body: atomFeedXml([
                (
                  id: 'fresh_vid_1',
                  published: recentIso,
                  href: 'https://www.youtube.com/watch?v=fresh_vid_1',
                  title: 'Brand New',
                ),
              ]),
            );
          }
          return (statusCode: 200, body: atomFeedXml(const []));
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
              for (var i = 0; i < 5; i++)
                RecommendedVideo(
                  id: 'top_$i',
                  title: 'Top $i',
                  channel: 'Top Channel',
                  channelId: chTop,
                  thumbnailUrl: '',
                  durationSeconds: 60,
                  durationText: '1:00',
                ),
              for (var i = 0; i < 2; i++)
                RecommendedVideo(
                  id: 'sec_$i',
                  title: 'Second $i',
                  channel: 'Second Channel',
                  channelId: chSecond,
                  thumbnailUrl: '',
                  durationSeconds: 60,
                  durationText: '1:00',
                ),
            ],
          ),
        ),
      );
      await server.start();
      addTearDown(() async {
        await server.stop();
        checker.close();
      });
      return (port: server.boundHttpPort, feedCalls: feedCalls);
    }

    test('returns new-video metadata in two-tier order', () async {
      final ctx = await startNewVideosServer();
      final initial = await getJson(ctx.port, '/api/channels');
      expect(initial.statusCode, HttpStatus.ok);
      final channels = (initial.json['channels'] as List).cast<Map<String, dynamic>>();
      expect(channels.map((c) => c['channelId']).toList(), [chSecond, chTop]);
      expect(channels[0]['hasNewVideos'], isTrue);
      expect(channels[0]['newVideoCount'], 1);
      expect(channels[0]['latestUploadAt'], isA<String>());
      expect(DateTime.tryParse(channels[0]['latestUploadAt'] as String), isNotNull);
      expect(channels[1]['hasNewVideos'], isFalse);
      expect(channels[1]['newVideoCount'], 0);
    });

    test('clears new-video badge immediately on watch-progress POST', () async {
      final ctx = await startNewVideosServer();
      final initial = await getJson(ctx.port, '/api/channels');
      expect(initial.statusCode, HttpStatus.ok);

      final postRes = await requestJson(
        'POST',
        Uri.parse('http://127.0.0.1:${ctx.port}/api/watch-progress/fresh_vid_1'),
        body: {
          'sessionId': 'sess-1',
          'event': 'progress',
          'positionSec': 30,
          'durationSec': 300,
        },
      );
      expect(postRes.statusCode, HttpStatus.accepted);

      final after = await getJson(ctx.port, '/api/channels');
      expect(after.statusCode, HttpStatus.ok);
      final afterChannels = (after.json['channels'] as List).cast<Map<String, dynamic>>();
      expect(afterChannels.map((c) => c['channelId']).toList(), [chTop, chSecond]);
      expect(afterChannels[1]['hasNewVideos'], isFalse);
      expect(afterChannels[1]['newVideoCount'], 0);
    });

    test('refresh=1 fetches each eligible channel RSS feed once', () async {
      final ctx = await startNewVideosServer();
      await getJson(ctx.port, '/api/channels');

      ctx.feedCalls.clear();
      final refreshRes = await getJson(ctx.port, '/api/channels?refresh=1');
      expect(refreshRes.statusCode, HttpStatus.ok);
      expect(ctx.feedCalls.length, 2);
      expect(ctx.feedCalls.toSet(), {chTop, chSecond});
    });

    test('stale failing fetch after forceRefresh success does not poison failure cooldown',
        () async {
      final staleStarted = Completer<void>();
      final staleGate = Completer<void>();
      var calls = 0;
      addTearDown(() {
        if (!staleGate.isCompleted) staleGate.complete();
      });
      final checker = ChannelFeedChecker(
        failureCooldown: const Duration(minutes: 5),
        getTransport: (_) async {
          final n = ++calls;
          if (n == 1) {
            if (!staleStarted.isCompleted) staleStarted.complete();
            await staleGate.future;
            throw const SocketException('stale timeout');
          }
          return (
            statusCode: HttpStatus.ok,
            body: '''<?xml version="1.0" encoding="UTF-8"?>
<feed xmlns="http://www.w3.org/2005/Atom" xmlns:yt="http://www.youtube.com/xml/schemas/2015">
  <entry>
    <yt:videoId>freshVid1</yt:videoId>
    <published>2026-12-24T00:00:00+00:00</published>
    <link rel="alternate" href="https://www.youtube.com/watch?v=freshVid1"/>
  </entry>
</feed>''',
          );
        },
      );
      addTearDown(checker.close);

      final staleFut = checker.fetchLatestUploads([chTop]);
      await staleStarted.future;
      final fresh = await checker.fetchLatestUploads([chTop], forceRefresh: true);
      expect(fresh[chTop]?.map((v) => v.videoId), ['freshVid1']);

      staleGate.complete();
      await staleFut;

      final after = await checker.fetchLatestUploads([chTop]);
      expect(after[chTop]?.map((v) => v.videoId), ['freshVid1']);
      expect(calls, 2);
    });
  });
}
