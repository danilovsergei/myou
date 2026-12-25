import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_browse_client.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_transport.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('InnertubeBrowseClient', () {
    test('fetchRecommendations returns empty list when unauthenticated', () async {
      final transport = InnertubeTransport(
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      final client = InnertubeBrowseClient(transport: transport);

      expect(await client.fetchRecommendations(limit: 10), isEmpty);
    });

    test('fetchRecommendations follows continuation token when page 0 adds no items', () async {
      final requests = <Map<String, dynamic>>[];
      final cookies = YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 's1');
      final transport = InnertubeTransport(
        cookieProvider: FakeCookieProvider(cookies),
        transport: (uri, headers, body) async {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          requests.add(decoded);
          if (requests.length == 1) {
            return (
              statusCode: 200,
              body: jsonEncode(browseGridResponse([
                continuationItem('page_2'),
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
                          'content': videoRendererItem(
                            id: 'vid_p2',
                            title: 'Page 2 Video',
                            channel: 'Creator',
                            lengthText: '4:10',
                            publishedTimeText: null,
                            includeThumbnail: false,
                          ),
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

      final client = InnertubeBrowseClient(transport: transport);
      final videos = await client.fetchRecommendations(limit: 5);

      expect(requests, hasLength(2));
      expect(requests.first['browseId'], 'FEwhat_to_watch');
      expect(requests.last['continuation'], 'page_2');
      expect(videos.map((v) => v.id), ['vid_p2']);
    });

    test('fetchSubscriptions returns partial items when continuation page fails', () async {
      var call = 0;
      final logs = <String>[];
      final cookies = YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 's1');
      final transport = InnertubeTransport(
        cookieProvider: FakeCookieProvider(cookies),
        logger: logs.add,
        transport: (uri, headers, body) async {
          call++;
          if (call == 2) return (statusCode: 500, body: 'transient');
          return (
            statusCode: 200,
            body: jsonEncode(browseGridResponse([
              {
                'richItemRenderer': {
                  'content': videoRendererItem(
                    id: 'sub_1',
                    title: 'Sub Video 1',
                    channel: 'Chan A',
                    lengthText: '2:00',
                    publishedTimeText: null,
                    includeThumbnail: false,
                    useOwnerText: false,
                  ),
                },
              },
              continuationItem('sub_p2'),
            ])),
          );
        },
      );

      final client = InnertubeBrowseClient(transport: transport);
      final videos = await client.fetchSubscriptions(limit: 5);

      expect(videos.map((v) => v.id), ['sub_1']);
      expect(logs.any((l) => l.contains('Continuation page 1 failed')), isTrue);
    });

    test('fetchSubscriptions refreshes cookies and retries on continuation-page auth error',
        () async {
      final cookieProvider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 's1'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 's2'),
      );
      final requests = <({String? cookie, String? continuation})>[];
      final transport = InnertubeTransport(
        cookieProvider: cookieProvider,
        transport: (uri, headers, body) async {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          final cookie = headers['Cookie'] ?? headers['cookie'];
          final continuation = decoded['continuation'] as String?;
          requests.add((cookie: cookie, continuation: continuation));
          if (continuation == 'sub_p2' && cookie == 'SID=stale') {
            return (statusCode: 401, body: 'unauthorized');
          }
          if (continuation == 'sub_p2') {
            return (
              statusCode: 200,
              body: jsonEncode({
                'onResponseReceivedActions': [
                  {
                    'appendContinuationItemsAction': {
                      'continuationItems': [
                        {
                          'richItemRenderer': {
                            'content': videoRendererItem(
                              id: 'sub_2',
                              title: 'Sub Video 2',
                              channel: 'Chan B',
                              lengthText: '3:00',
                              publishedTimeText: null,
                              includeThumbnail: false,
                              useOwnerText: false,
                            ),
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
            );
          }
          return (
            statusCode: 200,
            body: jsonEncode(browseGridResponse([
              {
                'richItemRenderer': {
                  'content': videoRendererItem(
                    id: 'sub_1',
                    title: 'Sub Video 1',
                    channel: 'Chan A',
                    lengthText: '2:00',
                    publishedTimeText: null,
                    includeThumbnail: false,
                    useOwnerText: false,
                  ),
                },
              },
              continuationItem('sub_p2'),
            ])),
          );
        },
      );

      final client = InnertubeBrowseClient(transport: transport);
      final videos = await client.fetchSubscriptions(limit: 5);

      expect(cookieProvider.refreshCalls, 1);
      expect(videos.map((v) => v.id), ['sub_1', 'sub_2']);
      expect(requests.map((r) => r.cookie), ['SID=stale', 'SID=stale', 'SID=fresh', 'SID=fresh']);
    });
  });

  group('InnertubeBrowseClient.fetchHistory pagination', () {
    Map<String, dynamic> buildHistoryPage(int page, int count, {bool hasNext = true}) {
      final items = <Map<String, dynamic>>[
        for (var i = 0; i < count; i++)
          videoRendererItem(
            id: 'p${page}_v$i',
            title: 'Video $page-$i',
            channel: 'Chan $page',
            channelId: 'UC_P$page',
            lengthText: '5:00',
            publishedTimeText: null,
            includeThumbnail: false,
          ),
        if (hasNext) continuationItem('HIST_PAGE_${page + 1}'),
      ];
      if (page == 0) {
        return browseSectionResponse([
          {
            'itemSectionRenderer': {'contents': items}
          },
        ]);
      }
      return {
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {'continuationItems': items}
          },
        ],
      };
    }

    InnertubeClient historyClient(
      Future<({int statusCode, String body})> Function(String? continuation) onPage,
    ) {
      final client = InnertubeClient(
        cookieProvider:
            FakeCookieProvider(YouTubeCookieSnapshot(cookieHeader: 'SID=1', sapisid: 'abc')),
        transport: (uri, headers, body) async {
          final payload = jsonDecode(body) as Map<String, dynamic>;
          return onPage(payload['continuation'] as String?);
        },
      );
      addTearDown(client.close);
      return client;
    }

    test('limit 1000 paginates past 4 continuation pages', () async {
      var calls = 0;
      final client = historyClient((cont) async {
        calls++;
        final page = cont == null ? 0 : int.parse(cont.split('_').last);
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(buildHistoryPage(page, 25, hasNext: page < 6)),
        );
      });

      final videos = await client.browse.fetchHistory(limit: 1000);
      expect(videos, hasLength(175));
      expect(calls, 7);
    });

    test('limit 30 stays capped at 4 continuation pages', () async {
      var calls = 0;
      final client = historyClient((cont) async {
        calls++;
        final page = cont == null ? 0 : int.parse(cont.split('_').last);
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(buildHistoryPage(page, 5, hasNext: page < 10)),
        );
      });

      final videos = await client.browse.fetchHistory(limit: 30);
      expect(videos, hasLength(25));
      expect(calls, 5);
    });

    test('marks isPartial=true when a continuation page fails', () async {
      final client = historyClient((cont) async {
        if (cont == null) {
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(buildHistoryPage(0, 5, hasNext: true)),
          );
        }
        return (statusCode: HttpStatus.internalServerError, body: '{}');
      });

      final partial = await client.browse.fetchHistoryWithStatus(limit: 1000);
      expect(partial.videos, hasLength(5));
      expect(partial.isPartial, isTrue);
    });

    test('continues past Shorts-only (zero-added) continuation page on page > 0', () async {
      final client = historyClient((cont) async {
        if (cont == null) {
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(buildHistoryPage(0, 2, hasNext: true)),
          );
        }
        if (cont == 'HIST_PAGE_1') {
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(buildHistoryPage(1, 0, hasNext: true)),
          );
        }
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(buildHistoryPage(2, 2, hasNext: false)),
        );
      });

      final result = await client.browse.fetchHistoryWithStatus(limit: 100);
      expect(result.videos.map((v) => v.id), ['p0_v0', 'p0_v1', 'p2_v0', 'p2_v1']);
      expect(result.isPartial, isFalse);
    });

    test('fetchSubscribedChannelDetailsWithStatus marks isPartial=true when truncated at limit',
        () async {
      final client = historyClient((cont) async {
        final channelGrid = {
          'gridRenderer': {
            'items': [
              {
                'gridChannelRenderer': {
                  'channelId': cont == null ? 'UC_CH_1' : 'UC_CH_2',
                  'title': {'simpleText': cont == null ? 'Chan 1' : 'Chan 2'},
                },
              },
              continuationItem('CH_PAGE_NEXT'),
            ],
          },
        };
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(browseSectionResponse([channelGrid])),
        );
      });

      final result = await client.browse.fetchSubscribedChannelDetailsWithStatus(limit: 1);
      expect(result.channels, hasLength(1));
      expect(result.isPartial, isTrue);
    });

    test(
        'fetchSubscribedChannelDetailsWithStatus marks isPartial=true on duplicate continuation token',
        () async {
      final client = historyClient((cont) async {
        final pageIndex = cont == null ? 0 : 1;
        final channelGrid = {
          'gridRenderer': {
            'items': [
              {
                'gridChannelRenderer': {
                  'channelId': 'UC_DUP_$pageIndex',
                  'title': {'simpleText': 'Chan $pageIndex'},
                },
              },
              continuationItem('LOOP_TOKEN'),
            ],
          },
        };
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(browseSectionResponse([channelGrid])),
        );
      });

      final result = await client.browse.fetchSubscribedChannelDetailsWithStatus(limit: 100);
      expect(result.channels.map((c) => c.channelId), ['UC_DUP_0', 'UC_DUP_1']);
      expect(result.isPartial, isTrue);
    });

    test(
        'fetchSubscribedChannelDetailsWithStatus marks isPartial=true when multi-page total exceeds limit without next continuation',
        () async {
      final client = historyClient((cont) async {
        final items = cont == null
            ? [
                {
                  'gridChannelRenderer': {
                    'channelId': 'UC_P0_1',
                    'title': {'simpleText': 'P0 1'},
                  },
                },
                {
                  'gridChannelRenderer': {
                    'channelId': 'UC_P0_2',
                    'title': {'simpleText': 'P0 2'},
                  },
                },
                continuationItem('PAGE_1'),
              ]
            : [
                {
                  'gridChannelRenderer': {
                    'channelId': 'UC_P1_1',
                    'title': {'simpleText': 'P1 1'},
                  },
                },
                {
                  'gridChannelRenderer': {
                    'channelId': 'UC_P1_2',
                    'title': {'simpleText': 'P1 2'},
                  },
                },
              ];
        return (
          statusCode: HttpStatus.ok,
          body: jsonEncode(browseSectionResponse([
            {
              'gridRenderer': {'items': items}
            },
          ])),
        );
      });

      final result = await client.browse.fetchSubscribedChannelDetailsWithStatus(limit: 3);
      expect(result.channels.map((c) => c.channelId), ['UC_P0_1', 'UC_P0_2', 'UC_P1_1']);
      expect(result.isPartial, isTrue);
    });
  });
}
