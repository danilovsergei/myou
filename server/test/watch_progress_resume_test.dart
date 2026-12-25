import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('InnertubeParsers.parseBrowseRecommendationsResponse', () {
    test('parses lockupViewModel resume sources and skips non-video noise', () {
      final data = browseGridResponse([
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_ontap',
              title: 'OnTap Resume',
              channel: 'Chan A',
              badgeText: '28:38',
              uploaded: '11 hours ago',
              startPercent: 36,
              startTimeSeconds: 624,
            ),
          },
        },
        {'richSectionRenderer': {}},
        {
          'richItemRenderer': {
            'content': {'adSlotRenderer': {}},
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_playlist',
              title: 'Playlist',
              contentType: 'LOCKUP_CONTENT_TYPE_PLAYLIST',
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_inline',
              title: 'Inline Fallback',
              badgeText: '10:00',
              startPercent: 25,
              itemPlaybackStartTimeSeconds: 155,
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_derived',
              title: 'Derived From Percent',
              badgeText: '10:00',
              startPercent: 40,
            ),
          },
        },
        continuationItem('TOKEN_PAGE_2'),
      ]);

      final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(data, limit: 30);
      expect(parsed.continuationToken, 'TOKEN_PAGE_2');
      expect(parsed.videos.map((v) => v.id).toList(), ['vid_ontap', 'vid_inline', 'vid_derived']);
      expect(parsed.videos[0].watchedPercent, 36);
      expect(parsed.videos[0].resumePositionSeconds, 624);
      expect(parsed.videos[0].durationSeconds, 28 * 60 + 38);
      expect(parsed.videos[0].uploadDate, '11 hours ago');
      expect(parsed.videos[1].resumePositionSeconds, 155);
      expect(parsed.videos[2].resumePositionSeconds, 240);
    });

    test('clears resume position for finished, near-end, and live lockup items', () {
      final data = browseGridResponse([
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_finished',
              title: 'Finished Video',
              badgeText: '10:00',
              startPercent: 98,
              startTimeSeconds: 590,
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_near_end',
              title: 'Near End Video',
              badgeText: '10:00',
              startPercent: 90,
              startTimeSeconds: 596,
            ),
          },
        },
        {
          'richItemRenderer': {
            'content': lockupVideoItem(
              videoId: 'vid_live',
              title: 'Live Stream',
              badgeText: 'LIVE',
              badgeStyle: 'THUMBNAIL_OVERLAY_BADGE_STYLE_LIVE',
              startPercent: 50,
              startTimeSeconds: 120,
            ),
          },
        },
      ]);

      final byId = {
        for (final v in InnertubeParsers.parseBrowseRecommendationsResponse(data, limit: 30).videos)
          v.id: v,
      };
      expect(byId['vid_finished']!.resumePositionSeconds, isNull);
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
                    'content': videoRendererItem(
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
                    'content': videoRendererItem(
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

      final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(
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

  group('InnertubeParsers.parseNextResponse watch progress', () {
    test(
        'extracts watchedPercent and resumePositionSeconds on lockupViewModel and compactVideoRenderer',
        () {
      final data = {
        'contents': {
          'twoColumnWatchNextResults': {
            'secondaryResults': {
              'secondaryResults': {
                'results': [
                  lockupVideoItem(
                    videoId: 'rel_lockup',
                    title: 'Test Video',
                    badgeText: '20:00',
                    startPercent: 30,
                    startTimeSeconds: 360,
                  ),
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

      final videos = InnertubeParsers.parseNextResponse(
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

  group('InnertubeClient.fetchRecommendations', () {
    test('returns empty list when unauthenticated', () async {
      var transportCalls = 0;
      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(null),
        transport: (uri, headers, body) async {
          transportCalls++;
          return (statusCode: 200, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final result = await fetcher.browse.fetchRecommendations(limit: 10);
      expect(result, isEmpty);
      expect(transportCalls, 0);
    });

    test('paginates /browse with continuation token and deduplicates up to limit', () async {
      final bodies = <Map<String, dynamic>>[];
      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transport: (uri, headers, body) async {
          expect(uri.path, '/youtubei/v1/browse');
          final reqJson = jsonDecode(body) as Map<String, dynamic>;
          bodies.add(reqJson);
          if (!reqJson.containsKey('continuation')) {
            return (
              statusCode: 200,
              body: jsonEncode(browseGridResponse([
                {
                  'richItemRenderer': {
                    'content': lockupVideoItem(
                      videoId: 'v1',
                      title: 'V1',
                      startPercent: 20,
                      startTimeSeconds: 100,
                    ),
                  },
                },
                {
                  'richItemRenderer': {
                    'content': lockupVideoItem(videoId: 'v2', title: 'V2'),
                  },
                },
                continuationItem('CONT_2'),
              ])),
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
                          'content': lockupVideoItem(videoId: 'v2', title: 'V2'),
                        },
                      },
                      {
                        'richItemRenderer': {
                          'content': lockupVideoItem(
                            videoId: 'v3',
                            title: 'V3',
                            startPercent: 50,
                            startTimeSeconds: 300,
                          ),
                        },
                      },
                      {
                        'richItemRenderer': {
                          'content': lockupVideoItem(videoId: 'v4', title: 'V4'),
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
      addTearDown(fetcher.close);

      final result = await fetcher.browse.fetchRecommendations(limit: 3);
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
      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transport: (uri, headers, body) async {
          seenHeaders.add(headers);
          page++;
          if (page == 1) {
            return (
              statusCode: 200,
              body: jsonEncode(browseGridResponse([
                {
                  'richItemRenderer': {
                    'content': lockupVideoItem(
                      videoId: 'p0_v1',
                      title: 'P0 V1',
                      startPercent: 30,
                      startTimeSeconds: 180,
                    ),
                  },
                },
                continuationItem('CONT_FAIL'),
              ])),
            );
          }
          return (statusCode: 500, body: 'upstream error');
        },
      );
      addTearDown(fetcher.close);

      final result = await fetcher.browse.fetchRecommendations(limit: 10);
      expect(seenHeaders.first['Cookie'], 'SID=abc');
      expect(seenHeaders.first['Authorization'], startsWith('SAPISIDHASH '));
      expect(result.map((v) => v.id).toList(), ['p0_v1']);
      expect(result.first.resumePositionSeconds, 180);
    });

    test('throws on page 0 HTTP error and stops on repeated continuation tokens', () async {
      final failingFetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transport: (uri, headers, body) async => (statusCode: 503, body: 'down'),
      );
      addTearDown(failingFetcher.close);
      await expectLater(
        () => failingFetcher.browse.fetchRecommendations(limit: 5),
        throwsA(isA<HttpException>()),
      );

      var calls = 0;
      final cycleFetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=abc', sapisid: 'xyz'),
        ),
        transport: (uri, headers, body) async {
          calls++;
          return (
            statusCode: 200,
            body: jsonEncode({
              'onResponseReceivedActions': [
                {
                  'appendContinuationItemsAction': {
                    'continuationItems': [
                      {
                        'richItemRenderer': {
                          'content': lockupVideoItem(videoId: 'v_$calls', title: 'V $calls'),
                        },
                      },
                      continuationItem('SAME_TOKEN'),
                    ],
                  },
                },
              ],
            }),
          );
        },
      );
      addTearDown(cycleFetcher.close);
      final cycled = await cycleFetcher.browse.fetchRecommendations(limit: 10);
      expect(calls, 2);
      expect(cycled.map((v) => v.id).toList(), ['v_1', 'v_2']);
    });

    test('parses direct thumbnailOverlayProgressBarViewModel overlay', () {
      final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(
        browseGridResponse([
          {
            'richItemRenderer': {
              'content': lockupVideoItem(
                videoId: 'direct_ov',
                title: 'Direct Overlay',
                startPercent: 33,
              ),
            },
          },
        ]),
      );
      expect(parsed.videos.single.watchedPercent, 33);
    });
  });
}
