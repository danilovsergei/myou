import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _NoopYtDlpRunner implements YtDlpRunner {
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

class _FakeChannelSubscriptionRunner implements ChannelSubscriptionRunner {
  ChannelSubscriptionInfo nextInfo;
  Object? fetchError;
  Object? setError;
  final List<({String channelId, bool forceRefresh})> fetchCalls = [];
  final List<({String channelId, bool subscribed})> setCalls = [];

  _FakeChannelSubscriptionRunner({required this.nextInfo});

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  }) async {
    fetchCalls.add((channelId: channelId, forceRefresh: forceRefresh));
    final err = fetchError;
    if (err != null) throw err;
    return nextInfo;
  }

  @override
  Future<void> setChannelSubscription(String channelId, {required bool subscribed}) async {
    setCalls.add((channelId: channelId, subscribed: subscribed));
    final err = setError;
    if (err != null) throw err;
    nextInfo = nextInfo.copyWith(subscribed: subscribed, authenticated: true);
  }
}

Map<String, dynamic> _modernChannelBrowse({
  required String channelId,
  required bool subscribed,
  String subscribeParams = 'EgIIAhgA',
  String unsubscribeParams = 'CgIIAhgA',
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
    'header': {
      'pageHeaderRenderer': {
        'content': {
          'pageHeaderViewModel': {
            'actions': {
              'flexibleActionsViewModel': {
                'actionsRows': [
                  {
                    'actions': [
                      {
                        'subscribeButtonViewModel': {
                          'subscribeButtonContent': {
                            'subscribeState': <String, dynamic>{'subscribed': subscribed},
                            'onTapCommand': {
                              'innertubeCommand': {
                                'subscribeEndpoint': {
                                  'channelIds': [channelId],
                                  'params': subscribeParams,
                                },
                              },
                            },
                          },
                          'unsubscribeButtonContent': {
                            'subscribeState': {'subscribed': subscribed},
                            'onTapCommand': {
                              'innertubeCommand': {
                                'signalServiceEndpoint': {
                                  'actions': [
                                    {
                                      'openPopupAction': {
                                        'popup': {
                                          'confirmDialogRenderer': {
                                            'confirmButton': {
                                              'buttonRenderer': {
                                                'serviceEndpoint': {
                                                  'unsubscribeEndpoint': {
                                                    'channelIds': [channelId],
                                                    'params': unsubscribeParams,
                                                  },
                                                },
                                              },
                                            },
                                          },
                                        },
                                      },
                                    },
                                  ],
                                },
                              },
                            },
                          },
                        },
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
    'frameworkUpdates': {
      'entityBatchUpdate': {
        'mutations': [
          {
            'payload': {
              'subscriptionStateEntity': {
                'key': 'sub_key',
                'subscribed': subscribed,
              },
            },
          },
        ],
      },
    },
  };
}

Map<String, dynamic> _legacyChannelBrowse({
  required String channelId,
  required bool subscribed,
  String subscribeParams = 'LEGACY_SUB',
  String unsubscribeParams = 'LEGACY_UNSUB',
}) {
  return {
    'header': {
      'c4TabbedHeaderRenderer': {
        'subscribeButton': {
          'subscribeButtonRenderer': {
            'subscribed': subscribed,
            'onSubscribeEndpoints': [
              {
                'subscribeEndpoint': {
                  'channelIds': [channelId],
                  'params': subscribeParams,
                },
              },
            ],
            'onUnsubscribeEndpoints': [
              {
                'signalServiceEndpoint': {
                  'actions': [
                    {
                      'openPopupAction': {
                        'popup': {
                          'confirmDialogRenderer': {
                            'confirmButton': {
                              'buttonRenderer': {
                                'serviceEndpoint': {
                                  'unsubscribeEndpoint': {
                                    'channelIds': [channelId],
                                    'params': unsubscribeParams,
                                  },
                                },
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
  const channelId = 'UCuAXFkgsw1L7xaCfnd5JJOw';

  group('InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription', () {
    test('parses modern pageHeaderViewModel and subscriptionStateEntity', () {
      final unsub = InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription(
        _modernChannelBrowse(
          channelId: channelId,
          subscribed: false,
          subscribeParams: 'SUB_P1',
          unsubscribeParams: 'UNSUB_P1',
        ),
        channelId: channelId,
        authenticated: true,
      );
      expect(unsub.info.channelId, channelId);
      expect(unsub.info.subscribed, isFalse);
      expect(unsub.info.authenticated, isTrue);
      expect(unsub.subscribeParams, 'SUB_P1');
      expect(unsub.unsubscribeParams, 'UNSUB_P1');

      final sub = InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription(
        _modernChannelBrowse(channelId: channelId, subscribed: true),
        channelId: channelId,
        authenticated: true,
      );
      expect(sub.info.subscribed, isTrue);
    });

    test('falls back to legacy c4TabbedHeaderRenderer', () {
      final parsed = InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription(
        _legacyChannelBrowse(channelId: channelId, subscribed: true),
        channelId: channelId,
        authenticated: true,
      );
      expect(parsed.info.subscribed, isTrue);
      expect(parsed.subscribeParams, 'LEGACY_SUB');
      expect(parsed.unsubscribeParams, 'LEGACY_UNSUB');
    });

    test('prefers header button key over unmatched subscriptionStateEntity mutations', () {
      final data = _modernChannelBrowse(channelId: channelId, subscribed: false);
      // Put an unrelated channel entity first (different key, subscribed=true).
      final headerState = data['header']['pageHeaderRenderer']['content']['pageHeaderViewModel']
          ['actions']['flexibleActionsViewModel']['actionsRows'][0]['actions'][0]
          ['subscribeButtonViewModel']['subscribeButtonContent']['subscribeState'];
      headerState['key'] = 'target_key';
      data['frameworkUpdates']['entityBatchUpdate']['mutations'] = [
        {
          'payload': {
            'subscriptionStateEntity': {
              'key': 'other_channel_key',
              'subscribed': true,
            },
          },
        },
        {
          'payload': {
            'subscriptionStateEntity': {
              'key': 'target_key',
              'subscribed': false,
            },
          },
        },
      ];

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription(
        data,
        channelId: channelId,
        authenticated: true,
      );
      expect(parsed.info.subscribed, isFalse);

      // Even if no mutation matches target_key, the header button state wins over unrelated entity.
      data['frameworkUpdates']['entityBatchUpdate']['mutations'] = [
        {
          'payload': {
            'subscriptionStateEntity': {
              'key': 'other_channel_key',
              'subscribed': true,
            },
          },
        },
      ];
      final parsedFallback = InnertubeRelatedVideosFetcher.parseBrowseChannelSubscription(
        data,
        channelId: channelId,
        authenticated: true,
      );
      expect(parsedFallback.info.subscribed, isFalse);
    });
  });

  group('InnertubeRelatedVideosFetcher channel subscription API', () {
    test('returns authenticated=false without throwing when cookies unavailable', () async {
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(current: null),
        transportOverride: (_, __, ___) async => throw StateError('should not call HTTP'),
      );
      final info = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(info.authenticated, isFalse);
      expect(info.subscribed, isFalse);
    });

    test('fetches with caching, forceRefresh, SAPISIDHASH, and cookie-refresh retry on 401/403/logged_in=0', () async {
      for (final mode in ['401', '403', 'logged_in_0']) {
        var browseCalls = 0;
        final provider = _FakeCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
        );
        final fetcher = InnertubeRelatedVideosFetcher(
          cookieProvider: provider,
          transportOverride: (uri, headers, body) async {
            browseCalls++;
            if (browseCalls == 1) {
              if (mode == '401') return (statusCode: 401, body: 'unauth');
              if (mode == '403') return (statusCode: 403, body: 'forbidden');
              return (
                statusCode: 200,
                body: jsonEncode(
                  _modernChannelBrowse(channelId: channelId, subscribed: false, loggedIn: '0'),
                ),
              );
            }
            expect(headers['Cookie'], 'SID=new');
            expect(headers['Authorization'], startsWith('SAPISIDHASH '));
            expect(headers['Referer'], 'https://www.youtube.com/channel/$channelId');
            return (
              statusCode: 200,
              body: jsonEncode(_modernChannelBrowse(channelId: channelId, subscribed: true)),
            );
          },
        );

        final first = await fetcher.fetchChannelSubscriptionStatus(channelId);
        expect(first.subscribed, isTrue, reason: 'mode=$mode');
        expect(first.authenticated, isTrue, reason: 'mode=$mode');
        expect(provider.refreshCalls, 1, reason: 'mode=$mode');
        expect(browseCalls, 2, reason: 'mode=$mode');

        // Cached hit skips network.
        final cached = await fetcher.fetchChannelSubscriptionStatus(channelId);
        expect(cached.subscribed, isTrue);
        expect(browseCalls, 2);

        // forceRefresh bypasses cache.
        await fetcher.fetchChannelSubscriptionStatus(channelId, forceRefresh: true);
        expect(browseCalls, 3);
      }
    });

    test('setChannelSubscription posts cached or default params and retries on auth failure', () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      var subCalls = 0;
      final provider = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          requests.add((uri: uri, headers: headers, body: decoded));
          if (uri.path.endsWith('/browse')) {
            return (
              statusCode: 200,
              body: jsonEncode(_modernChannelBrowse(
                channelId: channelId,
                subscribed: false,
                subscribeParams: 'CUSTOM_SUB',
                unsubscribeParams: 'CUSTOM_UNSUB',
              )),
            );
          }
          subCalls++;
          if (subCalls == 1) {
            return (statusCode: 403, body: 'stale');
          }
          return (statusCode: 200, body: '{}');
        },
      );

      // Prime cache with custom params.
      await fetcher.fetchChannelSubscriptionStatus(channelId);
      await fetcher.setChannelSubscription(channelId, subscribed: true);
      expect(provider.refreshCalls, 1);
      final subReq = requests.last;
      expect(subReq.uri.toString(), 'https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false');
      expect(subReq.headers['Referer'], 'https://www.youtube.com/channel/$channelId');
      expect(subReq.body['channelIds'], [channelId]);
      expect(subReq.body['params'], 'CUSTOM_SUB');

      // Cache updated to subscribed=true.
      final afterSub = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(afterSub.subscribed, isTrue);

      // Unsubscribe uses cached custom unsubscribe params.
      await fetcher.setChannelSubscription(channelId, subscribed: false);
      final unsubReq = requests.last;
      expect(unsubReq.uri.toString(), 'https://www.youtube.com/youtubei/v1/subscription/unsubscribe?prettyPrint=false');
      expect(unsubReq.body['params'], 'CUSTOM_UNSUB');

      // Default params used when channel was never browsed.
      const unseenId = 'UC0000000000000000000001';
      await fetcher.setChannelSubscription(unseenId, subscribed: true);
      expect(requests.last.body['params'], 'EgIIAhgA');
      await fetcher.setChannelSubscription(unseenId, subscribed: false);
      expect(requests.last.body['params'], 'CgIIAhgA');
    });

    test('stale in-flight GET does not overwrite newer setChannelSubscription cache entry', () async {
      final getCompleter = Completer<({int statusCode, String body})>();
      final provider = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            return getCompleter.future;
          }
          return (statusCode: 200, body: '{}');
        },
      );

      final getFuture = fetcher.fetchChannelSubscriptionStatus(channelId);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await fetcher.setChannelSubscription(channelId, subscribed: true);

      getCompleter.complete((
        statusCode: 200,
        body: jsonEncode(_modernChannelBrowse(channelId: channelId, subscribed: false)),
      ));
      await getFuture;

      final after = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(after.subscribed, isTrue);
    });
  });

  group('ChannelStatsStore.setChannelSubscribed', () {
    test('updates existing record, upserts new channel, and persists across reload', () {
      final dir = Directory.systemTemp.createTempSync('myou_sub_store_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/channel_stats.json';

      final store = ChannelStatsStore(storagePath: path);
      store.recordSubscribedChannels(const [
        ChannelSummary(channelId: channelId, name: 'Rick Astley', isSubscribed: true),
      ]);
      expect(store.orderedChannels(limit: 10).single.isSubscribed, isTrue);

      store.setChannelSubscribed(channelId: channelId, subscribed: false);
      expect(store.orderedChannels(limit: 10).single.isSubscribed, isFalse);

      store.setChannelSubscribed(
        channelId: 'UCnewchan000000000000001',
        name: 'New Chan',
        avatarUrl: 'https://example.com/a.jpg',
        subscribed: true,
      );
      store.save();

      final reloaded = ChannelStatsStore(storagePath: path)..load();
      final byId = {for (final c in reloaded.orderedChannels(limit: 10)) c.channelId: c};
      expect(byId[channelId]?.isSubscribed, isFalse);
      expect(byId['UCnewchan000000000000001']?.isSubscribed, isTrue);
      expect(byId['UCnewchan000000000000001']?.name, 'New Chan');
    });
  });

  group('GET/POST /api/channel/<id>/subscription', () {
    test('validates channelId, method, body, missing runner, and maps errors', () async {
      final bareServer = MyouProxyServer(httpPort: 0, udpPort: 0, runner: _NoopYtDlpRunner());
      await bareServer.start();
      addTearDown(bareServer.stop);
      final bareBase = 'http://127.0.0.1:${bareServer.boundHttpPort}';

      final handleResp = await _requestJson('GET', '$bareBase/api/channel/@rickastley/subscription');
      expect(handleResp.statusCode, HttpStatus.badRequest);

      final badMethod = await _requestJson('DELETE', '$bareBase/api/channel/$channelId/subscription');
      expect(badMethod.statusCode, HttpStatus.methodNotAllowed);

      final noRunner = await _requestJson('GET', '$bareBase/api/channel/$channelId/subscription');
      expect(noRunner.statusCode, HttpStatus.serviceUnavailable);

      final runner = _FakeChannelSubscriptionRunner(
        nextInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
        channelSubscriptionRunner: runner,
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final badBool = await _requestJson(
        'POST',
        '$base/api/channel/$channelId/subscription',
        body: {'subscribed': 'yes'},
      );
      expect(badBool.statusCode, HttpStatus.badRequest);

      runner.setError = StateError('not logged in');
      expect(
        (await _requestJson('POST', '$base/api/channel/$channelId/subscription', body: {'subscribed': true})).statusCode,
        HttpStatus.serviceUnavailable,
      );

      runner.setError = const HttpException('upstream 500');
      expect(
        (await _requestJson('POST', '$base/api/channel/$channelId/subscription', body: {'subscribed': true})).statusCode,
        HttpStatus.badGateway,
      );

      runner.setError = const FormatException('bad json');
      expect(
        (await _requestJson('POST', '$base/api/channel/$channelId/subscription', body: {'subscribed': true})).statusCode,
        HttpStatus.badGateway,
      );

      runner.setError = TimeoutException('timeout');
      expect(
        (await _requestJson('POST', '$base/api/channel/$channelId/subscription', body: {'subscribed': true})).statusCode,
        HttpStatus.badGateway,
      );
    });

    test('syncs ChannelStatsStore and invalidates /api/subscriptions cache on mutation', () async {
      var subsFetches = 0;
      final subRunner = _FakeChannelSubscriptionRunner(
        nextInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
        channelSubscriptionRunner: subRunner,
        subscriptionsFetcher: ({required int limit}) async {
          subsFetches++;
          return const [
            RecommendedVideo(
              id: 'subvid1',
              title: 'Sub Video',
              channel: 'Rick Astley',
              channelId: channelId,
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ];
        },
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // GET forwards refresh=1.
      final statusResp = await _requestJson('GET', '$base/api/channel/$channelId/subscription?refresh=1');
      expect(statusResp.statusCode, HttpStatus.ok);
      expect(statusResp.json, {
        'channelId': channelId,
        'subscribed': false,
        'authenticated': true,
      });
      expect(subRunner.fetchCalls.single.forceRefresh, isTrue);

      // Warm /api/subscriptions cache.
      await _requestJson('GET', '$base/api/subscriptions?limit=10');
      await _requestJson('GET', '$base/api/subscriptions?limit=10');
      expect(subsFetches, 1);

      // Subscribe updates /api/channels and invalidates /api/subscriptions cache.
      final subResp = await _requestJson(
        'POST',
        '$base/api/channel/$channelId/subscription',
        body: {'subscribed': true, 'channelName': 'Rick Astley'},
      );
      expect(subResp.statusCode, HttpStatus.ok);
      expect(subResp.json, {
        'channelId': channelId,
        'subscribed': true,
        'authenticated': true,
      });

      final chans = await _requestJson('GET', '$base/api/channels');
      final rick = (chans.json['channels'] as List).firstWhere((c) => c['channelId'] == channelId);
      expect(rick['isSubscribed'], isTrue);

      final subsAfter = await _requestJson('GET', '$base/api/subscriptions?limit=10');
      expect(subsAfter.json['cached'], isFalse);
      expect(subsFetches, 2);
    });

    test('stale in-flight /api/subscriptions fetch does not overwrite cache after subscription POST', () async {
      final completer = Completer<List<RecommendedVideo>>();
      var calls = 0;
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
        channelSubscriptionRunner: _FakeChannelSubscriptionRunner(
          nextInfo: const ChannelSubscriptionInfo(
            channelId: channelId,
            subscribed: false,
            authenticated: true,
          ),
        ),
        subscriptionsFetcher: ({required int limit}) {
          calls++;
          if (calls == 1) return completer.future;
          return Future.value(const [
            RecommendedVideo(
              id: 'fresh_sub_vid',
              title: 'Fresh Sub',
              channel: 'Rick Astley',
              channelId: channelId,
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

      final subsFuture = _requestJson('GET', '$base/api/subscriptions?limit=10');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      final postResp = await _requestJson(
        'POST',
        '$base/api/channel/$channelId/subscription',
        body: {'subscribed': true, 'channelName': 'Rick Astley'},
      );
      expect(postResp.statusCode, HttpStatus.ok);

      completer.complete(const [
        RecommendedVideo(
          id: 'stale_sub_vid',
          title: 'Stale Sub',
          channel: 'Rick Astley',
          channelId: channelId,
          thumbnailUrl: '',
          durationSeconds: 30,
          durationText: '0:30',
        ),
      ]);
      await subsFuture;

      final after = await _requestJson('GET', '$base/api/subscriptions?limit=10');
      expect((after.json['videos'] as List).map((v) => v['id']), ['fresh_sub_vid']);
    });
  });
}
