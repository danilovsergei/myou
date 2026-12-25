import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

class _FakeRelatedVideosRunner implements RelatedVideosRunner {
  int calls = 0;
  final List<String> requestedVideoIds = [];
  Future<List<RecommendedVideo>> Function(String videoId, int limit, int callIndex)? handler;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20}) async {
    calls++;
    requestedVideoIds.add(videoId);
    if (handler != null) {
      return handler!(videoId, limit, calls);
    }
    return [
      RecommendedVideo(
        id: 'rel_$videoId',
        title: 'Related to $videoId',
        channel: 'Related Channel',
        channelId: 'UC_REL',
        thumbnailUrl: 'https://i.ytimg.com/vi/rel_$videoId/hqdefault.jpg',
        durationSeconds: 185,
        durationText: '3:05',
      ),
    ];
  }
}

Map<String, dynamic> _compactVideoItem({
  required String videoId,
  required String title,
  required String channel,
  String channelId = 'UC_COMPACT',
  String lengthText = '1:02:03',
  String publishedTimeText = '2 months ago',
}) {
  return {
    'compactVideoRenderer': {
      'videoId': videoId,
      'title': {'simpleText': title},
      'shortBylineText': {
        'runs': [
          {
            'text': channel,
            'navigationEndpoint': {
              'browseEndpoint': {'browseId': channelId},
            },
          },
        ],
      },
      'thumbnail': {
        'thumbnails': [
          {'url': 'https://i.ytimg.com/vi/$videoId/mqdefault.jpg', 'width': 320, 'height': 180},
        ],
      },
      'lengthText': {'simpleText': lengthText},
      'publishedTimeText': {'simpleText': publishedTimeText},
    },
  };
}

void main() {
  group('InnertubeParsers.parseNextResponse', () {
    test(
        'parses logged-in itemSectionRenderer layout, ignores playlists, deduplicates, and respects limit',
        () {
      final data = watchNextResponse([
        lockupVideoItem(videoId: 'cur_vid', title: 'Current Video', channel: 'Self'),
        lockupVideoItem(
          videoId: 'vid_1',
          title: 'First Related',
          channel: 'Alpha',
          channelId: 'UC_ALPHA',
          badgeText: '23:37',
          views: '5.2K',
          uploaded: '1d ago',
          sources: const [
            {'url': 'https://i.ytimg.com/vi/vid_1/default.jpg', 'width': 168, 'height': 94},
            {'url': 'https://i.ytimg.com/vi/vid_1/hqdefault.jpg', 'width': 336, 'height': 188},
          ],
        ),
        lockupVideoItem(videoId: 'vid_1', title: 'Duplicate Related', channel: 'Alpha'),
        lockupVideoItem(
          videoId: 'pl_1',
          title: 'Mix Playlist',
          channel: 'YouTube',
          contentType: 'LOCKUP_CONTENT_TYPE_PLAYLIST',
        ),
        continuationItem('CONT_REL_1'),
      ]);

      final all = InnertubeParsers.parseNextResponse(
        data,
        excludeVideoId: 'cur_vid',
        limit: 20,
      );
      expect(all.single.id, 'vid_1');
      expect(all.single.title, 'First Related');
      expect(all.single.channel, 'Alpha');
      expect(all.single.channelId, 'UC_ALPHA');
      expect(all.single.thumbnailUrl, 'https://i.ytimg.com/vi/vid_1/hqdefault.jpg');
      expect(all.single.durationText, '23:37');
      expect(all.single.durationSeconds, 1417);
      expect(all.single.isLive, isFalse);
      expect(all.single.uploadDate, '1d ago');
    });

    test('parses live badges, durations, and respects limit in itemSectionRenderer', () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  {
                    'itemSectionRenderer': {
                      'contents': [
                        lockupVideoItem(
                          videoId: 'vid_live',
                          title: 'Live Match',
                          channel: 'Live Chan',
                          badgeText: 'LIVE',
                          badgeStyle: 'THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE',
                          views: '10K watching',
                          uploaded: null,
                        ),
                        lockupVideoItem(
                          videoId: 'vid_3',
                          title: 'Third Related',
                          channel: 'Gamma',
                          badgeText: '1:02:03',
                          views: '172K views',
                          uploaded: '30\u00a0min ago',
                        ),
                        lockupVideoItem(
                          videoId: 'vid_4',
                          title: 'Fourth Related',
                          channel: 'Delta',
                          badgeText: '2:00',
                        ),
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final all = InnertubeParsers.parseNextResponse(data, excludeVideoId: 'cur_vid', limit: 20);
      expect(all[0].isLive, isTrue);
      expect(all[0].durationSeconds, isNull);
      expect(all[0].uploadDate, '');
      expect(all[1].durationSeconds, 3723);
      expect(all[1].uploadDate, '30 min ago');
      expect(
        InnertubeParsers.parseNextResponse(data, excludeVideoId: 'cur_vid', limit: 2),
        hasLength(2),
      );
    });

    test('parses cookieless top-level lockupViewModel and compactVideoRenderer entries', () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  lockupVideoItem(
                    videoId: 'top_1',
                    title: 'Top Lockup',
                    channel: 'Top Chan',
                    sources: const [],
                    badgeText: '10:05',
                    views: '42K views',
                    uploaded: null,
                  ),
                  _compactVideoItem(
                    videoId: 'cmp_1',
                    title: 'Compact Video',
                    channel: 'Compact Chan',
                    lengthText: '1:02:03',
                    publishedTimeText: '2 months ago',
                  ),
                  {'continuationItemRenderer': {}},
                ],
              },
            },
          },
        },
      };

      final parsed = InnertubeParsers.parseNextResponse(
        data,
        excludeVideoId: 'other',
      );
      expect(parsed.length, 2);
      expect(parsed[0].id, 'top_1');
      expect(parsed[0].thumbnailUrl, 'https://i.ytimg.com/vi/top_1/hqdefault.jpg');
      expect(parsed[0].durationSeconds, 605);
      expect(parsed[0].uploadDate, '');

      expect(parsed[1].id, 'cmp_1');
      expect(parsed[1].title, 'Compact Video');
      expect(parsed[1].channel, 'Compact Chan');
      expect(parsed[1].channelId, 'UC_COMPACT');
      expect(parsed[1].durationSeconds, 3723);
      expect(parsed[1].uploadDate, '2 months ago');
    });
  });

  group('InnertubeClient.fetchRelatedVideos', () {
    test('sends authenticated Innertube POST with Cookie, SAPISIDHASH, Origin, and Referer',
        () async {
      final cookieProvider = FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=abc; SAPISID=sapi_123',
          sapisid: 'sapi_123',
          userAgent: 'TestUA/1.0',
        ),
      );
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      String? capturedBody;

      final fetcher = InnertubeClient(
        cookieProvider: cookieProvider,
        transport: (uri, headers, body) async {
          capturedUri = uri;
          capturedHeaders = Map.of(headers);
          capturedBody = body;
          return (
            statusCode: 200,
            body: jsonEncode({
              'contents': {
                'twoColumnWatchNextResults': {
                  'secondaryResults': {
                    'secondaryResults': {
                      'results': [
                        {
                          'itemSectionRenderer': {
                            'contents': [
                              lockupVideoItem(
                                  videoId: 'rel_auth', title: 'Auth Rec', channel: 'Chan'),
                            ],
                          },
                        },
                      ],
                    },
                  },
                },
              },
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      final videos = await fetcher.fetchRelatedVideos('vid_main', limit: 10);
      expect(videos.map((v) => v.id).toList(), ['rel_auth']);
      expect(capturedUri.toString(), 'https://www.youtube.com/youtubei/v1/next?prettyPrint=false');
      expect(capturedHeaders!['Cookie'], 'SID=abc; SAPISID=sapi_123');
      expect(capturedHeaders!['Authorization'], startsWith('SAPISIDHASH '));
      expect(capturedHeaders!['Origin'], 'https://www.youtube.com');
      expect(capturedHeaders!['Referer'], 'https://www.youtube.com/watch?v=vid_main');
      expect(jsonDecode(capturedBody!)['videoId'], 'vid_main');
    });

    test('falls back to cookieless request when cookies fail or auth returns empty/non-200',
        () async {
      final cookieProvider = FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=expired; SAPISID=bad',
          sapisid: 'bad',
          userAgent: 'UA',
        ),
      );
      final attempts = <bool>[];
      final fetcher = InnertubeClient(
        cookieProvider: cookieProvider,
        transport: (uri, headers, body) async {
          final hasCookie = headers.containsKey('Cookie');
          attempts.add(hasCookie);
          if (hasCookie) {
            return (statusCode: 200, body: '{"contents":{}}');
          }
          return (
            statusCode: 200,
            body: jsonEncode({
              'contents': {
                'twoColumnWatchNextResults': {
                  'secondaryResults': {
                    'secondaryResults': {
                      'results': [
                        lockupVideoItem(videoId: 'rel_anon', title: 'Anon Rec', channel: 'Anon'),
                      ],
                    },
                  },
                },
              },
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      final videos = await fetcher.fetchRelatedVideos('vid_main');
      expect(attempts, [true, false]);
      expect(videos.map((v) => v.id).toList(), ['rel_anon']);
    });

    test('throws instead of masking failure as empty list when both auth and cookieless fail',
        () async {
      final cookieProvider = FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=x; SAPISID=y',
          sapisid: 'y',
          userAgent: 'UA',
        ),
      );
      final fetcher = InnertubeClient(
        cookieProvider: cookieProvider,
        transport: (uri, headers, body) async {
          return (statusCode: 502, body: 'Bad Gateway');
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.fetchRelatedVideos('vid_fail'),
        throwsA(isA<HttpException>().having((e) => e.message, 'message', contains('502'))),
      );
    });

    test('fetchRelatedVideos refreshes stale cookies on HTTP 401 auth failure', () async {
      final seenCookies = <String?>[];
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 'sapi_old'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 'sapi_new'),
      );
      final client = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          seenCookies.add(headers['Cookie']);
          if (headers['Cookie'] == 'SID=stale') {
            return (statusCode: 401, body: '{"error":"unauthorized"}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(watchNextResponse([
              lockupVideoItem(videoId: 'rel_ok', title: 'Fresh Related', channel: 'Chan'),
            ])),
          );
        },
      );
      addTearDown(client.close);

      final videos = await client.fetchRelatedVideos('vidAuth');
      expect(provider.refreshCalls, 1);
      expect(seenCookies, ['SID=stale', 'SID=fresh']);
      expect(videos.single.id, 'rel_ok');
    });
  });

  group('MyouProxyServer GET /api/related/<videoId>', () {
    test('validates videoId, returns 501 when unsupported, caches and refreshes', () async {
      final noRelatedServer = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
        ),
      );
      await noRelatedServer.start();
      try {
        final r = await requestJson('GET',
            Uri.parse('http://127.0.0.1:${noRelatedServer.boundHttpPort}/api/related/abc123'));
        expect(r.statusCode, HttpStatus.notImplemented);
      } finally {
        await noRelatedServer.stop();
      }

      final relatedRunner = _FakeRelatedVideosRunner();
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          related: relatedRunner,
        ),
      );
      await server.start();
      final base = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');

      try {
        final bad = await requestJson('GET', base.resolve('/api/related/bad!id'));
        expect(bad.statusCode, HttpStatus.badRequest);

        final r1 = await requestJson('GET', base.resolve('/api/related/abc123?limit=10'));
        expect(r1.statusCode, HttpStatus.ok);
        final j1 = r1.json;
        expect(j1['videoId'], 'abc123');
        expect(j1['cached'], isFalse);
        expect((j1['videos'] as List).length, 1);

        final r2 = await requestJson('GET', base.resolve('/api/related/abc123?limit=10'));
        final j2 = r2.json;
        expect(j2['cached'], isTrue);
        expect(relatedRunner.calls, 1);

        final r3 = await requestJson('GET', base.resolve('/api/related/abc123?limit=10&refresh=1'));
        final j3 = r3.json;
        expect(j3['cached'], isFalse);
        expect(relatedRunner.calls, 2);
      } finally {
        await server.stop();
      }
    });

    test('refresh=1 epoch guard prevents stale in-flight response from overwriting cache',
        () async {
      final slowStarted = Completer<void>();
      final fastStarted = Completer<void>();
      final slowCompleter = Completer<List<RecommendedVideo>>();
      final fastCompleter = Completer<List<RecommendedVideo>>();
      addTearDown(() {
        if (!slowCompleter.isCompleted) slowCompleter.complete(const []);
        if (!fastCompleter.isCompleted) fastCompleter.complete(const []);
      });
      final relatedRunner = _FakeRelatedVideosRunner()
        ..handler = (videoId, limit, callIndex) {
          if (callIndex == 1) {
            if (!slowStarted.isCompleted) slowStarted.complete();
            return slowCompleter.future;
          }
          if (!fastStarted.isCompleted) fastStarted.complete();
          return fastCompleter.future;
        };

      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner(), related: relatedRunner),
      );
      await server.start();
      addTearDown(server.stop);
      final base = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');

      final fSlow = requestJson('GET', base.resolve('/api/related/race_vid?limit=10'));
      await slowStarted.future;
      final fFast = requestJson('GET', base.resolve('/api/related/race_vid?limit=10&refresh=1'));
      await fastStarted.future;

      fastCompleter.complete(const [
        RecommendedVideo(
          id: 'fresh_item',
          title: 'Fresh',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      await fFast;

      slowCompleter.complete(const [
        RecommendedVideo(
          id: 'stale_item',
          title: 'Stale',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      await fSlow;

      final check = await requestJson('GET', base.resolve('/api/related/race_vid?limit=10'));
      expect(check.json['cached'], isTrue);
      expect((check.json['videos'] as List).first['id'], 'fresh_item');
    });

    test('bounds related cache to 64 distinct keys', () async {
      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner(), related: _FakeRelatedVideosRunner()),
      );
      await server.start();
      addTearDown(server.stop);
      final base = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');

      for (var i = 0; i < 70; i++) {
        await requestJson('GET', base.resolve('/api/related/vid_$i?limit=10'));
      }
      final kept = await requestJson('GET', base.resolve('/api/related/vid_69?limit=10'));
      expect(kept.json['cached'], isTrue);
      final evicted = await requestJson('GET', base.resolve('/api/related/vid_0?limit=10'));
      expect(evicted.json['cached'], isFalse);
    });
  });
}
