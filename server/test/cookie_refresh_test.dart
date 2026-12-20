import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _StaticCookieProvider implements YouTubeCookieProvider {
  final YouTubeCookieSnapshot? snapshot;
  _StaticCookieProvider(this.snapshot);

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async => snapshot;
}

class _RefreshableCookieProvider implements RefreshableYouTubeCookieProvider {
  YouTubeCookieSnapshot current;
  final YouTubeCookieSnapshot? refreshed;
  int getCalls = 0;
  int refreshCalls = 0;
  final List<YouTubeCookieSnapshot?> staleSeen = [];

  _RefreshableCookieProvider({
    required this.current,
    this.refreshed,
  });

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async {
    getCalls++;
    return current;
  }

  @override
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot}) async {
    refreshCalls++;
    staleSeen.add(staleSnapshot);
    final next = refreshed;
    if (next != null) {
      current = next;
    }
    return next;
  }
}

class _DummyYtDlpRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async =>
      throw UnimplementedError();
}

Map<String, dynamic> _loggedInContext(String value) => {
      'responseContext': {
        'serviceTrackingParams': [
          {
            'service': 'GFEEDBACK',
            'params': [
              {'key': 'logged_in', 'value': value},
            ],
          },
        ],
      },
    };

Map<String, dynamic> _lockupVideoItem({
  required String videoId,
  required String title,
}) =>
    {
      'lockupViewModel': {
        'contentId': videoId,
        'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
        'metadata': {
          'lockupMetadataViewModel': {
            'title': {'content': title},
            'metadata': {
              'contentMetadataViewModel': {
                'metadataRows': [
                  {
                    'metadataParts': [
                      {'text': {'content': 'Test Channel'}},
                    ],
                  },
                ],
              },
            },
          },
        },
        'contentImage': {
          'thumbnailViewModel': {
            'image': {
              'sources': [
                {'url': 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg'},
              ],
            },
            'overlays': [
              {
                'thumbnailBottomOverlayViewModel': {
                  'badges': [
                    {
                      'thumbnailBadgeViewModel': {
                        'text': '4:20',
                        'badgeStyle': 'THUMBNAIL_OVERLAY_BADGE_STYLE_DEFAULT',
                      },
                    },
                  ],
                },
              },
            ],
          },
        },
      },
    };

Map<String, dynamic> _lockupPlaylistItem({
  required String playlistId,
  required String title,
}) =>
    {
      'lockupViewModel': {
        'contentId': playlistId,
        'contentType': 'LOCKUP_CONTENT_TYPE_PLAYLIST',
        'metadata': {
          'lockupMetadataViewModel': {
            'title': {'content': title},
            'metadata': {
              'contentMetadataViewModel': {
                'metadataRows': [
                  {
                    'metadataParts': [
                      {'text': {'content': 'Private'}},
                    ],
                  },
                ],
              },
            },
          },
        },
        'contentImage': {
          'collectionThumbnailViewModel': {
            'primaryThumbnail': {
              'thumbnailViewModel': {
                'image': {
                  'sources': [
                    {'url': 'https://i.ytimg.com/vi/p1/hqdefault.jpg'},
                  ],
                },
                'overlays': [
                  {
                    'thumbnailOverlayBadgeViewModel': {
                      'thumbnailBadges': [
                        {
                          'thumbnailBadgeViewModel': {'text': '5 videos'},
                        },
                      ],
                    },
                  },
                ],
              },
            },
          },
        },
      },
    };

Map<String, dynamic> _gridBrowseResponse(List<dynamic> items, {required String loggedIn}) => {
      ..._loggedInContext(loggedIn),
      'contents': {
        'twoColumnBrowseResultsRenderer': {
          'tabs': [
            {
              'tabRenderer': {
                'selected': true,
                'content': {
                  'richGridRenderer': {'contents': items},
                },
              },
            },
          ],
        },
      },
    };

Map<String, dynamic> _sectionBrowseResponse(List<dynamic> items, {required String loggedIn}) => {
      ..._loggedInContext(loggedIn),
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
                        'itemSectionRenderer': {'contents': items},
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

Map<String, dynamic> _playlistVideosResponse(String videoId, {required String loggedIn}) => {
      ..._loggedInContext(loggedIn),
      'header': {
        'playlistHeaderRenderer': {
          'title': {'simpleText': 'Watch later'},
          'numVideosText': {'simpleText': '1 video'},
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
                                      'videoId': videoId,
                                      'title': {
                                        'runs': [
                                          {'text': 'Saved Video'},
                                        ],
                                      },
                                      'shortBylineText': {
                                        'runs': [
                                          {'text': 'Chan'},
                                        ],
                                      },
                                      'lengthText': {'simpleText': '3:00'},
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
  group('InnertubeRelatedVideosFetcher.isUnauthenticatedResponse', () {
    test('returns true when logged_in is 0', () {
      expect(
        InnertubeRelatedVideosFetcher.isUnauthenticatedResponse(_loggedInContext('0')),
        isTrue,
      );
    });

    test('returns false when logged_in is 1', () {
      expect(
        InnertubeRelatedVideosFetcher.isUnauthenticatedResponse(_loggedInContext('1')),
        isFalse,
      );
    });

    test('returns false when responseContext or logged_in is absent', () {
      expect(InnertubeRelatedVideosFetcher.isUnauthenticatedResponse({}), isFalse);
      expect(
        InnertubeRelatedVideosFetcher.isUnauthenticatedResponse({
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
        InnertubeRelatedVideosFetcher.isUnauthenticatedResponse({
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
          InnertubeRelatedVideosFetcher.isUnauthenticatedResponse({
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
    test('forces re-extraction when staleSnapshot matches cached snapshot and bypasses TTL', () async {
      var calls = 0;
      final provider = ProcessYouTubeCookieProvider(
        ttl: const Duration(minutes: 15),
        processRunnerOverride: (exe, args) async {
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
        processRunnerOverride: (exe, args) async {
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
      final completer = Completer<ProcessResult>();
      final provider = ProcessYouTubeCookieProvider(
        ttl: const Duration(minutes: 15),
        processRunnerOverride: (exe, args) async {
          calls++;
          if (calls == 1) {
            return ProcessResult(
              1,
              0,
              jsonEncode({'cookieHeader': 'SID=old', 'sapisid': 's1', 'userAgent': 'UA'}),
              '',
            );
          }
          return completer.future;
        },
      );

      final s1 = await provider.getCookies();
      expect(s1?.cookieHeader, 'SID=old');

      final r1 = provider.refreshCookies(staleSnapshot: s1);
      final r2 = provider.refreshCookies(staleSnapshot: s1);
      await Future<void>.delayed(const Duration(milliseconds: 10));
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
  });

  group('InnertubeRelatedVideosFetcher automatic cookie refresh', () {
    test('refreshes cookies and retries once on logged_in=0 for subscriptions, history, and recommendations', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');

      for (final mode in ['subs', 'history', 'recs']) {
        final provider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
        final seenCookies = <String?>[];
        final fetcher = InnertubeRelatedVideosFetcher(
          cookieProvider: provider,
          transportOverride: (uri, headers, body) async {
            seenCookies.add(headers['Cookie']);
            if (headers['Cookie'] == 'SID=old') {
              return (
                statusCode: 200,
                body: jsonEncode(
                  mode == 'history'
                      ? _sectionBrowseResponse(const [], loggedIn: '0')
                      : _gridBrowseResponse(const [], loggedIn: '0'),
                ),
              );
            }
            return (
              statusCode: 200,
              body: jsonEncode(
                mode == 'history'
                    ? _sectionBrowseResponse(
                        [_lockupVideoItem(videoId: 'v_$mode', title: 'Fresh $mode')],
                        loggedIn: '1',
                      )
                    : _gridBrowseResponse(
                        [
                          {
                            'richItemRenderer': {
                              'content': _lockupVideoItem(videoId: 'v_$mode', title: 'Fresh $mode'),
                            },
                          },
                        ],
                        loggedIn: '1',
                      ),
              ),
            );
          },
        );

        final videos = switch (mode) {
          'subs' => await fetcher.fetchSubscriptions(limit: 10),
          'history' => await fetcher.fetchHistory(limit: 10),
          _ => await fetcher.fetchRecommendations(limit: 10),
        };

        expect(videos.map((v) => v.id).toList(), ['v_$mode'], reason: mode);
        expect(provider.refreshCalls, 1, reason: mode);
        expect(identical(provider.staleSeen.single, oldSnap), isTrue, reason: mode);
        expect(seenCookies, ['SID=old', 'SID=new'], reason: mode);
      }
    });

    test('refreshes cookies and retries once on HTTP 401 for playlists and playlist videos', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');

      // Playlists
      final plProvider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final plFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: plProvider,
        transportOverride: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 401, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(
              _gridBrowseResponse(
                [
                  {
                    'richItemRenderer': {
                      'content': _lockupPlaylistItem(playlistId: 'WL', title: 'Watch later'),
                    },
                  },
                ],
                loggedIn: '1',
              ),
            ),
          );
        },
      );
      final playlists = await plFetcher.fetchPlaylists(limit: 10);
      expect(playlists.map((p) => p.id).toList(), ['WL']);
      expect(plProvider.refreshCalls, 1);

      // Playlist videos
      final pvProvider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final pvFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: pvProvider,
        transportOverride: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 401, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(_playlistVideosResponse('pv1', loggedIn: '1')),
          );
        },
      );
      final pvData = await pvFetcher.fetchPlaylistVideos('WL', limit: 10);
      expect(pvData.videos.map((v) => v.id).toList(), ['pv1']);
      expect(pvProvider.refreshCalls, 1);
    });

    test('stops after one retry and throws StateError on persistent logged_in=0', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      var httpCalls = 0;

      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 200, body: jsonEncode(_gridBrowseResponse(const [], loggedIn: '0')));
        },
      );

      await expectLater(fetcher.fetchSubscriptions(limit: 10), throwsA(isA<StateError>()));
      expect(httpCalls, 2);
      expect(provider.refreshCalls, 1);
    });

    test('stops after one retry and throws HttpException on persistent HTTP 401', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      var httpCalls = 0;

      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 401, body: '{}');
        },
      );

      await expectLater(fetcher.fetchPlaylists(limit: 10), throwsA(isA<HttpException>()));
      expect(httpCalls, 2);
      expect(provider.refreshCalls, 1);
    });

    test('throws StateError on logged_in=0 when provider is not refreshable', () async {
      final provider = _StaticCookieProvider(
        YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'sap'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async =>
            (statusCode: 200, body: jsonEncode(_sectionBrowseResponse(const [], loggedIn: '0'))),
      );

      await expectLater(fetcher.fetchHistory(limit: 10), throwsA(isA<StateError>()));
    });

    test('refreshes cookies and retries once on HTTP 403', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final newSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new_sap');
      final provider = _RefreshableCookieProvider(current: oldSnap, refreshed: newSnap);
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          if (headers['Cookie'] == 'SID=old') {
            return (statusCode: 403, body: '{}');
          }
          return (
            statusCode: 200,
            body: jsonEncode(
              _gridBrowseResponse(
                [
                  {
                    'richItemRenderer': {
                      'content': _lockupPlaylistItem(playlistId: 'WL', title: 'Watch later'),
                    },
                  },
                ],
                loggedIn: '1',
              ),
            ),
          );
        },
      );

      final playlists = await fetcher.fetchPlaylists(limit: 10);
      expect(playlists.map((p) => p.id).toList(), ['WL']);
      expect(provider.refreshCalls, 1);
    });

    test('skips retry and throws original error when refreshCookies returns null', () async {
      final oldSnap = YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old_sap');
      final provider = _RefreshableCookieProvider(current: oldSnap, refreshed: null);
      var httpCalls = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 200, body: jsonEncode(_gridBrowseResponse(const [], loggedIn: '0')));
        },
      );

      await expectLater(fetcher.fetchSubscriptions(limit: 10), throwsA(isA<StateError>()));
      expect(httpCalls, 1);
      expect(provider.refreshCalls, 1);
    });

    test('throws HttpException without retry on HTTP 401 for non-refreshable provider', () async {
      final provider = _StaticCookieProvider(
        YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'sap'),
      );
      var httpCalls = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: provider,
        transportOverride: (uri, headers, body) async {
          httpCalls++;
          return (statusCode: 401, body: '{}');
        },
      );

      await expectLater(fetcher.fetchPlaylists(limit: 10), throwsA(isA<HttpException>()));
      expect(httpCalls, 1);
    });
  });

  group('MyouProxyServer empty browse cache avoidance', () {
    test('does not cache empty browse responses but caches non-empty ones', () async {
      var subCalls = 0;
      var histCalls = 0;
      var plCalls = 0;
      var pvCalls = 0;

      const sampleVideo = RecommendedVideo(
        id: 'v1',
        title: 'Fresh Video',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );
      const samplePlaylist = PlaylistSummary(
        id: 'WL',
        title: 'Watch later',
        subtitle: 'Private',
      );

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
        subscriptionsFetcher: ({required int limit}) async =>
            ++subCalls == 1 ? const [] : const [sampleVideo],
        historyFetcher: ({required int limit}) async =>
            ++histCalls == 1 ? const [] : const [sampleVideo],
        playlistsFetcher: ({required int limit}) async =>
            ++plCalls == 1 ? const [] : const [samplePlaylist],
        playlistVideosFetcher: (playlistId, {required int limit}) async => PlaylistVideosData(
          playlistId: playlistId,
          title: 'Watch later',
          videos: ++pvCalls == 1 ? const [] : const [sampleVideo],
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      // Subscriptions: empty is NOT cached, non-empty IS cached.
      final subEmpty = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      final subFresh = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      final subCached = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      expect(subEmpty['status'], 200);
      expect(subEmpty['body']['videos'], isEmpty);
      expect(subFresh['status'], 200);
      expect(subFresh['body']['videos'], hasLength(1));
      expect(subCached['status'], 200);
      expect(subCached['body']['cached'], isTrue);
      expect(subCalls, 2);

      // History
      final histEmpty = await _getJson(Uri.parse('$base/api/history?limit=10'));
      final histFresh = await _getJson(Uri.parse('$base/api/history?limit=10'));
      final histCached = await _getJson(Uri.parse('$base/api/history?limit=10'));
      expect(histEmpty['status'], 200);
      expect(histEmpty['body']['videos'], isEmpty);
      expect(histFresh['status'], 200);
      expect(histFresh['body']['videos'], hasLength(1));
      expect(histCached['status'], 200);
      expect(histCached['body']['cached'], isTrue);
      expect(histCalls, 2);

      // Playlists
      final plEmpty = await _getJson(Uri.parse('$base/api/playlists?limit=10'));
      final plFresh = await _getJson(Uri.parse('$base/api/playlists?limit=10'));
      final plCached = await _getJson(Uri.parse('$base/api/playlists?limit=10'));
      expect(plEmpty['status'], 200);
      expect(plEmpty['body']['playlists'], isEmpty);
      expect(plFresh['status'], 200);
      expect(plFresh['body']['playlists'], hasLength(1));
      expect(plCached['status'], 200);
      expect(plCached['body']['cached'], isTrue);
      expect(plCalls, 2);

      // Playlist videos
      final pvEmpty = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      final pvFresh = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      final pvCached = await _getJson(Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      expect(pvEmpty['status'], 200);
      expect(pvEmpty['body']['videos'], isEmpty);
      expect(pvFresh['status'], 200);
      expect(pvFresh['body']['videos'], hasLength(1));
      expect(pvCached['status'], 200);
      expect(pvCalls, 2);
    });

    test('returns 502 Bad Gateway when a browse fetcher throws HttpException', () async {
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _DummyYtDlpRunner(),
        subscriptionsFetcher: ({required int limit}) async =>
            throw const HttpException('Innertube /browse (FEsubscriptions) HTTP 429 (page=0)'),
        playlistsFetcher: ({required int limit}) async =>
            throw const HttpException('Innertube /browse (FEplaylist_aggregation) HTTP 401 (page=0)'),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final subResp = await _getJson(Uri.parse('$base/api/subscriptions?limit=10'));
      expect(subResp['status'], HttpStatus.badGateway);
      expect(subResp['body']['error'], contains('HTTP 429'));

      final plResp = await _getJson(Uri.parse('$base/api/playlists?limit=10'));
      expect(plResp['status'], HttpStatus.badGateway);
      expect(plResp['body']['error'], contains('HTTP 401'));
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

      final recParsed = InnertubeRelatedVideosFetcher.parseBrowseRecommendationsResponse(
        _gridBrowseResponse(
          [
            {'richItemRenderer': {'content': shortVr}},
            {'richItemRenderer': {'content': regularVr}},
          ],
          loggedIn: '1',
        ),
      );
      expect(recParsed.videos.map((v) => v.id).toList(), ['regular_vr']);

      final histParsed = InnertubeRelatedVideosFetcher.parseBrowseHistoryResponse(
        _sectionBrowseResponse([shortVr, regularVr], loggedIn: '1'),
      );
      expect(histParsed.videos.map((v) => v.id).toList(), ['regular_vr']);
    });
  });
}
