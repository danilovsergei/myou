import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/watch_progress_reporter.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeCookieProvider implements YouTubeCookieProvider {
  final YouTubeCookieSnapshot? snapshot;
  _FakeCookieProvider(this.snapshot);

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async => snapshot;
}

class _DummyYtDlpRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => throw UnimplementedError();
}

class _FakeWatchSessionExtractor implements WatchSessionExtractor {
  @override
  Future<YouTubeWatchSession?> extractWatchSession(String videoId) async => YouTubeWatchSession(
        videoId: videoId,
        playbackUrl: 'https://www.youtube.com/api/stats/playback?docid=$videoId&ver=2',
        watchtimeUrl: 'https://www.youtube.com/api/stats/watchtime?docid=$videoId&ver=2',
        cookieHeader: 'SAPISID=abc',
        userAgent: 'Mozilla/5.0',
        cpn: 'cpn1234567890123',
        lengthSec: 60,
      );
}

Map<String, dynamic> _lockupVideoItem({
  required String videoId,
  required String title,
  String channel = 'Channel',
  String channelId = 'UC123',
  String duration = '12:34',
  String uploaded = '2 hours ago',
  int? startPercent,
  int? startTimeSeconds,
}) {
  return {
    'lockupViewModel': {
      'contentId': videoId,
      'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
      'contentImage': {
        'thumbnailViewModel': {
          'image': {
            'sources': [
              {'url': 'https://i.ytimg.com/vi/$videoId/hq720.jpg', 'width': 720, 'height': 404},
            ],
          },
          'overlays': [
            {
              'thumbnailBottomOverlayViewModel': {
                if (startPercent != null)
                  'progressBar': {
                    'thumbnailOverlayProgressBarViewModel': {'startPercent': startPercent},
                  },
                'badges': [
                  {
                    'thumbnailBadgeViewModel': {'text': duration},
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
                    {'text': {'content': '10K views'}},
                    {'text': {'content': uploaded}},
                  ],
                },
              ],
            },
          },
        },
      },
      if (startTimeSeconds != null)
        'rendererContext': {
          'commandContext': {
            'onTap': {
              'innertubeCommand': {
                'watchEndpoint': {'startTimeSeconds': startTimeSeconds},
              },
            },
          },
        },
    },
  };
}

Map<String, dynamic> _lockupPlaylistItem({
  required String playlistId,
  required String title,
  String countText = '12 videos',
  List<Map<String, dynamic>>? metadataRows,
  String thumbUrl = 'https://i.ytimg.com/vi/p1/hqdefault.jpg',
}) {
  return {
    'lockupViewModel': {
      'contentId': playlistId,
      'contentType': 'LOCKUP_CONTENT_TYPE_PLAYLIST',
      'contentImage': {
        'collectionThumbnailViewModel': {
          'primaryThumbnail': {
            'thumbnailViewModel': {
              'image': {
                'sources': [
                  {'url': thumbUrl, 'width': 480, 'height': 270},
                ],
              },
              'overlays': [
                {
                  'thumbnailOverlayBadgeViewModel': {
                    'thumbnailBadges': [
                      {
                        'thumbnailBadgeViewModel': {'text': countText},
                      },
                    ],
                  },
                },
              ],
            },
          },
        },
      },
      'metadata': {
        'lockupMetadataViewModel': {
          'title': {'content': title},
          'metadata': {
            'contentMetadataViewModel': {
              'metadataRows': metadataRows ??
                  [
                    {
                      'metadataParts': [
                        {'text': {'content': 'Private'}},
                        {'text': {'content': 'Playlist'}},
                      ],
                    },
                    {
                      'metadataParts': [
                        {'text': {'content': 'Updated today'}},
                      ],
                    },
                    {
                      'metadataParts': [
                        {'text': {'content': 'View full playlist'}},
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

Future<Map<String, dynamic>> _getJson(Uri uri) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri);
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    return {'status': resp.statusCode, 'body': jsonDecode(body)};
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('Innertube browse parsers', () {
    test('parseBrowseSubscriptionsResponse skips Shorts/richSectionRenderer and preserves watch progress', () {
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
                        {
                          'richSectionRenderer': {
                            'content': {
                              'richShelfRenderer': {
                                'title': {'simpleText': 'Shorts'},
                                'contents': [
                                  {
                                    'richItemRenderer': {
                                      'content': {
                                        'shortsLockupViewModel': {'entityId': 'short1'},
                                      },
                                    },
                                  },
                                ],
                              },
                            },
                          },
                        },
                        {
                          'richItemRenderer': {
                            'content': {
                              'shortsLockupViewModel': {'entityId': 'short2'},
                            },
                          },
                        },
                        {
                          'richItemRenderer': {
                            'content': _lockupVideoItem(
                              videoId: 'sub1',
                              title: 'Sub Video 1',
                              channel: 'Sub Chan',
                              duration: '10:00',
                              startPercent: 25,
                              startTimeSeconds: 150,
                            ),
                          },
                        },
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'SUB_CONT_1'},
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

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse(data, limit: 20);
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.first.id, 'sub1');
      expect(parsed.videos.first.watchedPercent, 25);
      expect(parsed.videos.first.resumePositionSeconds, 150);
      expect(parsed.continuationToken, 'SUB_CONT_1');
    });

    test('parseBrowseHistoryResponse excludes reelShelfRenderer/shorts, deduplicates preserving order, extracts continuation', () {
      final data = {
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'selected': true,
                  'content': {
                    'sectionListRenderer': {
                      'contents': [
                        {
                          'itemSectionRenderer': {
                            'contents': [
                              {'reelShelfRenderer': {'items': []}},
                              {'shortsLockupViewModel': {'entityId': 'sh1'}},
                              _lockupVideoItem(
                                videoId: 'hist1',
                                title: 'First Watched',
                                startPercent: 50,
                              ),
                              _lockupVideoItem(
                                videoId: 'hist1',
                                title: 'Duplicate Watched',
                              ),
                              {
                                'videoRenderer': {
                                  'videoId': 'hist2',
                                  'title': {'runs': [{'text': 'Second Watched'}]},
                                  'ownerText': {'runs': [{'text': 'Chan Two'}]},
                                  'lengthText': {'simpleText': '5:00'},
                                },
                              },
                              {
                                'continuationItemRenderer': {
                                  'continuationEndpoint': {
                                    'continuationCommand': {'token': 'HIST_CONT_1'},
                                  },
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
            ],
          },
        },
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseHistoryResponse(data, limit: 20);
      expect(parsed.videos.map((v) => v.id).toList(), ['hist1', 'hist2']);
      expect(parsed.videos.first.watchedPercent, 50);
      expect(parsed.videos.first.resumePositionSeconds, 377);
      expect(parsed.continuationToken, 'HIST_CONT_1');
    });

    test('parseBrowsePlaylistsResponse parses PlaylistSummary and strips boilerplate rows', () {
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
                        {
                          'richItemRenderer': {
                            'content': _lockupPlaylistItem(
                              playlistId: 'WL',
                              title: 'Watch later',
                              countText: '58 videos',
                            ),
                          },
                        },
                        {
                          'richItemRenderer': {
                            'content': _lockupPlaylistItem(
                              playlistId: 'PL123abc',
                              title: 'My Favorites',
                              countText: '12 videos',
                              metadataRows: [
                                {
                                  'metadataParts': [
                                    {'text': {'content': 'Public'}},
                                    {'text': {'content': 'Playlist'}},
                                  ],
                                },
                                {
                                  'metadataParts': [
                                    {'text': {'content': 'View full playlist'}},
                                  ],
                                },
                              ],
                            ),
                          },
                        },
                        {
                          'richItemRenderer': {
                            'content': _lockupVideoItem(videoId: 'notPlaylist', title: 'Skip Me'),
                          },
                        },
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'PL_CONT_1'},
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

      final parsed = InnertubeRelatedVideosFetcher.parseBrowsePlaylistsResponse(data, limit: 30);
      expect(parsed.playlists, hasLength(2));
      expect(parsed.playlists[0].id, 'WL');
      expect(parsed.playlists[0].title, 'Watch later');
      expect(parsed.playlists[0].videoCountText, '58 videos');
      expect(parsed.playlists[0].subtitle, 'Private • Updated today');
      expect(parsed.playlists[0].thumbnailUrl, 'https://i.ytimg.com/vi/p1/hqdefault.jpg');
      expect(parsed.playlists[1].id, 'PL123abc');
      expect(parsed.playlists[1].subtitle, 'Public');
      expect(parsed.continuationToken, 'PL_CONT_1');
    });

    test('parseBrowsePlaylistVideosResponse extracts header, videos, fallbacks, and skips unplayable entries', () {
      final data = {
        'header': {
          'playlistHeaderRenderer': {
            'title': {'simpleText': 'Watch later'},
            'numVideosText': {'runs': [{'text': '2 videos'}]},
          },
        },
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'selected': true,
                  'content': {
                    'sectionListRenderer': {
                      'contents': [
                        {
                          'itemSectionRenderer': {
                            'contents': [
                              {
                                'playlistVideoListRenderer': {
                                  'contents': [
                                    {
                                      'playlistVideoRenderer': {
                                        'videoId': 'pv1',
                                        'title': {'runs': [{'text': 'Playlist Video 1'}]},
                                        'shortBylineText': {
                                          'runs': [
                                            {
                                              'text': 'Creator 1',
                                              'navigationEndpoint': {
                                                'browseEndpoint': {'browseId': 'UC_C1'},
                                              },
                                            },
                                          ],
                                        },
                                        'lengthText': {'simpleText': '9:56'},
                                        'videoInfo': {
                                          'runs': [
                                            {'text': '304K views'},
                                            {'text': ' • '},
                                            {'text': '3 weeks ago'},
                                          ],
                                        },
                                        'thumbnail': {
                                          'thumbnails': [
                                            {'url': 'https://i.ytimg.com/vi/pv1/hqdefault.jpg', 'width': 480},
                                          ],
                                        },
                                      },
                                    },
                                    {
                                      'playlistVideoRenderer': {
                                        'videoId': 'pv2',
                                        'title': {'runs': [{'text': 'Fallback Length'}]},
                                        'shortBylineText': {'runs': [{'text': 'Creator 2'}]},
                                        'lengthSeconds': '125',
                                      },
                                    },
                                    {
                                      'playlistVideoRenderer': {
                                        'videoId': '',
                                        'title': {'runs': [{'text': 'Deleted video'}]},
                                      },
                                    },
                                    {
                                      'continuationItemRenderer': {
                                        'continuationEndpoint': {
                                          'continuationCommand': {'token': 'PV_CONT_1'},
                                        },
                                      },
                                    },
                                  ],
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
            ],
          },
        },
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowsePlaylistVideosResponse(
        data,
        limit: 20,
      );
      expect(parsed.title, 'Watch later');
      expect(parsed.subtitle, '2 videos');
      expect(parsed.videos, hasLength(2));
      expect(parsed.videos[0].id, 'pv1');
      expect(parsed.videos[0].channelId, 'UC_C1');
      expect(parsed.videos[0].durationSeconds, 596);
      expect(parsed.videos[0].uploadDate, '3 weeks ago');
      expect(parsed.videos[1].id, 'pv2');
      expect(parsed.videos[1].durationSeconds, 125);
      expect(parsed.videos[1].durationText, '2:05');
      expect(parsed.continuationToken, 'PV_CONT_1');
    });

    test('parseBrowseHistoryResponse unwraps itemSectionRenderer inside onResponseReceivedActions', () {
      final data = {
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {
              'continuationItems': [
                {
                  'itemSectionRenderer': {
                    'contents': [
                      {'reelShelfRenderer': {'items': []}},
                      _lockupVideoItem(videoId: 'hist_p2', title: 'Page 2 History Video'),
                    ],
                  },
                },
                {
                  'continuationItemRenderer': {
                    'continuationEndpoint': {
                      'continuationCommand': {'token': 'HIST_CONT_2'},
                    },
                  },
                },
              ],
            },
          },
        ],
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseHistoryResponse(data, limit: 20);
      expect(parsed.videos.map((v) => v.id).toList(), ['hist_p2']);
      expect(parsed.continuationToken, 'HIST_CONT_2');
    });

    test('parseBrowsePlaylistVideosResponse parses pageHeaderRenderer and falls back to pageTitle', () {
      final dataWithDynamicTitle = {
        'header': {
          'pageHeaderRenderer': {
            'pageTitle': 'Fallback Title',
            'content': {
              'pageHeaderViewModel': {
                'title': {
                  'dynamicTextViewModel': {
                    'text': {'content': 'Dynamic Playlist Title'},
                  },
                },
                'metadata': {
                  'contentMetadataViewModel': {
                    'metadataRows': [
                      {
                        'metadataParts': [
                          {'text': {'content': '14 videos'}},
                          {'text': {'content': 'Updated yesterday'}},
                        ],
                      },
                    ],
                  },
                },
              },
            },
          },
        },
        'contents': {},
      };

      final parsed1 = InnertubeRelatedVideosFetcher.parseBrowsePlaylistVideosResponse(dataWithDynamicTitle);
      expect(parsed1.title, 'Dynamic Playlist Title');
      expect(parsed1.subtitle, '14 videos • Updated yesterday');

      final dataWithEmptyDynamic = {
        'header': {
          'pageHeaderRenderer': {
            'pageTitle': 'Fallback Title',
            'content': {
              'pageHeaderViewModel': {
                'title': {
                  'dynamicTextViewModel': {
                    'text': {'content': ''},
                  },
                },
              },
            },
          },
        },
        'contents': {},
      };

      final parsed2 = InnertubeRelatedVideosFetcher.parseBrowsePlaylistVideosResponse(dataWithEmptyDynamic);
      expect(parsed2.title, 'Fallback Title');
    });
  });

  group('InnertubeRelatedVideosFetcher browse methods', () {
    test('continues past a Shorts-only page 0 when a valid continuation token is returned', () async {
      var page = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SAPISID=xyz', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async {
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
                                {
                                  'richItemRenderer': {
                                    'content': {'shortsLockupViewModel': {'entityId': 'sh0'}},
                                  },
                                },
                                {
                                  'continuationItemRenderer': {
                                    'continuationEndpoint': {
                                      'continuationCommand': {'token': 'SUB_PAGE_2'},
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
                      {
                        'richItemRenderer': {
                          'content': _lockupVideoItem(videoId: 'real_sub', title: 'Real Sub'),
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

      final items = await fetcher.fetchSubscriptions(limit: 5);
      expect(items.map((v) => v.id).toList(), ['real_sub']);
      expect(page, 2);
    });
    test('throw StateError when cookies are unavailable', () async {
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(null),
      );
      await expectLater(fetcher.fetchSubscriptions(limit: 5), throwsStateError);
      await expectLater(fetcher.fetchHistory(limit: 5), throwsStateError);
      await expectLater(fetcher.fetchPlaylists(limit: 5), throwsStateError);
      await expectLater(fetcher.fetchPlaylistVideos('WL', limit: 5), throwsStateError);
    });

    test('paginates continuation, prefixes VL once, and returns page-0 results if continuation fails', () async {
      final requestedBrowseIds = <String>[];
      var callCount = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SAPISID=xyz', sapisid: 'xyz'),
        ),
        transportOverride: (uri, headers, body) async {
          callCount++;
          final payload = jsonDecode(body) as Map<String, dynamic>;
          if (payload.containsKey('browseId')) {
            requestedBrowseIds.add(payload['browseId'] as String);
            return (
              statusCode: 200,
              body: jsonEncode({
                'header': {'playlistHeaderRenderer': {'title': {'simpleText': 'WL'}}},
                'contents': {
                  'twoColumnBrowseResultsRenderer': {
                    'tabs': [
                      {
                        'tabRenderer': {
                          'selected': true,
                          'content': {
                            'sectionListRenderer': {
                              'contents': [
                                {
                                  'itemSectionRenderer': {
                                    'contents': [
                                      {
                                        'playlistVideoListRenderer': {
                                          'contents': [
                                            {
                                              'playlistVideoRenderer': {
                                                'videoId': 'v1',
                                                'title': {'runs': [{'text': 'One'}]},
                                                'lengthText': {'simpleText': '1:00'},
                                              },
                                            },
                                            {
                                              'continuationItemRenderer': {
                                                'continuationEndpoint': {
                                                  'continuationCommand': {'token': 'NEXT'},
                                                },
                                              },
                                            },
                                          ],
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
                    ],
                  },
                },
              }),
            );
          }
          return (statusCode: 500, body: 'boom');
        },
      );

      final res = await fetcher.fetchPlaylistVideos('WL', limit: 5);
      expect(requestedBrowseIds, ['VLWL']);
      expect(callCount, 2);
      expect(res.videos.map((v) => v.id).toList(), ['v1']);

      await fetcher.fetchPlaylistVideos('VLPLabc', limit: 5);
      expect(requestedBrowseIds.last, 'VLPLabc');
    });
  });

  group('MyouProxyServer browse endpoints', () {
    test('serves /api/subscriptions, /api/history (invalidated on watch-progress), /api/playlists, and /api/playlists/<id>/videos', () async {
      var subCalls = 0;
      var histCalls = 0;
      var plCalls = 0;
      var pvCalls = 0;

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
        watchSessionExtractorOverride: _FakeWatchSessionExtractor(),
        watchPingTransportOverride: (uri, headers) async => 204,
        subscriptionsFetcher: ({required int limit}) async {
          subCalls++;
          return [
            const RecommendedVideo(
              id: 's1',
              title: 'Sub One',
              channel: 'C',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ];
        },
        historyFetcher: ({required int limit}) async {
          histCalls++;
          return [
            const RecommendedVideo(
              id: 'hist1',
              title: 'Hist One',
              channel: 'C',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ];
        },
        playlistsFetcher: ({required int limit}) async {
          plCalls++;
          return [
            const PlaylistSummary(
              id: 'WL',
              title: 'Watch later',
              subtitle: 'Private',
              thumbnailUrl: '',
              videoCountText: '1 video',
            ),
          ];
        },
        playlistVideosFetcher: (playlistId, {required int limit}) async {
          pvCalls++;
          return PlaylistVideosData(
            playlistId: playlistId,
            title: 'Watch later',
            subtitle: '1 video',
            videos: const [
              RecommendedVideo(
                id: 'p1',
                title: 'PL Video',
                channel: 'C',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ],
          );
        },
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // Subscriptions caching + refresh=1
      final sub1 = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      final sub2 = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      final sub3 = await _getJson(Uri.parse('$base/api/subscriptions?limit=10&refresh=1'));
      expect(sub1['status'], 200);
      expect((sub1['body']['videos'] as List).first['id'], 's1');
      expect(sub2['body']['cached'], isTrue);
      expect(sub3['body']['cached'], isFalse);
      expect(subCalls, 2);

      // History caching + watch-progress invalidation
      final hist1 = await _getJson(Uri.parse('$base/api/history?limit=10'));
      final hist2 = await _getJson(Uri.parse('$base/api/history?limit=10'));
      expect(hist1['status'], 200);
      expect(hist2['body']['cached'], isTrue);
      expect(histCalls, 1);

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse('$base/api/watch-progress/hist1'));
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode({
          'sessionId': 'sess_1234',
          'event': 'pause',
          'st': 0,
          'et': 10,
          'positionSec': 10,
          'durationSec': 60,
        }));
        final resp = await req.close();
        expect(resp.statusCode, 202);
        await utf8.decodeStream(resp);
      } finally {
        client.close(force: true);
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final hist3 = await _getJson(Uri.parse('$base/api/history?limit=10'));
      expect(hist3['body']['cached'], isFalse);
      expect(histCalls, 2);

      // Playlists caching
      final pl1 = await _getJson(Uri.parse('$base/api/playlists?limit=20'));
      final pl2 = await _getJson(Uri.parse('$base/api/playlists?limit=20'));
      expect(pl1['status'], 200);
      expect((pl1['body']['playlists'] as List).first['id'], 'WL');
      expect(pl2['body']['cached'], isTrue);
      expect(plCalls, 1);

      // Playlist videos + invalid ID rejection
      final pv1 = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=20'));
      final pv2 = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=20'));
      expect(pv1['status'], 200);
      expect(pv1['body']['playlistId'], 'WL');
      expect((pv1['body']['videos'] as List).first['id'], 'p1');
      expect(pv2['status'], 200);
      expect(pvCalls, 1);

      final bad = await _getJson(Uri.parse('$base/api/playlists/bad%20id!/videos'));
      expect(bad['status'], 400);
      expect((await _getJson(Uri.parse('$base/api/playlists/VL/videos')))['status'], 400);
      expect((await _getJson(Uri.parse('$base/api/playlists/%ZZ/videos')))['status'], 400);
      expect((await _getJson(Uri.parse('$base/api/playlists/WL/other')))['status'], 404);
    });

    test('refresh=1 bypasses stale in-flight request and watch-progress invalidates in-flight playlist videos', () async {
      var histFetchNum = 0;
      var pvFetchNum = 0;
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
        watchSessionExtractorOverride: _FakeWatchSessionExtractor(),
        watchPingTransportOverride: (uri, headers) async => 204,
        historyFetcher: ({required int limit}) async {
          final n = ++histFetchNum;
          if (n == 1) {
            await Future<void>.delayed(const Duration(milliseconds: 80));
            return const [
              RecommendedVideo(
                id: 'old_h',
                title: 'Old',
                channel: 'C',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ];
          }
          return const [
            RecommendedVideo(
              id: 'new_h',
              title: 'New',
              channel: 'C',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ];
        },
        playlistVideosFetcher: (playlistId, {required int limit}) async {
          final n = ++pvFetchNum;
          return PlaylistVideosData(
            playlistId: playlistId,
            title: 'WL',
            videos: [
              RecommendedVideo(
                id: n == 1 ? 'pv_old' : 'pv_new',
                title: 'PV',
                channel: 'C',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ],
          );
        },
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // Start slow history request, then force refresh=1 while it's in flight.
      final f1 = _getJson(Uri.parse('$base/api/history?limit=10'));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final f2 = await _getJson(Uri.parse('$base/api/history?limit=10&refresh=1'));
      expect((f2['body']['videos'] as List).first['id'], 'new_h');
      await f1;
      final cachedHist = await _getJson(Uri.parse('$base/api/history?limit=10'));
      expect((cachedHist['body']['videos'] as List).first['id'], 'new_h');
      expect(cachedHist['body']['cached'], isTrue);

      // Prime playlist videos cache, report watch-progress, verify invalidation.
      final pv1 = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      expect((pv1['body']['videos'] as List).first['id'], 'pv_old');

      final client = HttpClient();
      try {
        final req = await client.postUrl(Uri.parse('$base/api/watch-progress/pv_old'));
        req.headers.contentType = ContentType.json;
        req.write(jsonEncode({
          'sessionId': 'sess_pv',
          'event': 'pause',
          'st': 0,
          'et': 10,
          'positionSec': 10,
          'durationSec': 60,
        }));
        final resp = await req.close();
        expect(resp.statusCode, 202);
        await utf8.decodeStream(resp);
      } finally {
        client.close(force: true);
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));

      final pv2 = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      expect((pv2['body']['videos'] as List).first['id'], 'pv_new');
    });

    test('returns 503 when a browse fetcher throws StateError', () async {
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
        subscriptionsFetcher: ({required int limit}) async =>
            throw StateError('Subscriptions requires authenticated YouTube cookies'),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final res = await _getJson(Uri.parse('$base/api/subscriptions'));
      expect(res['status'], 503);
      expect(res['body']['error'], contains('cookies'));
    });

    test('returns 503 when browse fetchers are unavailable', () async {
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      expect((await _getJson(Uri.parse('$base/api/subscriptions')))['status'], 503);
      expect((await _getJson(Uri.parse('$base/api/history')))['status'], 503);
      expect((await _getJson(Uri.parse('$base/api/playlists')))['status'], 503);
      expect((await _getJson(Uri.parse('$base/api/playlists/WL/videos')))['status'], 503);
    });
  });
}
