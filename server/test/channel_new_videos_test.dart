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

String _atomFeed(List<({String id, String published, String href, String title})> entries) {
  final buffer = StringBuffer()
    ..writeln('<?xml version="1.0" encoding="UTF-8"?>')
    ..writeln('<feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns="http://www.w3.org/2005/Atom">');
  for (final e in entries) {
    buffer
      ..writeln('  <entry>')
      ..writeln('    <yt:videoId>${e.id}</yt:videoId>')
      ..writeln('    <title>${e.title}</title>')
      ..writeln('    <link rel="alternate" href="${e.href}"/>')
      ..writeln('    <published>${e.published}</published>')
      ..writeln('  </entry>');
  }
  buffer.writeln('</feed>');
  return buffer.toString();
}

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

    test('caches results for TTL, bypasses on forceRefresh, isolates errors, skips non-UC IDs', () async {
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
            body: _atomFeed([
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

      // Non-Atom HTTP 200 response must not wipe cached valid feed for chC.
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
            body: _atomFeed([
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

      // Advance past TTL: refetches chA; error on chA still isolates chC.
      calls.clear();
      chAFail = true;
      now = now.add(const Duration(minutes: 16));
      final fourth = await checker.fetchLatestUploads([chA, chC]);
      expect(calls.toSet(), {chA, chC});
      expect(fourth.containsKey(chA), isFalse);
      expect(fourth[chC]!.single.videoId, 'vid_$chC');
    });

    test('bounds concurrency to configured limit and isolates timeouts', () async {
      final ids = [
        for (var i = 0; i < 8; i++) 'UC${i.toString().padLeft(22, 'a')}',
      ];
      var inFlight = 0;
      var maxInFlight = 0;
      final checker = ChannelFeedChecker(
        concurrency: 5,
        requestTimeout: const Duration(milliseconds: 50),
        logger: (_) {},
        getTransport: (uri) async {
          final id = uri.queryParameters['channel_id'] ?? '';
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          try {
            if (id == ids[0]) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
            } else {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            return (statusCode: 200, body: _atomFeed(const []));
          } finally {
            inFlight--;
          }
        },
      );
      addTearDown(checker.close);

      final result = await checker.fetchLatestUploads(ids);
      expect(maxInFlight, lessThanOrEqualTo(5));
      expect(result.containsKey(ids[0]), isFalse); // timed out
      expect(result.length, 7);
    });
  });

  group('ChannelStatsStore new-videos tracking and two-tier ordering', () {
    const chTop = 'UC1111111111111111111111';
    const chMid = 'UC2222222222222222222222';
    const chSub = 'UC3333333333333333333333';
    const chOnce = 'UC4444444444444444444444';

    test('applies 7-day window, clears watched videos, and orders two-tier only when prioritizeNew=true', () {
      final now = DateTime.utc(2026, 12, 22, 12);
      final store = ChannelStatsStore(logger: (_) {});

      store.recordSubscribedChannels([
        const ChannelSummary(channelId: chSub, name: 'Sub Channel', isSubscribed: true),
      ], now: now);
      store.recordWatchHistory([
        for (var i = 0; i < 10; i++)
          RecommendedVideo(
            id: 'top_$i',
            title: 'Top $i',
            channel: 'Top Channel',
            channelId: chTop,
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
        for (var i = 0; i < 3; i++)
          RecommendedVideo(
            id: 'mid_$i',
            title: 'Mid $i',
            channel: 'Mid Channel',
            channelId: chMid,
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
        const RecommendedVideo(
          id: 'once_0',
          title: 'Once 0',
          channel: 'Once Channel',
          channelId: chOnce,
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ], now: now);

      store.recordRecentUploads(chTop, [
        ChannelFeedVideo(videoId: 'top_0', publishedAt: now.subtract(const Duration(days: 1))), // already watched
        ChannelFeedVideo(videoId: 'top_old', publishedAt: now.subtract(const Duration(days: 8))), // outside 7d window
      ]);
      store.recordRecentUploads(chMid, [
        ChannelFeedVideo(videoId: 'mid_new_1', publishedAt: now.subtract(const Duration(hours: 2))),
        ChannelFeedVideo(videoId: 'mid_new_2', publishedAt: now.subtract(const Duration(days: 2))),
      ]);
      store.recordRecentUploads(chSub, [
        ChannelFeedVideo(videoId: 'sub_new_1', publishedAt: now.subtract(const Duration(days: 3))),
      ]);
      store.recordRecentUploads(chOnce, [
        // watchCount == 1 && !isSubscribed -> must NOT be promoted into tier 1
        ChannelFeedVideo(videoId: 'once_new_1', publishedAt: now.subtract(const Duration(hours: 1))),
      ]);

      // Default / voice search ordering stays strict watch frequency.
      final strict = store.orderedChannels(now: now);
      expect(strict.map((c) => c.channelId).toList(), [chTop, chMid, chOnce, chSub]);

      // Two-tier ordering promotes eligible channels with new videos (watchCount >= 2 || isSubscribed).
      final prioritized = store.orderedChannels(prioritizeNew: true, now: now);
      expect(prioritized.map((c) => c.channelId).toList(), [chMid, chSub, chTop, chOnce]);

      final mid = prioritized[0];
      expect(mid.hasNewVideos, isTrue);
      expect(mid.newVideoCount, 2);
      expect(mid.latestUploadAt, now.subtract(const Duration(hours: 2)));

      final sub = prioritized[1];
      expect(sub.hasNewVideos, isTrue);
      expect(sub.newVideoCount, 1);

      final top = prioritized[2];
      expect(top.hasNewVideos, isFalse);
      expect(top.newVideoCount, 0);
      expect(top.latestUploadAt, isNull);

      // Mark one mid video watched -> count drops from 2 to 1; mark second -> badge clears and drops to tier 2.
      expect(store.isVideoWatched('mid_new_1'), isFalse);
      store.markVideoWatched('mid_new_1');
      expect(store.isVideoWatched('mid_new_1'), isTrue);
      expect(
        store.orderedChannels(prioritizeNew: true, now: now).firstWhere((c) => c.channelId == chMid).newVideoCount,
        1,
      );

      store.markVideoWatched('mid_new_2');
      final afterClear = store.orderedChannels(prioritizeNew: true, now: now);
      expect(afterClear.map((c) => c.channelId).toList(), [chSub, chTop, chMid, chOnce]);
      expect(afterClear.firstWhere((c) => c.channelId == chMid).hasNewVideos, isFalse);

      // Subsequent FEhistory scan must still increment watchCount for videos marked via watch-progress.
      store.recordWatchHistory([
        const RecommendedVideo(
          id: 'mid_new_1',
          title: 'Mid New 1',
          channel: 'Mid Channel',
          channelId: chMid,
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ], now: now.add(const Duration(minutes: 5)));
      expect(
        store.orderedChannels(now: now).firstWhere((c) => c.channelId == chMid).watchCount,
        4,
      );
    });
  });

  group('MyouProxyServer /api/channels new videos and watch-progress clearing', () {
    const chTop = 'UCaaaaaaaaaaaaaaaaaaaaaa';
    const chSecond = 'UCbbbbbbbbbbbbbbbbbbbbbb';

    test('returns new-video metadata in two-tier order and clears immediately on watch-progress POST', () async {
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
              body: _atomFeed([
                (
                  id: 'fresh_vid_1',
                  published: recentIso,
                  href: 'https://www.youtube.com/watch?v=fresh_vid_1',
                  title: 'Brand New',
                ),
              ]),
            );
          }
          return (statusCode: 200, body: _atomFeed(const []));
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
      );
      await server.start();
      addTearDown(() async {
        await server.stop();
        checker.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      Future<Map<String, dynamic>> getChannels() async {
        final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/channels'));
        final resp = await req.close();
        expect(resp.statusCode, HttpStatus.ok);
        return jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
      }

      final initial = await getChannels();
      final channels = (initial['channels'] as List).cast<Map<String, dynamic>>();
      expect(channels.map((c) => c['channelId']).toList(), [chSecond, chTop]);
      expect(channels[0]['hasNewVideos'], isTrue);
      expect(channels[0]['newVideoCount'], 1);
      expect(channels[0]['latestUploadAt'], isNotNull);
      expect(channels[1]['hasNewVideos'], isFalse);
      expect(channels[1]['newVideoCount'], 0);

      // Reporting watch progress clears the badge immediately without waiting for FEhistory.
      final postReq = await client.postUrl(
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/watch-progress/fresh_vid_1'),
      );
      postReq.headers.contentType = ContentType.json;
      postReq.add(utf8.encode(jsonEncode({
        'sessionId': 'sess-1',
        'event': 'progress',
        'positionSec': 30,
        'durationSec': 300,
      })));
      final postResp = await postReq.close();
      expect(postResp.statusCode, HttpStatus.accepted);
      await postResp.drain<void>();

      final after = await getChannels();
      final afterChannels = (after['channels'] as List).cast<Map<String, dynamic>>();
      expect(afterChannels.map((c) => c['channelId']).toList(), [chTop, chSecond]);
      expect(afterChannels[1]['hasNewVideos'], isFalse);
      expect(afterChannels[1]['newVideoCount'], 0);

      // refresh=1 must perform exactly one RSS fetch per eligible channel (no double refresh).
      feedCalls.clear();
      final refreshReq = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/channels?refresh=1'),
      );
      final refreshResp = await refreshReq.close();
      expect(refreshResp.statusCode, HttpStatus.ok);
      await refreshResp.drain<void>();
      expect(feedCalls.length, 2);
      expect(feedCalls.toSet(), {chTop, chSecond});
    });
  });
}
