import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

Map<String, dynamic> _lockupMenuItem({
  required String title,
  required String imageName,
  String? feedbackToken,
}) {
  return {
    'listItemViewModel': {
      'title': {'content': title},
      'leadingImage': {
        'sources': [
          {
            'clientResource': {'imageName': imageName},
          },
        ],
      },
      if (feedbackToken != null)
        'rendererContext': {
          'commandContext': {
            'onTap': {
              'innertubeCommand': {
                'commandMetadata': {
                  'webCommandMetadata': {'apiUrl': '/youtubei/v1/feedback'},
                },
                'feedbackEndpoint': {
                  'feedbackToken': feedbackToken,
                  'uiActions': {'hideEnclosingContainer': true},
                },
              },
            },
          },
        },
    },
  };
}

Map<String, dynamic> _videoRendererItem({
  required String videoId,
  required String title,
  String channel = 'Legacy Channel',
  String channelId = 'UClegacy123',
  String? notInterestedToken,
  String? dontRecommendToken,
}) {
  return {
    'richItemRenderer': {
      'content': {
        'videoRenderer': {
          'videoId': videoId,
          'title': {'simpleText': title},
          'ownerText': {
            'runs': [
              {
                'text': channel,
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': channelId},
                },
              },
            ],
          },
          'lengthText': {'simpleText': '5:00'},
          'thumbnail': {
            'thumbnails': [
              {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg', 'width': 480},
            ],
          },
          'menu': {
            'menuRenderer': {
              'items': [
                if (notInterestedToken != null)
                  {
                    'menuServiceItemRenderer': {
                      'text': {'simpleText': 'Not interested'},
                      'icon': {'iconType': 'NOT_INTERESTED'},
                      'serviceEndpoint': {
                        'feedbackEndpoint': {'feedbackToken': notInterestedToken},
                      },
                    },
                  },
                if (dontRecommendToken != null)
                  {
                    'menuServiceItemRenderer': {
                      'text': {
                        'runs': [
                          {'text': "Don't recommend channel"},
                        ],
                      },
                      'icon': {'iconType': 'REMOVE_CIRCLE_OUTLINE'},
                      'serviceEndpoint': {
                        'feedbackEndpoint': {'feedbackToken': dontRecommendToken},
                      },
                    },
                  },
              ],
            },
          },
        },
      },
    },
  };
}

Map<String, dynamic> _feedbackItem({
  required String videoId,
  required String title,
  String channel = 'Test Channel',
  String channelId = 'UCtest123',
  List<Map<String, dynamic>>? menuItems,
}) =>
    {
      'richItemRenderer': {
        'content': lockupVideoItem(
          videoId: videoId,
          title: title,
          channel: channel,
          channelId: channelId,
          includeBadge: false,
          views: null,
          uploaded: null,
          menuItems: menuItems,
        ),
      },
    };

void main() {
  group('parseBrowseRecommendationsWithFeedback', () {
    test('extracts lockupViewModel HIDE and REMOVE feedback tokens and flags', () {
      final data = browseGridResponse([
        _feedbackItem(
          videoId: 'vidA',
          title: 'Video A',
          menuItems: [
            _lockupMenuItem(title: 'Share', imageName: 'SHARE'),
            _lockupMenuItem(
              title: 'Not interested',
              imageName: 'HIDE',
              feedbackToken: 'tok_hide_a',
            ),
            _lockupMenuItem(
              title: "Don't recommend channel",
              imageName: 'REMOVE',
              feedbackToken: 'tok_remove_a',
            ),
          ],
        ),
      ]);

      final parsed = InnertubeParsers.parseBrowseRecommendationsWithFeedback(data);
      expect(parsed.videos, hasLength(1));
      final v = parsed.videos.first;
      expect(v.id, 'vidA');
      expect(v.canMarkNotInterested, isTrue);
      expect(v.canDontRecommendChannel, isTrue);
      expect(v.toJson()['canMarkNotInterested'], isTrue);
      expect(v.toJson()['canDontRecommendChannel'], isTrue);
      expect(parsed.feedbackTokens['vidA']?.notInterested, 'tok_hide_a');
      expect(parsed.feedbackTokens['vidA']?.dontRecommendChannel, 'tok_remove_a');
    });

    test('falls back to title matching and supports legacy videoRenderer menus', () {
      final data = browseGridResponse([
        _feedbackItem(
          videoId: 'vidTitle',
          title: 'Title fallback',
          menuItems: [
            _lockupMenuItem(
              title: 'Not interested',
              imageName: 'UNKNOWN_ICON',
              feedbackToken: 'tok_ni_title',
            ),
            _lockupMenuItem(
              title: "Don't recommend channel",
              imageName: 'OTHER_ICON',
              feedbackToken: 'tok_drc_title',
            ),
          ],
        ),
        _videoRendererItem(
          videoId: 'vidLegacy',
          title: 'Legacy Video',
          notInterestedToken: 'tok_legacy_ni',
          dontRecommendToken: 'tok_legacy_drc',
        ),
      ]);

      final parsed = InnertubeParsers.parseBrowseRecommendationsWithFeedback(data);
      expect(parsed.videos, hasLength(2));
      expect(parsed.feedbackTokens['vidTitle']?.notInterested, 'tok_ni_title');
      expect(parsed.feedbackTokens['vidTitle']?.dontRecommendChannel, 'tok_drc_title');
      expect(parsed.feedbackTokens['vidLegacy']?.notInterested, 'tok_legacy_ni');
      expect(parsed.feedbackTokens['vidLegacy']?.dontRecommendChannel, 'tok_legacy_drc');
      expect(parsed.videos[1].canMarkNotInterested, isTrue);
      expect(parsed.videos[1].canDontRecommendChannel, isTrue);
    });

    test('parseBrowseRecommendationsResponse stays backwards compatible with false flags', () {
      final data = browseGridResponse([
        _feedbackItem(
          videoId: 'vidSub',
          title: 'Subscription Video',
          menuItems: [
            _lockupMenuItem(
              title: 'Not interested',
              imageName: 'HIDE',
              feedbackToken: 'tok_hide_sub',
            ),
            _lockupMenuItem(
              title: "Don't recommend channel",
              imageName: 'REMOVE',
              feedbackToken: 'tok_remove_sub',
            ),
          ],
        ),
      ]);

      final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(data);
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.first.canMarkNotInterested, isFalse);
      expect(parsed.videos.first.canDontRecommendChannel, isFalse);
    });
  });

  group('InnertubeClient.submitVideoFeedback', () {
    Map<String, dynamic> feedbackBrowsePayload() => browseGridResponse([
          _feedbackItem(
            videoId: 'vid1',
            title: 'First',
            menuItems: [
              _lockupMenuItem(
                title: 'Not interested',
                imageName: 'HIDE',
                feedbackToken: 'tok_hide_1',
              ),
              _lockupMenuItem(
                title: "Don't recommend channel",
                imageName: 'REMOVE',
                feedbackToken: 'tok_remove_1',
              ),
            ],
          ),
        ]);

    test('preserves token on HTTP error and retries with SAPISIDHASH headers and payload',
        () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      var feedbackStatus = 500;
      var feedbackBody = 'boom';

      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=abc; SAPISID=xyz', sapisid: 'xyz'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          requests
              .add((uri: uri, headers: headers, body: jsonDecode(body) as Map<String, dynamic>));
          if (uri.path.endsWith('/browse')) {
            return (statusCode: 200, body: jsonEncode(feedbackBrowsePayload()));
          }
          return (statusCode: feedbackStatus, body: feedbackBody);
        },
      );
      addTearDown(fetcher.close);

      final recs = await fetcher.browse.fetchRecommendations(limit: 10);
      expect(recs.first.canMarkNotInterested, isTrue);

      await expectLater(
        () => fetcher.submitVideoFeedback('vid1', 'not_interested'),
        throwsA(isA<HttpException>()),
      );

      feedbackStatus = 200;
      feedbackBody = jsonEncode({
        'feedbackResponses': [
          {'isProcessed': true},
        ],
      });
      await fetcher.submitVideoFeedback('vid1', 'not_interested');

      final fbReq = requests.last;
      expect(
          fbReq.uri.toString(), 'https://www.youtube.com/youtubei/v1/feedback?prettyPrint=false');
      expect(fbReq.headers['Cookie'], 'SID=abc; SAPISID=xyz');
      expect(fbReq.headers['Origin'], 'https://www.youtube.com');
      expect(fbReq.headers['Referer'], 'https://www.youtube.com/');
      expect(fbReq.headers['Authorization'], startsWith('SAPISIDHASH '));
      expect(fbReq.body['feedbackTokens'], ['tok_hide_1']);
      expect(fbReq.body['isFeedbackTokenUnencrypted'], isFalse);
      expect(fbReq.body['shouldMerge'], isFalse);
      expect(fbReq.body['context'], isA<Map<String, dynamic>>());
    });

    test('consumes submitted token while leaving sibling action token usable', () async {
      final submittedTokens = <Object?>[];
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=abc; SAPISID=xyz', sapisid: 'xyz'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            return (statusCode: 200, body: jsonEncode(feedbackBrowsePayload()));
          }
          submittedTokens.add((jsonDecode(body) as Map<String, dynamic>)['feedbackTokens']);
          return (
            statusCode: 200,
            body: jsonEncode({
              'feedbackResponses': [
                {'isProcessed': true},
              ],
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      await fetcher.browse.fetchRecommendations(limit: 10);
      await fetcher.submitVideoFeedback('vid1', 'not_interested');

      await expectLater(
        () => fetcher.submitVideoFeedback('vid1', 'not_interested'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );
      await fetcher.submitVideoFeedback('vid1', 'dont_recommend_channel');
      expect(submittedTokens, [
        ['tok_hide_1'],
        ['tok_remove_1'],
      ]);
    });

    test('retries once after cookie refresh on 401, 403, and logged_in=0', () async {
      for (final mode in ['401', '403', 'logged_in_0']) {
        var attempt = 0;
        final provider = FakeRefreshableCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
        );
        final fetcher = InnertubeClient(
          cookieProvider: provider,
          transport: (uri, headers, body) async {
            if (uri.path.endsWith('/browse')) {
              return (
                statusCode: 200,
                body: jsonEncode(browseGridResponse([
                  _feedbackItem(
                    videoId: 'vid_$mode',
                    title: 'Retry $mode',
                    menuItems: [
                      _lockupMenuItem(
                        title: 'Not interested',
                        imageName: 'HIDE',
                        feedbackToken: 'tok_hide_$mode',
                      ),
                    ],
                  ),
                ])),
              );
            }
            attempt++;
            if (attempt == 1) {
              if (mode == '401') return (statusCode: 401, body: 'unauthorized');
              if (mode == '403') return (statusCode: 403, body: 'forbidden');
              return (
                statusCode: 200,
                body: jsonEncode(loggedInResponseContext('0', service: 'GFEEDBACK')),
              );
            }
            expect(headers['Cookie'], 'SID=new');
            return (
              statusCode: 200,
              body: jsonEncode({
                'feedbackResponses': [
                  {'isProcessed': true},
                ],
              }),
            );
          },
        );
        addTearDown(fetcher.close);

        await fetcher.browse.fetchRecommendations(limit: 10);
        await fetcher.submitVideoFeedback('vid_$mode', 'not_interested');
        expect(provider.refreshCalls, 1, reason: 'mode=$mode');
        expect(attempt, 2, reason: 'mode=$mode');
      }
    });

    test('preserves token when cookie refresh returns null and enforces 256-entry bound', () async {
      var rejectWith403 = true;
      var batchStart = 0;
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
        refreshed: null,
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            final richItems = [
              for (var i = batchStart; i < batchStart + 100; i++)
                _feedbackItem(
                  videoId: 'vid_$i',
                  title: 'Video $i',
                  menuItems: [
                    _lockupMenuItem(
                      title: 'Not interested',
                      imageName: 'HIDE',
                      feedbackToken: 'tok_$i',
                    ),
                  ],
                ),
            ];
            return (statusCode: 200, body: jsonEncode(browseGridResponse(richItems)));
          }
          if (rejectWith403) {
            return (statusCode: 403, body: 'forbidden');
          }
          return (
            statusCode: 200,
            body: jsonEncode({
              'feedbackResponses': [
                {'isProcessed': true},
              ],
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      // fetchRecommendations caps each call at 100 items, so fetch 3 batches (300 unique entries).
      for (final start in [0, 100, 200]) {
        batchStart = start;
        await fetcher.browse.fetchRecommendations(limit: 100);
      }
      // Oldest entries (0..43) evicted past 256-entry bound.
      await expectLater(
        () => fetcher.submitVideoFeedback('vid_0', 'not_interested'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );

      // Failed cookie refresh preserves token so a subsequent attempt works.
      await expectLater(
        () => fetcher.submitVideoFeedback('vid_299', 'not_interested'),
        throwsA(isA<HttpException>()),
      );
      rejectWith403 = false;
      provider.current = YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'ok_sap');
      await fetcher.submitVideoFeedback('vid_299', 'not_interested');
    });

    test('throws on isProcessed=false, missing token, and invalid action', () async {
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            return (
              statusCode: 200,
              body: jsonEncode(browseGridResponse([
                _feedbackItem(
                  videoId: 'vid3',
                  title: 'Third',
                  menuItems: [
                    _lockupMenuItem(
                      title: 'Not interested',
                      imageName: 'HIDE',
                      feedbackToken: 'tok_hide_3',
                    ),
                  ],
                ),
              ])),
            );
          }
          return (
            statusCode: 200,
            body: jsonEncode({
              'feedbackResponses': [
                {'isProcessed': false},
              ],
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.submitVideoFeedback('vid3', 'invalid_action'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => fetcher.submitVideoFeedback('unknownVid', 'not_interested'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );

      await fetcher.browse.fetchRecommendations(limit: 10);
      await expectLater(
        () => fetcher.submitVideoFeedback('vid3', 'dont_recommend_channel'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );
      await expectLater(
        () => fetcher.submitVideoFeedback('vid3', 'not_interested'),
        throwsA(isA<HttpException>()),
      );
      // Token must still be preserved after isProcessed=false rejection.
      await expectLater(
        () => fetcher.submitVideoFeedback('vid3', 'not_interested'),
        throwsA(isA<HttpException>()),
      );
    });
  });
}
