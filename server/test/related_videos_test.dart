import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeCookieProvider implements YouTubeCookieProvider {
  int calls = 0;
  YouTubeCookieSnapshot? snapshot;

  _FakeCookieProvider([this.snapshot]);

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async {
    calls++;
    return snapshot;
  }
}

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

class _FakeYtDlpRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async =>
      {'id': videoId, 'formats': const []};
}

Map<String, dynamic> _lockupItem({
  required String videoId,
  required String title,
  required String channel,
  String channelId = 'UC_CHAN',
  String contentType = 'LOCKUP_CONTENT_TYPE_VIDEO',
  String? badgeText = '23:37',
  String? badgeStyle = 'THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT',
  String? views = '172K views',
  String? uploaded = '1d ago',
  List<Map<String, dynamic>>? sources,
}) {
  return {
    'lockupViewModel': {
      'contentId': videoId,
      'contentType': contentType,
      'contentImage': {
        'thumbnailViewModel': {
          'image': {
            'sources': sources ??
                [
                  {'url': 'https://i.ytimg.com/vi/$videoId/default.jpg', 'width': 168, 'height': 94},
                  {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg', 'width': 336, 'height': 188},
                ],
          },
          'overlays': [
            if (badgeText != null)
              {
                'thumbnailBottomOverlayViewModel': {
                  'badges': [
                    {
                      'thumbnailBadgeViewModel': {
                        'text': badgeText,
                        if (badgeStyle != null) 'badgeStyle': badgeStyle,
                      },
                    },
                  ],
                },
              },
          ],
        },
      },
      'metadata': {
        'lockupMetadataViewModel': {
          'title': {'content': title},
          'image': {
            'decoratedAvatarViewModel': {
              'rendererContext': {
                'commandContext': {
                  'onTap': {
                    'innertubeCommand': {
                      'browseEndpoint': {'browseId': channelId},
                    },
                  },
                },
              },
            },
          },
          'metadata': {
            'contentMetadataViewModel': {
              'metadataRows': [
                {
                  'metadataParts': [
                    {'text': {'content': channel}},
                  ],
                },
                {
                  'metadataParts': [
                    if (views != null) {'text': {'content': views}},
                    if (uploaded != null) {'text': {'content': uploaded}},
                  ],
                },
              ],
            },
          },
        },
      },
    },
  };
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

Future<({int status, String body})> _getJson(Uri uri) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    return (status: resp.statusCode, body: body);
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('SHA-1 and SAPISIDHASH', () {
    test('sha1Hex matches standard RFC 3174 vectors', () {
      expect(sha1Hex(''), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
      expect(sha1Hex('abc'), 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(
        sha1Hex('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        '84983e441c3bd26ebaae4aa1f95129e5e54670f1',
      );
    });

    test('buildSapisidHash formats timestamp and SHA-1 digest correctly', () {
      const sapisid = 'test_sapisid';
      const ts = 1700000000;
      const origin = 'https://www.youtube.com';
      final expectedDigest = sha1Hex('$ts $sapisid $origin');
      expect(
        buildSapisidHash(sapisid, timestampSec: ts, origin: origin),
        'SAPISIDHASH ${ts}_$expectedDigest',
      );
    });
  });

  group('InnertubeRelatedVideosFetcher.parseNextResponse', () {
    test('parses logged-in itemSectionRenderer layout, ignores playlists, deduplicates, excludes current, respects limit', () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  {'relatedChipCloudRenderer': {}},
                  {
                    'itemSectionRenderer': {
                      'contents': [
                        _lockupItem(
                          videoId: 'cur_vid',
                          title: 'Current Video',
                          channel: 'Self',
                        ),
                        _lockupItem(
                          videoId: 'vid_1',
                          title: 'First Related',
                          channel: 'Alpha',
                          channelId: 'UC_ALPHA',
                          badgeText: '23:37',
                          views: '5.2K',
                          uploaded: '1d ago',
                        ),
                        _lockupItem(
                          videoId: 'vid_1',
                          title: 'Duplicate Related',
                          channel: 'Alpha',
                        ),
                        _lockupItem(
                          videoId: 'pl_1',
                          title: 'Mix Playlist',
                          channel: 'YouTube',
                          contentType: 'LOCKUP_CONTENT_TYPE_PLAYLIST',
                        ),
                        _lockupItem(
                          videoId: 'vid_live',
                          title: 'Live Match',
                          channel: 'Live Chan',
                          badgeText: 'LIVE',
                          badgeStyle: 'THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE',
                          views: '10K watching',
                          uploaded: null,
                        ),
                        _lockupItem(
                          videoId: 'vid_3',
                          title: 'Third Related',
                          channel: 'Gamma',
                          badgeText: '1:02:03',
                          views: '172K views',
                          uploaded: '30\u00a0min ago',
                        ),
                        {'continuationItemRenderer': {}},
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final all = InnertubeRelatedVideosFetcher.parseNextResponse(
        data,
        excludeVideoId: 'cur_vid',
        limit: 20,
      );
      expect(all.map((v) => v.id).toList(), ['vid_1', 'vid_live', 'vid_3']);

      final first = all[0];
      expect(first.title, 'First Related');
      expect(first.channel, 'Alpha');
      expect(first.channelId, 'UC_ALPHA');
      expect(first.thumbnailUrl, 'https://i.ytimg.com/vi/vid_1/hqdefault.jpg');
      expect(first.durationText, '23:37');
      expect(first.durationSeconds, 1417);
      expect(first.isLive, isFalse);
      expect(first.uploadDate, '1d ago');

      final live = all[1];
      expect(live.isLive, isTrue);
      expect(live.durationSeconds, isNull);
      expect(live.uploadDate, '');

      final third = all[2];
      expect(third.durationSeconds, 3723);
      expect(third.uploadDate, '30 min ago');

      final limited = InnertubeRelatedVideosFetcher.parseNextResponse(
        data,
        excludeVideoId: 'cur_vid',
        limit: 2,
      );
      expect(limited.length, 2);
    });

    test('parses cookieless top-level lockupViewModel and compactVideoRenderer entries', () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  _lockupItem(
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

      final parsed = InnertubeRelatedVideosFetcher.parseNextResponse(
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

  group('InnertubeRelatedVideosFetcher.fetchRelatedVideos', () {
    test('sends authenticated Innertube POST with Cookie, SAPISIDHASH, Origin, and Referer', () async {
      final cookieProvider = _FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=abc; SAPISID=sapi_123',
          sapisid: 'sapi_123',
          userAgent: 'TestUA/1.0',
        ),
      );
      Uri? capturedUri;
      Map<String, String>? capturedHeaders;
      String? capturedBody;

      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookieProvider,
        transportOverride: (uri, headers, body) async {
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
                              _lockupItem(videoId: 'rel_auth', title: 'Auth Rec', channel: 'Chan'),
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

      final videos = await fetcher.fetchRelatedVideos('vid_main', limit: 10);
      expect(videos.map((v) => v.id).toList(), ['rel_auth']);
      expect(capturedUri.toString(), 'https://www.youtube.com/youtubei/v1/next?prettyPrint=false');
      expect(capturedHeaders!['Cookie'], 'SID=abc; SAPISID=sapi_123');
      expect(capturedHeaders!['Authorization'], startsWith('SAPISIDHASH '));
      expect(capturedHeaders!['Origin'], 'https://www.youtube.com');
      expect(capturedHeaders!['Referer'], 'https://www.youtube.com/watch?v=vid_main');
      expect(jsonDecode(capturedBody!)['videoId'], 'vid_main');

      fetcher.close();
    });

    test('falls back to cookieless request when cookies fail or auth returns empty/non-200', () async {
      final cookieProvider = _FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=expired; SAPISID=bad',
          sapisid: 'bad',
          userAgent: 'UA',
        ),
      );
      final attempts = <bool>[];
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookieProvider,
        transportOverride: (uri, headers, body) async {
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
                        _lockupItem(videoId: 'rel_anon', title: 'Anon Rec', channel: 'Anon'),
                      ],
                    },
                  },
                },
              },
            }),
          );
        },
      );

      final videos = await fetcher.fetchRelatedVideos('vid_main');
      expect(attempts, [true, false]);
      expect(videos.map((v) => v.id).toList(), ['rel_anon']);
      fetcher.close();
    });

    test('throws instead of masking failure as empty list when both auth and cookieless fail', () async {
      final cookieProvider = _FakeCookieProvider(
        YouTubeCookieSnapshot(
          cookieHeader: 'SID=x; SAPISID=y',
          sapisid: 'y',
          userAgent: 'UA',
        ),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookieProvider,
        transportOverride: (uri, headers, body) async {
          return (statusCode: 502, body: 'Bad Gateway');
        },
      );

      await expectLater(
        fetcher.fetchRelatedVideos('vid_fail'),
        throwsA(isA<HttpException>().having((e) => e.message, 'message', contains('502'))),
      );
      fetcher.close();
    });
  });

  group('ProcessYouTubeCookieProvider', () {
    test('caches snapshot within TTL, passes positional args, and does not log cookies on parse error', () async {
      final calls = <List<String>>[];
      final logs = <String>[];
      final provider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        ytdlpOverride: '/opt/myou/server/bin/yt-dlp',
        pythonOverride: 'python3',
        logger: logs.add,
        processRunnerOverride: (exe, args) async {
          calls.add(args);
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'cookieHeader': 'SID=secret_val; SAPISID=sapi_val',
              'sapisid': 'sapi_val',
              'userAgent': 'CustomUA/2.0',
            }),
            '',
          );
        },
      );

      final s1 = await provider.getCookies();
      final s2 = await provider.getCookies();
      expect(calls.length, 1);
      expect(calls.single.length, 4);
      expect(calls.single[0], '-c');
      expect(calls.single[2], 'chrome');
      expect(calls.single[3], '/opt/myou/server/bin/yt-dlp');
      expect(s1?.sapisid, 'sapi_val');
      expect(s2?.cookieHeader, 'SID=secret_val; SAPISID=sapi_val');

      final badProvider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        pythonOverride: 'python3',
        logger: logs.add,
        processRunnerOverride: (exe, args) async =>
            ProcessResult(0, 0, 'broken SID=super_secret_cookie', ''),
      );
      expect(await badProvider.getCookies(), isNull);
      expect(logs.any((l) => l.contains('super_secret_cookie')), isFalse);

      var failCalls = 0;
      final backoffProvider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        pythonOverride: 'python3',
        failureCooldown: const Duration(minutes: 2),
        processRunnerOverride: (exe, args) async {
          failCalls++;
          return ProcessResult(0, 1, '', 'cookie locked');
        },
      );
      expect(await backoffProvider.getCookies(), isNull);
      expect(await backoffProvider.getCookies(), isNull);
      expect(failCalls, 1);
    });
  });

  group('MyouProxyServer GET /api/related/<videoId>', () {
    test('validates videoId, returns 501 when unsupported, caches and refreshes', () async {
      final noRelatedServer = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
      );
      await noRelatedServer.start();
      try {
        final r = await _getJson(Uri.parse('http://127.0.0.1:${noRelatedServer.boundHttpPort}/api/related/abc123'));
        expect(r.status, HttpStatus.notImplemented);
      } finally {
        await noRelatedServer.stop();
      }

      final relatedRunner = _FakeRelatedVideosRunner();
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        relatedRunner: relatedRunner,
      );
      await server.start();
      final base = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');

      try {
        final bad = await _getJson(base.resolve('/api/related/bad!id'));
        expect(bad.status, HttpStatus.badRequest);

        final r1 = await _getJson(base.resolve('/api/related/abc123?limit=10'));
        expect(r1.status, HttpStatus.ok);
        final j1 = jsonDecode(r1.body) as Map<String, dynamic>;
        expect(j1['videoId'], 'abc123');
        expect(j1['cached'], isFalse);
        expect((j1['videos'] as List).length, 1);

        final r2 = await _getJson(base.resolve('/api/related/abc123?limit=10'));
        final j2 = jsonDecode(r2.body) as Map<String, dynamic>;
        expect(j2['cached'], isTrue);
        expect(relatedRunner.calls, 1);

        final r3 = await _getJson(base.resolve('/api/related/abc123?limit=10&refresh=1'));
        final j3 = jsonDecode(r3.body) as Map<String, dynamic>;
        expect(j3['cached'], isFalse);
        expect(relatedRunner.calls, 2);
      } finally {
        await server.stop();
      }
    });

    test('refresh=1 epoch guard prevents stale in-flight response from overwriting newer cache and bounds cache size', () async {
      final slowCompleter = Completer<List<RecommendedVideo>>();
      final fastCompleter = Completer<List<RecommendedVideo>>();
      final relatedRunner = _FakeRelatedVideosRunner()
        ..handler = (videoId, limit, callIndex) {
          if (videoId == 'race_vid') {
            return callIndex == 1 ? slowCompleter.future : fastCompleter.future;
          }
          return Future.value([
            RecommendedVideo(
              id: 'r_$videoId',
              title: 'Rel $videoId',
              channel: 'Chan',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ]);
        };

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        relatedRunner: relatedRunner,
      );
      await server.start();
      final base = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');

      try {
        final fSlow = _getJson(base.resolve('/api/related/race_vid?limit=10'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final fFast = _getJson(base.resolve('/api/related/race_vid?limit=10&refresh=1'));
        await Future<void>.delayed(const Duration(milliseconds: 20));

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

        final check = await _getJson(base.resolve('/api/related/race_vid?limit=10'));
        final checkJson = jsonDecode(check.body) as Map<String, dynamic>;
        expect(checkJson['cached'], isTrue);
        expect((checkJson['videos'] as List).first['id'], 'fresh_item');

        // Fill > 64 distinct keys and confirm oldest key is evicted.
        for (var i = 0; i < 70; i++) {
          await _getJson(base.resolve('/api/related/vid_$i?limit=10'));
        }
        final evicted = await _getJson(base.resolve('/api/related/vid_0?limit=10'));
        expect(jsonDecode(evicted.body)['cached'], isFalse);
      } finally {
        await server.stop();
      }
    });
  });
}
