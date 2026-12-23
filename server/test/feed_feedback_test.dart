import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeYtDlpRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};
}

class _FakeCookieProvider implements RefreshableYouTubeCookieProvider {
  YouTubeCookieSnapshot? current;
  YouTubeCookieSnapshot? refreshed;
  int refreshCalls = 0;

  _FakeCookieProvider({this.current, this.refreshed});

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async => current;

  @override
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot}) async {
    refreshCalls++;
    current = refreshed;
    return refreshed;
  }
}

class _FakeVideoFeedbackRunner implements VideoFeedbackRunner {
  Object? error;
  final List<({String videoId, String action})> calls = [];

  @override
  Future<void> submitVideoFeedback(String videoId, String action) async {
    calls.add((videoId: videoId, action: action));
    final err = error;
    if (err != null) throw err;
  }
}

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

Map<String, dynamic> _browseResponse({
  required List<Map<String, dynamic>> richItems,
  String loggedIn = '1',
}) {
  return {
    'responseContext': {
      'serviceTrackingParams': [
        {
          'service': 'GFEEDBACK',
          'params': [
            {'key': 'logged_in', 'value': loggedIn},
          ],
        },
      ],
    },
    'contents': {
      'twoColumnBrowseResultsRenderer': {
        'tabs': [
          {
            'tabRenderer': {
              'selected': true,
              'content': {
                'richGridRenderer': {
                  'contents': richItems,
                },
              },
            },
          },
        ],
      },
    },
  };
}

Map<String, dynamic> _lockupItem({
  required String videoId,
  required String title,
  String channel = 'Test Channel',
  String channelId = 'UCtest123',
  List<Map<String, dynamic>>? menuItems,
}) {
  return {
    'richItemRenderer': {
      'content': {
        'lockupViewModel': {
          'contentId': videoId,
          'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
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
                  ],
                },
              },
              if (menuItems != null)
                'menuButton': {
                  'buttonViewModel': {
                    'onTap': {
                      'innertubeCommand': {
                        'showSheetCommand': {
                          'panelLoadingStrategy': {
                            'inlineContent': {
                              'sheetViewModel': {
                                'content': {
                                  'listViewModel': {
                                    'listItems': menuItems,
                                  },
                                },
                              },
                            },
                          },
                        },
                      },
                    },
                  },
                },
            },
          },
          'contentImage': {
            'thumbnailViewModel': {
              'image': {
                'sources': [
                  {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg', 'width': 480},
                ],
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

Future<({int statusCode, Map<String, dynamic> json})> _requestJson(
  String method,
  String url, {
  Map<String, dynamic>? body,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, Uri.parse(url));
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final resp = await req.close();
    final text = await utf8.decodeStream(resp);
    return (
      statusCode: resp.statusCode,
      json: jsonDecode(text) as Map<String, dynamic>,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('parseBrowseRecommendationsWithFeedback', () {
    test('extracts lockupViewModel HIDE and REMOVE feedback tokens and flags', () {
      final data = _browseResponse(richItems: [
        _lockupItem(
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

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsWithFeedback(data);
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
      final data = _browseResponse(richItems: [
        _lockupItem(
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

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsWithFeedback(data);
      expect(parsed.videos, hasLength(2));
      expect(parsed.feedbackTokens['vidTitle']?.notInterested, 'tok_ni_title');
      expect(parsed.feedbackTokens['vidTitle']?.dontRecommendChannel, 'tok_drc_title');
      expect(parsed.feedbackTokens['vidLegacy']?.notInterested, 'tok_legacy_ni');
      expect(parsed.feedbackTokens['vidLegacy']?.dontRecommendChannel, 'tok_legacy_drc');
      expect(parsed.videos[1].canMarkNotInterested, isTrue);
      expect(parsed.videos[1].canDontRecommendChannel, isTrue);
    });

    test('parseBrowseRecommendationsResponse stays backwards compatible with false flags', () {
      final data = _browseResponse(richItems: [
        _lockupItem(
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

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse(data);
      expect(parsed.videos, hasLength(1));
      expect(parsed.videos.first.canMarkNotInterested, isFalse);
      expect(parsed.videos.first.canDontRecommendChannel, isFalse);
    });
  });

  group('InnertubeRelatedVideosFetcher.submitVideoFeedback', () {
    test('posts to /youtubei/v1/feedback with SAPISIDHASH and consumes token only on success', () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      var feedbackStatus = 200;
      var feedbackBody = jsonEncode({
        'feedbackResponses': [
          {'isProcessed': true},
        ],
      });

      final provider = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(
          cookieHeader: 'SID=abc; SAPISID=xyz',
          sapisid: 'xyz',
        ),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          requests.add((uri: uri, headers: headers, body: decoded));
          if (uri.path.endsWith('/browse')) {
            return (
              statusCode: 200,
              body: jsonEncode(_browseResponse(richItems: [
                _lockupItem(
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
              ])),
            );
          }
          return (statusCode: feedbackStatus, body: feedbackBody);
        },
      );

      final recs = await fetcher.fetchRecommendations(limit: 10);
      expect(recs.first.canMarkNotInterested, isTrue);

      // First attempt fails — token must be preserved for retry.
      feedbackStatus = 500;
      feedbackBody = 'boom';
      await expectLater(
        () => fetcher.submitVideoFeedback('vid1', 'not_interested'),
        throwsA(isA<HttpException>()),
      );

      // Retry succeeds with proper headers/payload.
      feedbackStatus = 200;
      feedbackBody = jsonEncode({
        'feedbackResponses': [
          {'isProcessed': true},
        ],
      });
      await fetcher.submitVideoFeedback('vid1', 'not_interested');

      final fbReq = requests.last;
      expect(fbReq.uri.toString(), 'https://www.youtube.com/youtubei/v1/feedback?prettyPrint=false');
      expect(fbReq.headers['Cookie'], 'SID=abc; SAPISID=xyz');
      expect(fbReq.headers['Origin'], 'https://www.youtube.com');
      expect(fbReq.headers['Referer'], 'https://www.youtube.com/');
      expect(fbReq.headers['Authorization'], startsWith('SAPISIDHASH '));
      expect(fbReq.body['feedbackTokens'], ['tok_hide_1']);
      expect(fbReq.body['isFeedbackTokenUnencrypted'], isFalse);
      expect(fbReq.body['shouldMerge'], isFalse);
      expect(fbReq.body['context'], isA<Map<String, dynamic>>());

      // Consumed token is now unavailable, while the other action token remains.
      await expectLater(
        () => fetcher.submitVideoFeedback('vid1', 'not_interested'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );
      await fetcher.submitVideoFeedback('vid1', 'dont_recommend_channel');
      expect(requests.last.body['feedbackTokens'], ['tok_remove_1']);
    });

    test('retries once after cookie refresh on 401, 403, and logged_in=0', () async {
      for (final mode in ['401', '403', 'logged_in_0']) {
        var attempt = 0;
        final provider = _FakeCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
        );
        final fetcher = InnertubeRelatedVideosFetcher(
          cookieProvider: provider,
          transportOverride: (uri, headers, body) async {
            if (uri.path.endsWith('/browse')) {
              return (
                statusCode: 200,
                body: jsonEncode(_browseResponse(richItems: [
                  _lockupItem(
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
                body: jsonEncode({
                  'responseContext': {
                    'serviceTrackingParams': [
                      {
                        'service': 'GFEEDBACK',
                        'params': [
                          {'key': 'logged_in', 'value': '0'},
                        ],
                      },
                    ],
                  },
                }),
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

        await fetcher.fetchRecommendations(limit: 10);
        await fetcher.submitVideoFeedback('vid_$mode', 'not_interested');
        expect(provider.refreshCalls, 1, reason: 'mode=$mode');
        expect(attempt, 2, reason: 'mode=$mode');
      }
    });

    test('preserves token when cookie refresh returns null and enforces 256-entry bound', () async {
      var rejectWith403 = true;
      var batchStart = 0;
      final provider = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
        refreshed: null,
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            final richItems = [
              for (var i = batchStart; i < batchStart + 100; i++)
                _lockupItem(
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
            return (statusCode: 200, body: jsonEncode(_browseResponse(richItems: richItems)));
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

      // fetchRecommendations caps each call at 100 items, so fetch 3 batches (300 unique entries).
      for (final start in [0, 100, 200]) {
        batchStart = start;
        await fetcher.fetchRecommendations(limit: 100);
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
      final provider = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            return (
              statusCode: 200,
              body: jsonEncode(_browseResponse(richItems: [
                _lockupItem(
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

      await expectLater(
        () => fetcher.submitVideoFeedback('vid3', 'invalid_action'),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        () => fetcher.submitVideoFeedback('unknownVid', 'not_interested'),
        throwsA(isA<FeedbackTokenUnavailableException>()),
      );

      await fetcher.fetchRecommendations(limit: 10);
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

  group('POST /api/video/<id>/feedback', () {
    test('validates method, videoId, body, action, and missing runner', () async {
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final badMethod = await _requestJson('GET', '$base/api/video/vid1/feedback');
      expect(badMethod.statusCode, HttpStatus.methodNotAllowed);

      final badId = await _requestJson('POST', '$base/api/video/bad!id/feedback', body: {'action': 'not_interested'});
      expect(badId.statusCode, HttpStatus.badRequest);

      final noRunner = await _requestJson('POST', '$base/api/video/vid1/feedback', body: {'action': 'not_interested'});
      expect(noRunner.statusCode, HttpStatus.serviceUnavailable);

      final runner = _FakeVideoFeedbackRunner();
      final server2 = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        videoFeedbackRunner: runner,
      );
      await server2.start();
      addTearDown(server2.stop);
      final base2 = 'http://127.0.0.1:${server2.boundHttpPort}';

      final badAction = await _requestJson('POST', '$base2/api/video/vid1/feedback', body: {'action': 'nope'});
      expect(badAction.statusCode, HttpStatus.badRequest);

      runner.error = const FeedbackTokenUnavailableException('missing token');
      final missingTok = await _requestJson('POST', '$base2/api/video/vid1/feedback', body: {'action': 'not_interested'});
      expect(missingTok.statusCode, HttpStatus.conflict);

      runner.error = StateError('not logged in');
      final unauth = await _requestJson('POST', '$base2/api/video/vid1/feedback', body: {'action': 'not_interested'});
      expect(unauth.statusCode, HttpStatus.serviceUnavailable);

      runner.error = const HttpException('upstream 500');
      final upstream = await _requestJson('POST', '$base2/api/video/vid1/feedback', body: {'action': 'not_interested'});
      expect(upstream.statusCode, HttpStatus.badGateway);

      runner.error = TimeoutException('slow');
      final timeout = await _requestJson('POST', '$base2/api/video/vid1/feedback', body: {'action': 'not_interested'});
      expect(timeout.statusCode, HttpStatus.badGateway);
    });

    test('evicts video or channel from recommendations cache without hiding channel in Channels tab', () async {
      final fbRunner = _FakeVideoFeedbackRunner();
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        recommendationsInnertubeFetcher: ({required int limit}) async => const [
          RecommendedVideo(
            id: 'vid_1',
            title: 'One',
            channel: 'Chan One',
            channelId: 'UCone',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
            canMarkNotInterested: true,
            canDontRecommendChannel: true,
          ),
          RecommendedVideo(
            id: 'vid_2',
            title: 'Two',
            channel: 'Chan Two',
            channelId: 'UCtwo',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
            canMarkNotInterested: true,
            canDontRecommendChannel: true,
          ),
          RecommendedVideo(
            id: 'vid_3',
            title: 'Three',
            channel: 'Chan Two',
            channelId: 'UCtwo',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
            canMarkNotInterested: true,
            canDontRecommendChannel: true,
          ),
          RecommendedVideo(
            id: 'vid_4',
            title: 'Four',
            channel: 'Name Only Chan',
            channelId: '',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
            canMarkNotInterested: true,
            canDontRecommendChannel: true,
          ),
        ],
        videoFeedbackRunner: fbRunner,
        subscribedChannelDetailsFetcher: ({required int limit}) async => const [
          ChannelSummary(channelId: 'UCtwo', name: 'Chan Two', isSubscribed: true),
        ],
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // Warm recommendations and channels caches.
      final initial = await _requestJson('GET', '$base/api/recommendations?limit=10');
      expect((initial.json['videos'] as List).length, 4);
      final chansBefore = await _requestJson('GET', '$base/api/channels?refresh=1');
      expect((chansBefore.json['channels'] as List).map((c) => c['channelId']), contains('UCtwo'));

      // Not interested evicts only vid_1.
      final niResp = await _requestJson(
        'POST',
        '$base/api/video/vid_1/feedback',
        body: {'action': 'not_interested'},
      );
      expect(niResp.statusCode, HttpStatus.ok);
      expect(niResp.json, {'status': 'ok', 'videoId': 'vid_1', 'action': 'not_interested'});

      final afterNi = await _requestJson('GET', '$base/api/recommendations?limit=10');
      expect(afterNi.json['cached'], isTrue);
      expect((afterNi.json['videos'] as List).map((v) => v['id']), ['vid_2', 'vid_3', 'vid_4']);

      // Don't recommend channel evicts vid_2 and vid_3 (UCtwo), keeps vid_4 and keeps UCtwo visible in Channels tab.
      final drcResp = await _requestJson(
        'POST',
        '$base/api/video/vid_2/feedback',
        body: {'action': 'dont_recommend_channel', 'channelId': 'UCtwo', 'channel': 'Chan Two'},
      );
      expect(drcResp.statusCode, HttpStatus.ok);

      final afterDrc = await _requestJson('GET', '$base/api/recommendations?limit=10');
      expect((afterDrc.json['videos'] as List).map((v) => v['id']), ['vid_4']);

      final chansAfter = await _requestJson('GET', '$base/api/channels');
      expect((chansAfter.json['channels'] as List).map((c) => c['channelId']), contains('UCtwo'));

      // Case-insensitive name fallback when channelId is empty removes bucket cleanly when empty.
      final fallbackResp = await _requestJson(
        'POST',
        '$base/api/video/vid_4/feedback',
        body: {'action': 'dont_recommend_channel', 'channel': 'name only chan'},
      );
      expect(fallbackResp.statusCode, HttpStatus.ok);
      expect(fbRunner.calls.length, 3);

      // Evicting the last cached video clears the bucket, so GET re-fetches.
      final afterFallback = await _requestJson('GET', '$base/api/recommendations?limit=10');
      expect(afterFallback.json['cached'], isFalse);

      // When client omits channelId & channel on dont_recommend_channel, server derives them from cache.
      final deriveResp = await _requestJson(
        'POST',
        '$base/api/video/vid_2/feedback',
        body: {'action': 'dont_recommend_channel'},
      );
      expect(deriveResp.statusCode, HttpStatus.ok);
      final afterDerive = await _requestJson('GET', '$base/api/recommendations?limit=10');
      expect(afterDerive.json['cached'], isTrue);
      expect((afterDerive.json['videos'] as List).map((v) => v['id']), ['vid_1', 'vid_4']);
    });

    test('stale in-flight recommendations fetch does not overwrite cache after feedback eviction', () async {
      final completer = Completer<List<RecommendedVideo>>();
      var calls = 0;
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        videoFeedbackRunner: _FakeVideoFeedbackRunner(),
        recommendationsInnertubeFetcher: ({required int limit}) {
          calls++;
          if (calls == 1) {
            return completer.future;
          }
          return Future.value(const [
            RecommendedVideo(
              id: 'fresh_only',
              title: 'Fresh',
              channel: 'Chan',
              channelId: 'UCfresh',
              thumbnailUrl: '',
              durationSeconds: 30,
              durationText: '0:30',
            ),
          ]);
        },
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final recsFuture = _requestJson('GET', '$base/api/recommendations?limit=5');
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final fbResp = await _requestJson(
        'POST',
        '$base/api/video/stale_vid/feedback',
        body: {'action': 'not_interested'},
      );
      expect(fbResp.statusCode, HttpStatus.ok);

      completer.complete(const [
        RecommendedVideo(
          id: 'stale_vid',
          title: 'Stale',
          channel: 'Chan',
          channelId: 'UCstale',
          thumbnailUrl: '',
          durationSeconds: 30,
          durationText: '0:30',
        ),
      ]);
      await recsFuture;

      final after = await _requestJson('GET', '$base/api/recommendations?limit=5');
      expect((after.json['videos'] as List).map((v) => v['id']), ['fresh_only']);
    });
  });
}
