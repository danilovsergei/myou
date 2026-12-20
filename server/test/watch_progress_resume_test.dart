import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeCookieProvider implements YouTubeCookieProvider {
  YouTubeCookieSnapshot? snapshot;
  int calls = 0;

  _FakeCookieProvider(this.snapshot);

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async {
    calls++;
    return snapshot;
  }
}

class _StubYtDlpRunner implements YtDlpRunner {
  int recCalls = 0;
  List<RecommendedVideo> recs = const [];

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    recCalls++;
    return recs;
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async =>
      {'id': videoId, 'formats': const []};
}

Map<String, dynamic> _browseLockup({
  required String id,
  String title = 'Test Video',
  String channel = 'Creator',
  String channelId = 'UC_123',
  String badge = '28:38',
  bool isLive = false,
  int? startPercent,
  int? onTapStartTimeSeconds,
  int? itemPlaybackStartTimeSeconds,
  String contentType = 'LOCKUP_CONTENT_TYPE_VIDEO',
  String uploadDate = '11 hours ago',
}) {
  return {
    'richItemRenderer': {
      'content': {
        'lockupViewModel': {
          'contentId': id,
          'contentType': contentType,
          'contentImage': {
            'thumbnailViewModel': {
              'image': {
                'sources': [
                  {'url': 'https://i.ytimg.com/vi/$id/hq720.jpg', 'width': 720},
                ],
              },
              'overlays': [
                {
                  'thumbnailBottomOverlayViewModel': {
                    if (startPercent != null)
                      'progressBar': {
                        'thumbnailOverlayProgressBarViewModel': {
                          'startPercent': startPercent,
                        },
                      },
                    'badges': [
                      {
                        'thumbnailBadgeViewModel': {
                          'text': isLive ? 'LIVE' : badge,
                          'badgeStyle': isLive
                              ? 'THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE'
                              : 'THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT',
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
                        {
                          'text': {'content': channel},
                        },
                      ],
                    },
                    {
                      'metadataParts': [
                        {
                          'text': {'content': '3.9K views'},
                        },
                        {
                          'text': {'content': uploadDate},
                        },
                      ],
                    },
                  ],
                },
              },
            },
          },
          if (onTapStartTimeSeconds != null)
            'rendererContext': {
              'commandContext': {
                'onTap': {
                  'innertubeCommand': {
                    'watchEndpoint': {'startTimeSeconds': onTapStartTimeSeconds},
                  },
                },
              },
            },
          if (itemPlaybackStartTimeSeconds != null)
            'itemPlayback': {
              'inlinePlayerData': {
                'onSelect': {
                  'innertubeCommand': {
                    'watchEndpoint': {'startTimeSeconds': itemPlaybackStartTimeSeconds},
                  },
                },
              },
            },
        },
      },
    },
  };
}

Map<String, dynamic> _videoRenderer({
  required String id,
  String title = 'Classic Video',
  String channel = 'Classic Channel',
  String channelId = 'UC_CL',
  String lengthText = '10:00',
  int? percentDurationWatched,
  int? startTimeSeconds,
  bool useOwnerText = true,
}) {
  return {
    'videoRenderer': {
      'videoId': id,
      'title': {'simpleText': title},
      if (useOwnerText)
        'ownerText': {
          'runs': [
            {
              'text': channel,
              'navigationEndpoint': {
                'browseEndpoint': {'browseId': channelId},
              },
            },
          ],
        }
      else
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
      'lengthText': {'simpleText': lengthText},
      'publishedTimeText': {'simpleText': '2 days ago'},
      'thumbnail': {
        'thumbnails': [
          {'url': 'https://i.ytimg.com/vi/$id/hqdefault.jpg', 'width': 480},
        ],
      },
      if (percentDurationWatched != null)
        'thumbnailOverlays': [
          {
            'thumbnailOverlayResumePlaybackRenderer': {
              'percentDurationWatched': percentDurationWatched,
            },
          },
        ],
      if (startTimeSeconds != null)
        'navigationEndpoint': {
          'watchEndpoint': {'startTimeSeconds': startTimeSeconds},
        },
    },
  };
}

void main() {
  group('InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse', () {
    test('parses lockupViewModel progress, startTimeSeconds, itemPlayback fallback, and skips noise', () {
      final data = {
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'selected': true,
                  'content': {
                    'richGridRenderer': {
                      'contents': [
                        _browseLockup(
                          id: 'vid_ontap',
                          title: 'OnTap Resume',
                          channel: 'Chan A',
                          badge: '28:38',
                          startPercent: 36,
                          onTapStartTimeSeconds: 624,
                        ),
                        {'richSectionRenderer': {}},
                        {
                          'richItemRenderer': {
                            'content': {'adSlotRenderer': {}},
                          },
                        },
                        _browseLockup(
                          id: 'vid_playlist',
                          contentType: 'LOCKUP_CONTENT_TYPE_PLAYLIST',
                        ),
                        _browseLockup(
                          id: 'vid_inline',
                          title: 'Inline Fallback',
                          badge: '10:00',
                          startPercent: 25,
                          itemPlaybackStartTimeSeconds: 155,
                        ),
                        _browseLockup(
                          id: 'vid_derived',
                          title: 'Derived From Percent',
                          badge: '10:00',
                          startPercent: 40,
                        ),
                        _browseLockup(
                          id: 'vid_finished',
                          title: 'Finished Video',
                          badge: '10:00',
                          startPercent: 98,
                          onTapStartTimeSeconds: 590,
                        ),
                        _browseLockup(
                          id: 'vid_near_end',
                          title: 'Near End Video',
                          badge: '10:00',
                          startPercent: 90,
                          onTapStartTimeSeconds: 596,
                        ),
                        _browseLockup(
                          id: 'vid_live',
                          title: 'Live Stream',
                          isLive: true,
                          startPercent: 50,
                          onTapStartTimeSeconds: 120,
                        ),
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'TOKEN_PAGE_2'},
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse(
        data,
        limit: 30,
      );

      expect(parsed.continuationToken, 'TOKEN_PAGE_2');
      expect(parsed.videos.map((v) => v.id).toList(), [
        'vid_ontap',
        'vid_inline',
        'vid_derived',
        'vid_finished',
        'vid_near_end',
        'vid_live',
      ]);

      final byId = {for (final v in parsed.videos) v.id: v};
      expect(byId['vid_ontap']!.watchedPercent, 36);
      expect(byId['vid_ontap']!.resumePositionSeconds, 624);
      expect(byId['vid_ontap']!.channel, 'Chan A');
      expect(byId['vid_ontap']!.durationSeconds, 28 * 60 + 38);
      expect(byId['vid_ontap']!.uploadDate, '11 hours ago');

      expect(byId['vid_inline']!.watchedPercent, 25);
      expect(byId['vid_inline']!.resumePositionSeconds, 155);

      expect(byId['vid_derived']!.watchedPercent, 40);
      expect(byId['vid_derived']!.resumePositionSeconds, 240);

      expect(byId['vid_finished']!.watchedPercent, 98);
      expect(byId['vid_finished']!.resumePositionSeconds, isNull);

      expect(byId['vid_near_end']!.watchedPercent, 90);
      expect(byId['vid_near_end']!.resumePositionSeconds, isNull);

      expect(byId['vid_live']!.isLive, isTrue);
      expect(byId['vid_live']!.watchedPercent, isNull);
      expect(byId['vid_live']!.resumePositionSeconds, isNull);
    });

    test('parses classic videoRenderer with resume overlay and ownerText/shortBylineText', () {
      final data = {
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {
              'continuationItems': [
                {
                  'richItemRenderer': {
                    'content': _videoRenderer(
                      id: 'vr_1',
                      title: 'OwnerText Video',
                      channel: 'Owner Chan',
                      lengthText: '10:00',
                      percentDurationWatched: 50,
                      startTimeSeconds: 300,
                      useOwnerText: true,
                    ),
                  },
                },
                {
                  'richItemRenderer': {
                    'content': _videoRenderer(
                      id: 'vr_2',
                      title: 'Byline Video',
                      channel: 'Byline Chan',
                      lengthText: '10:00',
                      percentDurationWatched: 100,
                      startTimeSeconds: 599,
                      useOwnerText: false,
                    ),
                  },
                },
              ],
            },
          },
        ],
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse(
        data,
        limit: 10,
      );
      expect(parsed.videos, hasLength(2));
      expect(parsed.videos[0].channel, 'Owner Chan');
      expect(parsed.videos[0].watchedPercent, 50);
      expect(parsed.videos[0].resumePositionSeconds, 300);
      expect(parsed.videos[1].channel, 'Byline Chan');
      expect(parsed.videos[1].watchedPercent, 100);
      expect(parsed.videos[1].resumePositionSeconds, isNull);
    });
  });

  group('InnertubeRelatedVideosFetcher.parseNextResponse watch progress', () {
    test('extracts watchedPercent and resumePositionSeconds on lockupViewModel and compactVideoRenderer', () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  _browseLockup(
                    id: 'rel_lockup',
                    badge: '20:00',
                    startPercent: 30,
                    onTapStartTimeSeconds: 360,
                  )['richItemRenderer']['content'],
                  {
                    'compactVideoRenderer': {
                      'videoId': 'rel_compact',
                      'title': {'simpleText': 'Compact Related'},
                      'shortBylineText': {
                        'runs': [
                          {'text': 'Chan C'},
                        ],
                      },
                      'lengthText': {'simpleText': '10:00'},
                      'publishedTimeText': {'simpleText': '3 days ago'},
                      'thumbnail': {
                        'thumbnails': [
                          {'url': 'https://i.ytimg.com/vi/rel_compact/hqdefault.jpg', 'width': 480},
                        ],
                      },
                      'thumbnailOverlays': [
                        {
                          'thumbnailOverlayResumePlaybackRenderer': {
                            'percentDurationWatched': 45,
                          },
                        },
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      };

      final videos = InnertubeRelatedVideosFetcher.parseNextResponse(
        data,
        excludeVideoId: 'current',
        limit: 10,
      );
      expect(videos, hasLength(2));
      expect(videos[0].id, 'rel_lockup');
      expect(videos[0].watchedPercent, 30);
      expect(videos[0].resumePositionSeconds, 360);
      expect(videos[1].id, 'rel_compact');
      expect(videos[1].watchedPercent, 45);
      expect(videos[1].resumePositionSeconds, 270);
    });
  });

  group('InnertubeRelatedVideosFetcher.fetchRecommendations', () {
    test('returns empty list when unauthenticated', () async {
      var transportCalls = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(null),
        transportOverride: (uri, headers, body) async {
          transportCalls++;
          return (statusCode: 200, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final result = await fetcher.fetchRecommendations(limit: 10);
      expect(result, isEmpty);
      expect(transportCalls, 0);
    });

    test('paginates /browse with continuation token and deduplicates up to limit', () async {
      final bodies = <Map<String, dynamic>>[];
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async {
          expect(uri.path, '/youtubei/v1/browse');
          final reqJson = jsonDecode(body) as Map<String, dynamic>;
          bodies.add(reqJson);
          if (!reqJson.containsKey('continuation')) {
            return (
              statusCode: 200,
              body: jsonEncode({
                'contents': {
                  'twoColumnBrowseResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'selected': true,
                          'content': {
                            'richGridRenderer': {
                              'contents': [
                                _browseLockup(id: 'v1', startPercent: 20, onTapStartTimeSeconds: 100),
                                _browseLockup(id: 'v2'),
                                {
                                  'continuationItemRenderer': {
                                    'continuationEndpoint': {
                                      'continuationCommand': {'token': 'CONT_2'},
                                    },
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              }),
            );
          }
          return (
            statusCode: 200,
            body: jsonEncode({
              'onResponseReceivedActions': [
                {
                  'appendContinuationItemsAction': {
                    'continuationItems': [
                      _browseLockup(id: 'v2'), // duplicate
                      _browseLockup(id: 'v3', startPercent: 50, onTapStartTimeSeconds: 300),
                      _browseLockup(id: 'v4'),
                    ],
                  },
                },
              ],
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      final result = await fetcher.fetchRecommendations(limit: 3);
      expect(bodies, hasLength(2));
      expect(bodies[0]['browseId'], 'FEwhat_to_watch');
      expect(bodies[1]['continuation'], 'CONT_2');
      expect(result.map((v) => v.id).toList(), ['v1', 'v2', 'v3']);
      expect(result[0].resumePositionSeconds, 100);
      expect(result[2].resumePositionSeconds, 300);
    });

    test('sends Cookie and SAPISIDHASH headers and keeps page 0 when continuation fails', () async {
      final seenHeaders = <Map<String, String>>[];
      var page = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async {
          seenHeaders.add(headers);
          page++;
          if (page == 1) {
            return (
              statusCode: 200,
              body: jsonEncode({
                'contents': {
                  'twoColumnBrowseResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'selected': true,
                          'content': {
                            'richGridRenderer': {
                              'contents': [
                                _browseLockup(id: 'p0_v1', startPercent: 30, onTapStartTimeSeconds: 180),
                                {
                                  'continuationItemRenderer': {
                                    'continuationEndpoint': {
                                      'continuationCommand': {'token': 'CONT_FAIL'},
                                    },
                                  },
                                },
                              ],
                            },
                          },
                        },
                      },
                    ],
                  },
                },
              }),
            );
          }
          return (statusCode: 500, body: 'upstream error');
        },
      );
      addTearDown(fetcher.close);

      final result = await fetcher.fetchRecommendations(limit: 10);
      expect(seenHeaders.first['Cookie'], 'SID=abc');
      expect(seenHeaders.first['Authorization'], startsWith('SAPISIDHASH '));
      expect(result.map((v) => v.id).toList(), ['p0_v1']);
      expect(result.first.resumePositionSeconds, 180);
    });

    test('throws on page 0 HTTP error and stops on repeated continuation tokens', () async {
      final failingFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async => (statusCode: 503, body: 'down'),
      );
      addTearDown(failingFetcher.close);
      await expectLater(
        failingFetcher.fetchRecommendations(limit: 5),
        throwsA(isA<HttpException>()),
      );

      var calls = 0;
      final cycleFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async {
          calls++;
          return (
            statusCode: 200,
            body: jsonEncode({
              'onResponseReceivedActions': [
                {
                  'appendContinuationItemsAction': {
                    'continuationItems': [
                      _browseLockup(id: 'v_$calls'),
                      {
                        'continuationItemRenderer': {
                          'continuationEndpoint': {
                            'continuationCommand': {'token': 'SAME_TOKEN'},
                          },
                        },
                      },
                    ],
                  },
                },
              ],
            }),
          );
        },
      );
      addTearDown(cycleFetcher.close);
      final cycled = await cycleFetcher.fetchRecommendations(limit: 10);
      expect(calls, 2);
      expect(cycled.map((v) => v.id).toList(), ['v_1', 'v_2']);
    });

    test('normalizeWatchProgress handles boundary values and direct overlay format', () {
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawPercent: 0,
          rawStartSeconds: 0,
          durationSeconds: 100,
        ),
        (watchedPercent: null, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawPercent: -5,
          rawStartSeconds: -10,
          durationSeconds: 100,
        ),
        (watchedPercent: null, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawPercent: 95,
          rawStartSeconds: 90,
          durationSeconds: 100,
        ),
        (watchedPercent: 95, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawPercent: 120,
          durationSeconds: 100,
        ),
        (watchedPercent: 100, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawPercent: 40,
          durationSeconds: null,
        ),
        (watchedPercent: 40, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawStartSeconds: 75,
          durationSeconds: null,
        ),
        (watchedPercent: null, resumePositionSeconds: 75),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawStartSeconds: 95,
          durationSeconds: 100,
        ),
        (watchedPercent: null, resumePositionSeconds: null),
      );
      expect(
        InnertubeRelatedVideosFetcher.normalizeWatchProgress(
          isLive: false,
          rawStartSeconds: 3,
          durationSeconds: 5,
        ),
        (watchedPercent: null, resumePositionSeconds: null),
      );

      final directOverlay = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse({
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {
              'continuationItems': [
                {
                  'richItemRenderer': {
                    'content': {
                      'lockupViewModel': {
                        'contentId': 'direct_ov',
                        'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
                        'contentImage': {
                          'thumbnailViewModel': {
                            'overlays': [
                              {
                                'thumbnailOverlayProgressBarViewModel': {'startPercent': 33},
                              },
                            ],
                          },
                        },
                        'metadata': {
                          'lockupMetadataViewModel': {
                            'title': {'content': 'Direct Overlay'},
                          },
                        },
                      },
                    },
                  },
                },
              ],
            },
          },
        ],
      });
      expect(directOverlay.videos.single.watchedPercent, 33);
    });
  });

  group('MyouProxyServer /api/recommendations Innertube-first with yt-dlp fallback', () {
    test('returns Innertube recommendations with watch progress fields first', () async {
      final ytdlp = _StubYtDlpRunner();
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: ytdlp,
        recommendationsInnertubeFetcher: ({required int limit}) async => [
          const RecommendedVideo(
            id: 'it_1',
            title: 'Innertube Video',
            channel: 'Chan',
            thumbnailUrl: 'https://i.ytimg.com/vi/it_1/hq720.jpg',
            durationSeconds: 1000,
            durationText: '16:40',
            watchedPercent: 42,
            resumePositionSeconds: 420,
          ),
        ],
      );
      await server.start();
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/recommendations?limit=5'),
      );
      final resp = await req.close();
      final json = jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
      final videos = (json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(resp.statusCode, HttpStatus.ok);
      expect(ytdlp.recCalls, 0);
      expect(videos, hasLength(1));
      expect(videos.first['id'], 'it_1');
      expect(videos.first['watchedPercent'], 42);
      expect(videos.first['resumePositionSeconds'], 420);
    });

    test('falls back to yt-dlp when Innertube throws or returns empty', () async {
      final ytdlp = _StubYtDlpRunner()
        ..recs = [
          const RecommendedVideo(
            id: 'yt_1',
            title: 'Fallback Video',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
          ),
        ];
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: ytdlp,
        recommendationsInnertubeFetcher: ({required int limit}) async {
          throw const HttpException('boom');
        },
      );
      await server.start();
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/recommendations?limit=5'),
      );
      final resp = await req.close();
      final json = jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
      final videos = (json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(resp.statusCode, HttpStatus.ok);
      expect(ytdlp.recCalls, 1);
      expect(videos.first['id'], 'yt_1');
    });

    test('falls back to yt-dlp when Innertube returns empty list', () async {
      final ytdlp = _StubYtDlpRunner()
        ..recs = [
          const RecommendedVideo(
            id: 'yt_empty_fallback',
            title: 'Fallback Video',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
          ),
        ];
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: ytdlp,
        recommendationsInnertubeFetcher: ({required int limit}) async => const [],
      );
      await server.start();
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/recommendations?limit=5'),
      );
      final resp = await req.close();
      final json = jsonDecode(await utf8.decodeStream(resp)) as Map<String, dynamic>;
      final videos = (json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(resp.statusCode, HttpStatus.ok);
      expect(ytdlp.recCalls, 1);
      expect(videos.first['id'], 'yt_empty_fallback');
    });
  });
}
