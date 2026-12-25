import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('Innertube browse parsers', () {
    test(
        'parseBrowseRecommendationsResponse skips Shorts/richSectionRenderer and preserves watch progress',
        () {
      final data = browseGridResponse(
        [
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
              'content': lockupVideoItem(
                videoId: 'sub1',
                title: 'Sub Video 1',
                channel: 'Sub Chan',
                duration: '10:00',
                startPercent: 25,
                startTimeSeconds: 150,
              ),
            },
          },
        ],
        continuationToken: 'SUB_CONT_1',
      );

      final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(data, limit: 20);
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.first.id, 'sub1');
      expect(parsed.videos.first.watchedPercent, 25);
      expect(parsed.videos.first.resumePositionSeconds, 150);
      expect(parsed.continuationToken, 'SUB_CONT_1');
    });

    test(
        'parseBrowseHistoryResponse excludes reelShelfRenderer/shorts, deduplicates preserving order, extracts continuation',
        () {
      final data = browseSectionResponse([
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'reelShelfRenderer': {'items': []}
              },
              {
                'shortsLockupViewModel': {'entityId': 'sh1'}
              },
              lockupVideoItem(
                videoId: 'hist1',
                title: 'First Watched',
                duration: '12:34',
                startPercent: 50,
              ),
              lockupVideoItem(
                videoId: 'hist1',
                title: 'Duplicate Watched',
              ),
              videoRendererItem(
                id: 'hist2',
                title: 'Second Watched',
                channel: 'Chan Two',
                lengthText: '5:00',
                publishedTimeText: null,
                includeThumbnail: false,
              ),
              continuationItem('HIST_CONT_1'),
            ],
          },
        },
      ]);

      final parsed = InnertubeParsers.parseBrowseHistoryResponse(data, limit: 20);
      expect(parsed.videos.map((v) => v.id).toList(), ['hist1', 'hist2']);
      expect(parsed.videos.first.watchedPercent, 50);
      expect(parsed.videos.first.resumePositionSeconds, 377);
      expect(parsed.continuationToken, 'HIST_CONT_1');
    });

    test('parseBrowsePlaylistsResponse parses PlaylistSummary and strips boilerplate rows', () {
      final data = browseGridResponse([
        {
          'richItemRenderer': {
            'content': lockupPlaylistItem(
              playlistId: 'WL',
              title: 'Watch later',
              countText: '58 videos',
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupPlaylistItem(
              playlistId: 'PL123abc',
              title: 'My Favorites',
              countText: '12 videos',
              metadataRows: [
                {
                  'metadataParts': [
                    {
                      'text': {'content': 'Public'}
                    },
                    {
                      'text': {'content': 'Playlist'}
                    },
                  ],
                },
                {
                  'metadataParts': [
                    {
                      'text': {'content': 'View full playlist'}
                    },
                  ],
                },
              ],
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(videoId: 'notPlaylist', title: 'Skip Me'),
          },
        },
        continuationItem('PL_CONT_1'),
      ]);

      final parsed = InnertubeParsers.parseBrowsePlaylistsResponse(data, limit: 30);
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

    test('parseBrowsePlaylistVideosResponse extracts header, video metadata, and continuation', () {
      final data = browseSectionResponse([
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'playlistVideoListRenderer': {
                  'contents': [
                    playlistVideoItem(
                      videoId: 'pv1',
                      title: 'Playlist Video 1',
                      channel: 'Creator 1',
                      channelId: 'UC_C1',
                      lengthText: '9:56',
                      views: '304K views',
                      uploaded: '3 weeks ago',
                      includeThumbnail: true,
                    ),
                    continuationItem('PV_CONT_1'),
                  ],
                },
              },
            ],
          },
        },
      ], header: {
        'playlistHeaderRenderer': {
          'title': {'simpleText': 'Watch later'},
          'numVideosText': {
            'runs': [
              {'text': '2 videos'}
            ]
          },
        },
      });

      final parsed = InnertubeParsers.parseBrowsePlaylistVideosResponse(data, limit: 20);
      expect(parsed.title, 'Watch later');
      expect(parsed.subtitle, '2 videos');
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.single.id, 'pv1');
      expect(parsed.videos.single.channelId, 'UC_C1');
      expect(parsed.videos.single.durationSeconds, 596);
      expect(parsed.videos.single.uploadDate, '3 weeks ago');
      expect(parsed.continuationToken, 'PV_CONT_1');
    });

    test('parseBrowsePlaylistVideosResponse uses lengthSeconds fallback and skips deleted items',
        () {
      final data = browseSectionResponse([
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'playlistVideoListRenderer': {
                  'contents': [
                    playlistVideoItem(
                      videoId: 'pv2',
                      title: 'Fallback Length',
                      channel: 'Creator 2',
                      lengthSeconds: '125',
                    ),
                    playlistVideoItem(videoId: '', title: 'Deleted video'),
                  ],
                },
              },
            ],
          },
        },
      ]);

      final parsed = InnertubeParsers.parseBrowsePlaylistVideosResponse(data, limit: 20);
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.single.id, 'pv2');
      expect(parsed.videos.single.durationSeconds, 125);
      expect(parsed.videos.single.durationText, '2:05');
    });

    test('parseBrowseHistoryResponse unwraps itemSectionRenderer inside onResponseReceivedActions',
        () {
      final data = {
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {
              'continuationItems': [
                {
                  'itemSectionRenderer': {
                    'contents': [
                      {
                        'reelShelfRenderer': {'items': []}
                      },
                      lockupVideoItem(videoId: 'hist_p2', title: 'Page 2 History Video'),
                    ],
                  },
                },
                continuationItem('HIST_CONT_2'),
              ],
            },
          },
        ],
      };

      final parsed = InnertubeParsers.parseBrowseHistoryResponse(data, limit: 20);
      expect(parsed.videos.map((v) => v.id).toList(), ['hist_p2']);
      expect(parsed.continuationToken, 'HIST_CONT_2');
    });

    test('parseBrowsePlaylistVideosResponse parses pageHeaderRenderer and falls back to pageTitle',
        () {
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
                          {
                            'text': {'content': '14 videos'}
                          },
                          {
                            'text': {'content': 'Updated yesterday'}
                          },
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

      final parsed1 = InnertubeParsers.parseBrowsePlaylistVideosResponse(dataWithDynamicTitle);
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

      final parsed2 = InnertubeParsers.parseBrowsePlaylistVideosResponse(dataWithEmptyDynamic);
      expect(parsed2.title, 'Fallback Title');
    });

    test('excludes standalone videoRenderer Shorts with reelWatchEndpoint from browse feeds', () {
      final shortVr = {
        'videoRenderer': {
          'videoId': 'short_vr',
          'title': {
            'runs': [
              {'text': 'Standalone Short'},
            ],
          },
          'ownerText': {
            'runs': [
              {'text': 'Chan'},
            ],
          },
          'lengthText': {'simpleText': '0:45'},
          'navigationEndpoint': {
            'reelWatchEndpoint': {'videoId': 'short_vr'},
          },
        },
      };
      final regularVr = {
        'videoRenderer': {
          'videoId': 'regular_vr',
          'title': {
            'runs': [
              {'text': 'Regular Video'},
            ],
          },
          'ownerText': {
            'runs': [
              {'text': 'Chan'},
            ],
          },
          'lengthText': {'simpleText': '8:10'},
          'navigationEndpoint': {
            'watchEndpoint': {'videoId': 'regular_vr'},
          },
        },
      };

      final recParsed = InnertubeParsers.parseBrowseRecommendationsResponse(
        browseGridResponse(
          [
            {
              'richItemRenderer': {'content': shortVr}
            },
            {
              'richItemRenderer': {'content': regularVr}
            },
          ],
          loggedIn: '1',
        ),
      );
      expect(recParsed.videos.map((v) => v.id).toList(), ['regular_vr']);

      final histParsed = InnertubeParsers.parseBrowseHistoryResponse(
        browseSectionResponse(
          [
            {
              'itemSectionRenderer': {
                'contents': [shortVr, regularVr],
              },
            },
          ],
          loggedIn: '1',
        ),
      );
      expect(histParsed.videos.map((v) => v.id).toList(), ['regular_vr']);
    });
  });
}
