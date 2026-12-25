import 'dart:async';
import 'dart:convert';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

Map<String, dynamic> _modernChannelBrowse({
  required String channelId,
  required bool subscribed,
  String subscribeParams = 'EgIIAhgA',
  String unsubscribeParams = 'CgIIAhgA',
  String loggedIn = '1',
}) {
  return {
    ...loggedInResponseContext(loggedIn, service: 'GFEEDBACK'),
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

void main() {
  const channelId = 'UCuAXFkgsw1L7xaCfnd5JJOw';

  group('InnertubeParsers.parseBrowseChannelSubscription', () {
    test('parses modern pageHeaderViewModel and subscriptionStateEntity', () {
      final unsub = InnertubeParsers.parseBrowseChannelSubscription(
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

      final sub = InnertubeParsers.parseBrowseChannelSubscription(
        _modernChannelBrowse(channelId: channelId, subscribed: true),
        channelId: channelId,
        authenticated: true,
      );
      expect(sub.info.subscribed, isTrue);
    });

    test('falls back to legacy c4TabbedHeaderRenderer', () {
      final parsed = InnertubeParsers.parseBrowseChannelSubscription(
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

      final parsed = InnertubeParsers.parseBrowseChannelSubscription(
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
      final parsedFallback = InnertubeParsers.parseBrowseChannelSubscription(
        data,
        channelId: channelId,
        authenticated: true,
      );
      expect(parsedFallback.info.subscribed, isFalse);
    });
  });

  group('InnertubeClient channel subscription API', () {
    test('returns authenticated=false without throwing when cookies unavailable', () async {
      final fetcher = InnertubeClient(
        cookieProvider: FakeRefreshableCookieProvider(current: null),
        transport: (_, __, ___) async => throw StateError('should not call HTTP'),
      );
      addTearDown(fetcher.close);
      final info = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(info.authenticated, isFalse);
      expect(info.subscribed, isFalse);
    });

    test(
        'fetches with caching, forceRefresh, SAPISIDHASH, and cookie-refresh retry on 401/403/logged_in=0',
        () async {
      for (final mode in ['401', '403', 'logged_in_0']) {
        var browseCalls = 0;
        final provider = FakeRefreshableCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
        );
        final fetcher = InnertubeClient(
          cookieProvider: provider,
          transport: (uri, headers, body) async {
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
        addTearDown(fetcher.close);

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

    test('setChannelSubscription posts cached or default params and retries on auth failure',
        () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      var subCalls = 0;
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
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
      addTearDown(fetcher.close);

      // Prime cache with custom params.
      await fetcher.fetchChannelSubscriptionStatus(channelId);
      await fetcher.setChannelSubscription(channelId, subscribed: true);
      expect(provider.refreshCalls, 1);
      final subReq = requests.last;
      expect(subReq.uri.toString(),
          'https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false');
      expect(subReq.headers['Referer'], 'https://www.youtube.com/channel/$channelId');
      expect(subReq.body['channelIds'], [channelId]);
      expect(subReq.body['params'], 'CUSTOM_SUB');

      // Cache updated to subscribed=true.
      final afterSub = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(afterSub.subscribed, isTrue);

      // Unsubscribe uses cached custom unsubscribe params.
      await fetcher.setChannelSubscription(channelId, subscribed: false);
      final unsubReq = requests.last;
      expect(unsubReq.uri.toString(),
          'https://www.youtube.com/youtubei/v1/subscription/unsubscribe?prettyPrint=false');
      expect(unsubReq.body['params'], 'CUSTOM_UNSUB');

      // Default params used when channel was never browsed.
      const unseenId = 'UC0000000000000000000001';
      await fetcher.setChannelSubscription(unseenId, subscribed: true);
      expect(requests.last.body['params'], 'EgIIAhgA');
      await fetcher.setChannelSubscription(unseenId, subscribed: false);
      expect(requests.last.body['params'], 'CgIIAhgA');
    });

    test('stale in-flight GET does not overwrite newer setChannelSubscription cache entry',
        () async {
      final getStarted = Completer<void>();
      final getCompleter = Completer<({int statusCode, String body})>();
      addTearDown(() {
        if (!getCompleter.isCompleted) {
          getCompleter.complete((statusCode: 200, body: '{}'));
        }
      });
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            if (!getStarted.isCompleted) getStarted.complete();
            return getCompleter.future;
          }
          return (statusCode: 200, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final getFuture = fetcher.fetchChannelSubscriptionStatus(channelId);
      await getStarted.future;
      await fetcher.setChannelSubscription(channelId, subscribed: true);

      getCompleter.complete((
        statusCode: 200,
        body: jsonEncode(_modernChannelBrowse(channelId: channelId, subscribed: false)),
      ));
      await getFuture;

      final after = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(after.subscribed, isTrue);
    });

    test(
        'mutation-gen eviction rejects stale in-flight GET and preserves caching for fresh channels',
        () async {
      final getStarted = Completer<void>();
      final getCompleter = Completer<({int statusCode, String body})>();
      final browseCallsByChannel = <String, int>{};
      addTearDown(() {
        if (!getCompleter.isCompleted) {
          getCompleter.complete((statusCode: 200, body: '{}'));
        }
      });
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/browse')) {
            final ch = (jsonDecode(body) as Map<String, dynamic>)['browseId'] as String;
            final count = (browseCallsByChannel[ch] ?? 0) + 1;
            browseCallsByChannel[ch] = count;
            if (ch == channelId && count == 1) {
              if (!getStarted.isCompleted) getStarted.complete();
              return getCompleter.future;
            }
            return (
              statusCode: 200,
              body: jsonEncode(_modernChannelBrowse(channelId: ch, subscribed: true)),
            );
          }
          return (statusCode: 200, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final staleGet = fetcher.fetchChannelSubscriptionStatus(channelId);
      await getStarted.future;
      await fetcher.setChannelSubscription(channelId, subscribed: true);
      for (var i = 0; i < 260; i++) {
        await fetcher.setChannelSubscription('UCflood$i', subscribed: true);
      }

      getCompleter.complete((
        statusCode: 200,
        body: jsonEncode(_modernChannelBrowse(channelId: channelId, subscribed: false)),
      ));
      await staleGet;

      final after = await fetcher.fetchChannelSubscriptionStatus(channelId);
      expect(after.subscribed, isTrue);
      expect(browseCallsByChannel[channelId], 2);

      const freshId = 'UC0000000000000000000099';
      await fetcher.fetchChannelSubscriptionStatus(freshId);
      await fetcher.fetchChannelSubscriptionStatus(freshId);
      expect(browseCallsByChannel[freshId], 1);
    });

    test('setChannelSubscription preserves fresher concurrent params populated mid-flight',
        () async {
      final subStarted = Completer<void>();
      final subGate = Completer<void>();
      addTearDown(() {
        if (!subGate.isCompleted) subGate.complete();
      });
      final submittedParams = <String>[];
      final provider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          final decoded = jsonDecode(body) as Map<String, dynamic>;
          if (uri.path.endsWith('/subscription/subscribe')) {
            submittedParams.add(decoded['params'] as String);
            if (!subStarted.isCompleted) subStarted.complete();
            await subGate.future;
            return (statusCode: 200, body: '{}');
          }
          if (uri.path.endsWith('/subscription/unsubscribe')) {
            submittedParams.add(decoded['params'] as String);
            return (statusCode: 200, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(_modernChannelBrowse(
              channelId: channelId,
              subscribed: true,
              unsubscribeParams: 'FRESH_UNSUB_TOKEN',
            )),
          );
        },
      );
      addTearDown(fetcher.close);

      final subFuture = fetcher.setChannelSubscription(channelId, subscribed: true);
      await subStarted.future;
      // Concurrent forceRefresh populates fresh unsubscribe params before mutation finishes.
      await fetcher.fetchChannelSubscriptionStatus(channelId, forceRefresh: true);
      subGate.complete();
      await subFuture;

      await fetcher.setChannelSubscription(channelId, subscribed: false);
      expect(submittedParams.last, 'FRESH_UNSUB_TOKEN');
    });
  });
}
