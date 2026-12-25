import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

Map<String, dynamic> _sectionBrowseResponse(
  List<Map<String, dynamic>> items, {
  required String loggedIn,
}) =>
    browseSectionResponse(
      [
        {
          'itemSectionRenderer': {'contents': items},
        },
      ],
      loggedIn: loggedIn,
    );

Map<String, dynamic> _playlistVideosResponse(String videoId, {required String loggedIn}) =>
    browseSectionResponse(
      [
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'playlistVideoListRenderer': {
                  'contents': [
                    playlistVideoItem(
                      videoId: videoId,
                      title: 'Saved Video',
                      channel: 'Chan',
                      lengthText: '3:00',
                    ),
                  ],
                },
              },
            ],
          },
        },
      ],
      loggedIn: loggedIn,
      header: {
        'playlistHeaderRenderer': {
          'title': {'simpleText': 'Watch later'},
          'numVideosText': {'simpleText': '1 video'},
        },
      },
    );

void main() {
  group('InnertubeParsers.isUnauthenticatedResponse', () {
    test('returns true when logged_in is 0', () {
      expect(
        InnertubeParsers.isUnauthenticatedResponse(
          loggedInResponseContext('0', service: 'GFEEDBACK'),
        ),
        isTrue,
      );
    });

    test('returns false when logged_in is 1', () {
      expect(
        InnertubeParsers.isUnauthenticatedResponse(
          loggedInResponseContext('1', service: 'GFEEDBACK'),
        ),
        isFalse,
      );
    });

    test('returns false when responseContext or logged_in is absent', () {
      expect(InnertubeParsers.isUnauthenticatedResponse({}), isFalse);
      expect(
        InnertubeParsers.isUnauthenticatedResponse({
          'responseContext': {
            'serviceTrackingParams': [
              {
                'service': 'GFEEDBACK',
                'params': [
                  {'key': 'other', 'value': '0'},
                ],
              },
            ],
          },
        }),
        isFalse,
      );
    });

    test('returns false when logged_in has both 0 and 1 across services', () {
      expect(
        InnertubeParsers.isUnauthenticatedResponse({
          'responseContext': {
            'serviceTrackingParams': [
              {
                'service': 'SVC_A',
                'params': [
                  {'key': 'logged_in', 'value': '0'},
                ],
              },
              {
                'service': 'SVC_B',
                'params': [
                  {'key': 'logged_in', 'value': '1'},
                ],
              },
            ],
          },
        }),
        isFalse,
      );
    });

    test('returns false when logged_in value is null, empty, or unexpected', () {
      for (final val in [null, '', 'unknown']) {
        expect(
          InnertubeParsers.isUnauthenticatedResponse({
            'responseContext': {
              'serviceTrackingParams': [
                {
                  'service': 'GFEEDBACK',
                  'params': [
                    {'key': 'logged_in', 'value': val},
                  ],
                },
              ],
            },
          }),
          isFalse,
          reason: 'value=$val',
        );
      }
    });
  });

  group('ProcessYouTubeCookieProvider.refreshCookies', () {
    test('forces re-extraction when staleSnapshot matches cached snapshot and bypasses TTL',
        () async {
      var calls = 0;
      final provider = ProcessYouTubeCookieProvider(
        ttl: const Duration(minutes: 15),
        processRunner: (exe, args) async {
          calls++;
          return ProcessResult(
            1,
            0,
            jsonEncode({
              'cookieHeader': 'SID=s$calls; SAPISID=sap$calls',
              'sapisid': 'sap$calls',
              'userAgent': 'UA',
            }),
            '',
          );
        },
      );

      final s1 = await provider.getCookies();
      expect(s1?.cookieHeader, 'SID=s1; SAPISID=sap1');
      expect(calls, 1);

      final s2 = await provider.refreshCookies(staleSnapshot: s1);
      expect(s2?.cookieHeader, 'SID=s2; SAPISID=sap2');
      expect(calls, 2);

      // Calling refreshCookies with an older snapshot returns the newer cached one without re-running.
      final s3 = await provider.refreshCookies(staleSnapshot: s1);
      expect(identical(s3, s2), isTrue);
      expect(calls, 2);

      // Calling refreshCookies with null always forces re-extraction.
      final s4 = await provider.refreshCookies();
      expect(s4?.cookieHeader, 'SID=s3; SAPISID=sap3');
      expect(calls, 3);
    });

    test('bypasses failure cooldown when refreshCookies is called', () async {
      var calls = 0;
      final provider = ProcessYouTubeCookieProvider(
        failureCooldown: const Duration(minutes: 5),
        processRunner: (exe, args) async {
          calls++;
          if (calls == 1) {
            return ProcessResult(1, 1, '', 'temporary error');
          }
          return ProcessResult(
            1,
            0,
            jsonEncode({
              'cookieHeader': 'SID=recovered',
              'sapisid': 'sap',
              'userAgent': 'UA',
            }),
            '',
          );
        },
      );

      expect(await provider.getCookies(), isNull);
      expect(calls, 1);

      final refreshed = await provider.refreshCookies();
      expect(refreshed?.cookieHeader, 'SID=recovered');
      expect(calls, 2);
    });

    test('coalesces concurrent refreshCookies calls into one extraction', () async {
      var calls = 0;
      final refreshEntered = Completer<void>();
      final completer = Completer<ProcessResult>();
      addTearDown(() {
        if (!completer.isCompleted) {
          completer.complete(ProcessResult(1, 0, '{}', ''));
        }
      });
      final provider = ProcessYouTubeCookieProvider(
        ttl: const Duration(minutes: 15),
        processRunner: (exe, args) async {
          calls++;
          if (calls == 1) {
            return ProcessResult(
              1,
              0,
              jsonEncode({'cookieHeader': 'SID=old', 'sapisid': 's1', 'userAgent': 'UA'}),
              '',
            );
          }
          if (!refreshEntered.isCompleted) refreshEntered.complete();
          return completer.future;
        },
      );

      final s1 = await provider.getCookies();
      expect(s1?.cookieHeader, 'SID=old');

      final r1 = provider.refreshCookies(staleSnapshot: s1);
      final r2 = provider.refreshCookies(staleSnapshot: s1);
      await refreshEntered.future;
      await pumpEventQueue();
      completer.complete(
        ProcessResult(
          1,
          0,
          jsonEncode({'cookieHeader': 'SID=new', 'sapisid': 's2', 'userAgent': 'UA'}),
          '',
        ),
      );
      final results = await Future.wait([r1, r2]);
      expect(calls, 2);
      expect(results[0]?.cookieHeader, 'SID=new');
      expect(results[1]?.cookieHeader, 'SID=new');
    });

    Future<
        ({
          ProcessYouTubeCookieProvider provider,
          Future<YouTubeCookieSnapshot?> staleFetch,
          Completer<ProcessResult> staleCompleter,
          int Function() calls,
        })> startStaleCookieFetch(String freshSid) async {
      var calls = 0;
      final staleEntered = Completer<void>();
      final staleCompleter = Completer<ProcessResult>();
      addTearDown(() {
        if (!staleCompleter.isCompleted) {
          staleCompleter.complete(ProcessResult(1, 1, '', 'cleanup'));
        }
      });
      final provider = ProcessYouTubeCookieProvider(
        ttl: const Duration(minutes: 15),
        failureCooldown: const Duration(minutes: 5),
        processRunner: (exe, args) async {
          calls++;
          if (calls == 1) {
            if (!staleEntered.isCompleted) staleEntered.complete();
            return staleCompleter.future;
          }
          return ProcessResult(
            1,
            0,
            jsonEncode(
                {'cookieHeader': 'SID=$freshSid', 'sapisid': 's_$freshSid', 'userAgent': 'UA'}),
            '',
          );
        },
      );
      final staleFetch = provider.getCookies();
      await staleEntered.future;
      await pumpEventQueue();
      return (
        provider: provider,
        staleFetch: staleFetch,
        staleCompleter: staleCompleter,
        calls: () => calls,
      );
    }

    test('stale failed getCookies completion cannot arm cooldown or disturb refresh', () async {
      final ctx = await startStaleCookieFetch('fresh');
      final refreshed = await ctx.provider.refreshCookies();
      expect(refreshed?.cookieHeader, 'SID=fresh');
      expect(ctx.calls(), 2);

      ctx.staleCompleter.complete(ProcessResult(1, 1, '', 'stale failure'));
      expect(await ctx.staleFetch, isNull);
      expect((await ctx.provider.getCookies())?.cookieHeader, 'SID=fresh');
      expect(ctx.calls(), 2);
    });

    test('stale succeeded getCookies completion cannot overwrite newer refresh', () async {
      final ctx = await startStaleCookieFetch('newer');
      final newer = await ctx.provider.refreshCookies();
      expect(newer?.cookieHeader, 'SID=newer');

      ctx.staleCompleter.complete(
        ProcessResult(
          1,
          0,
          jsonEncode({'cookieHeader': 'SID=stale', 'sapisid': 's_old', 'userAgent': 'UA'}),
          '',
        ),
      );
      expect((await ctx.staleFetch)?.cookieHeader, 'SID=stale');
      expect((await ctx.provider.getCookies())?.cookieHeader, 'SID=newer');
      expect(ctx.calls(), 2);
    });
  });

  group('InnertubeClient automatic cookie refresh', () {
    test(
        'refreshes cookies and retries once on logged_in=0 for subscriptions, history, and recommendations',
        () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');

      for (final mode in ['subs', 'history', 'recs']) {
        final provider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
        final seenCookies = <String?>[];
        final fetcher = InnertubeClient(
          cookieProvider: provider,
          transport: (uri, headers, body) async {
            seenCookies.add(headers['Cookie']);
            if (headers['Cookie'] == 'SID=old') {
              return (
                statusCode: 200,
                body: jsonEncode(
                  mode == 'history'
                      ? _sectionBrowseResponse(const [], loggedIn: '0')
                      : browseGridResponse(const [], loggedIn: '0'),
                ),
              );
            }
            return (
              statusCode: 200,
              body: jsonEncode(
                mode == 'history'
                    ? _sectionBrowseResponse(
                        [
                          lockupVideoItem(
                              videoId: 'v_$mode',
                              title: 'Fresh $mode',
                              channel: 'Test Channel',
                              duration: '4:20',
                              badgeStyle: 'THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT',
                              includeChannelBrowseEndpoint: false)
                        ],
                        loggedIn: '1',
                      )
                    : browseGridResponse(
                        [
                          {
                            'richItemRenderer': {
                              'content': lockupVideoItem(
                                  videoId: 'v_$mode',
                                  title: 'Fresh $mode',
                                  channel: 'Test Channel',
                                  duration: '4:20',
                                  badgeStyle: 'THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT',
                                  includeChannelBrowseEndpoint: false),
                            },
                          },
                        ],
                        loggedIn: '1',
                      ),
              ),
            );
          },
        );
        addTearDown(fetcher.close);

        final videos = switch (mode) {
          'subs' => await fetcher.browse.fetchSubscriptions(limit: 10),
          'history' => await fetcher.browse.fetchHistory(limit: 10),
          _ => await fetcher.browse.fetchRecommendations(limit: 10),
        };

        expect(videos.map((v) => v.id).toList(), ['v_$mode'], reason: mode);
        expect(provider.refreshCalls, 1, reason: mode);
        expect(identical(provider.staleSeen.single, oldSnap), isTrue, reason: mode);
        expect(seenCookies, ['SID=old', 'SID=new'], reason: mode);
      }
    });

    test('refreshes cookies and retries once on HTTP 401 for playlists and playlist videos',
        () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');

      // Playlists
      final plProvider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final plFetcher = InnertubeClient(
        cookieProvider: plProvider,
        transport: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 401, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(
              browseGridResponse(
                [
                  {
                    'richItemRenderer': {
                      'content': lockupPlaylistItem(
                          playlistId: 'WL',
                          title: 'Watch later',
                          countText: '5 videos',
                          metadataRows: const [
                            {
                              'metadataParts': [
                                {
                                  'text': {'content': 'Private'}
                                }
                              ]
                            }
                          ]),
                    },
                  },
                ],
                loggedIn: '1',
              ),
            ),
          );
        },
      );
      addTearDown(plFetcher.close);
      final playlists = await plFetcher.browse.fetchPlaylists(limit: 10);
      expect(playlists.map((p) => p.id).toList(), ['WL']);
      expect(plProvider.refreshCalls, 1);

      // Playlist videos
      final pvProvider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final pvFetcher = InnertubeClient(
        cookieProvider: pvProvider,
        transport: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 401, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(_playlistVideosResponse('pv1', loggedIn: '1')),
          );
        },
      );
      addTearDown(pvFetcher.close);
      final pvData = await pvFetcher.browse.fetchPlaylistVideos('WL', limit: 10);
      expect(pvData.videos.map((v) => v.id).toList(), ['pv1']);
      expect(pvProvider.refreshCalls, 1);
    });

    test('stops after one retry and throws StateError on persistent logged_in=0', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      var httpCalls = 0;

      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 200, body: jsonEncode(browseGridResponse(const [], loggedIn: '0')));
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.browse.fetchSubscriptions(limit: 10),
        throwsA(isA<StateError>()),
      );
      expect(httpCalls, 2);
      expect(provider.refreshCalls, 1);
    });

    test('stops after one retry and throws HttpException on persistent HTTP 401', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      var httpCalls = 0;

      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 401, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.browse.fetchPlaylists(limit: 10),
        throwsA(isA<HttpException>()),
      );
      expect(httpCalls, 2);
      expect(provider.refreshCalls, 1);
    });

    test('throws StateError on logged_in=0 when provider is not refreshable', () async {
      final provider = FakeCookieProvider(
        YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'sap'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async =>
            (statusCode: 200, body: jsonEncode(_sectionBrowseResponse(const [], loggedIn: '0'))),
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.browse.fetchHistory(limit: 10),
        throwsA(isA<StateError>()),
      );
    });

    test('refreshes cookies and retries once on HTTP 403', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = FakeRefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 403, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(
              browseGridResponse(
                [
                  {
                    'richItemRenderer': {
                      'content': lockupPlaylistItem(
                          playlistId: 'WL',
                          title: 'Watch later',
                          countText: '5 videos',
                          metadataRows: const [
                            {
                              'metadataParts': [
                                {
                                  'text': {'content': 'Private'}
                                }
                              ]
                            }
                          ]),
                    },
                  },
                ],
                loggedIn: '1',
              ),
            ),
          );
        },
      );
      addTearDown(fetcher.close);

      final playlists = await fetcher.browse.fetchPlaylists(limit: 10);
      expect(playlists.map((p) => p.id).toList(), ['WL']);
      expect(provider.refreshCalls, 1);
    });

    test('skips retry and throws original error when refreshCookies returns null', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final provider = FakeRefreshableCookieProvider(
          preserveCurrentWhenRefreshedNull: true, current: oldSnap, refreshed: null);
      var httpCalls = 0;
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 200, body: jsonEncode(browseGridResponse(const [], loggedIn: '0')));
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.browse.fetchSubscriptions(limit: 10),
        throwsA(isA<StateError>()),
      );
      expect(httpCalls, 1);
      expect(provider.refreshCalls, 1);
    });

    test('throws HttpException without retry on HTTP 401 for non-refreshable provider', () async {
      final provider = FakeCookieProvider(
        YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'sap'),
      );
      var httpCalls = 0;
      final fetcher = InnertubeClient(
        cookieProvider: provider,
        transport: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 401, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.browse.fetchPlaylists(limit: 10),
        throwsA(isA<HttpException>()),
      );
      expect(httpCalls, 1);
    });
  });
}
