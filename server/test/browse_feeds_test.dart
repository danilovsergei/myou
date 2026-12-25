import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/watch_progress_reporter.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/fake_watch_session_extractor.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('InnertubeClient browse methods', () {
    test('throw StateError when cookies are unavailable', () async {
      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(null),
      );
      addTearDown(fetcher.close);
      await expectLater(() => fetcher.browse.fetchSubscriptions(limit: 5), throwsStateError);
      await expectLater(() => fetcher.browse.fetchHistory(limit: 5), throwsStateError);
      await expectLater(() => fetcher.browse.fetchPlaylists(limit: 5), throwsStateError);
      await expectLater(() => fetcher.browse.fetchPlaylistVideos('WL', limit: 5), throwsStateError);
    });

    test(
        'paginates continuation, prefixes VL once, and returns page-0 results if continuation fails',
        () async {
      final requestedBrowseIds = <String>[];
      var callCount = 0;
      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SAPISID=xyz', sapisid: 'xyz'),
        ),
        transport: (uri, headers, body) async {
          callCount++;
          final payload = jsonDecode(body) as Map<String, dynamic>;
          if (payload.containsKey('browseId')) {
            requestedBrowseIds.add(payload['browseId'] as String);
            return (
              statusCode: 200,
              body: jsonEncode(browseSectionResponse([
                {
                  'itemSectionRenderer': {
                    'contents': [
                      {
                        'playlistVideoListRenderer': {
                          'contents': [
                            playlistVideoItem(videoId: 'v1', title: 'One', lengthText: '1:00'),
                            continuationItem('NEXT'),
                          ],
                        },
                      },
                    ],
                  },
                },
              ], header: {
                'playlistHeaderRenderer': {
                  'title': {'simpleText': 'WL'}
                }
              })),
            );
          }
          return (statusCode: 500, body: 'boom');
        },
      );
      addTearDown(fetcher.close);

      final res = await fetcher.browse.fetchPlaylistVideos('WL', limit: 5);
      expect(requestedBrowseIds, ['VLWL']);
      expect(callCount, 2);
      expect(res.videos.map((v) => v.id).toList(), ['v1']);

      await fetcher.browse.fetchPlaylistVideos('VLPLabc', limit: 5);
      expect(requestedBrowseIds.last, 'VLPLabc');
    });
  });

  group('MyouProxyServer browse endpoints', () {
    test('caches /api/subscriptions and bypasses cache with refresh=1', () async {
      var subCalls = 0;
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
            subscriptions: ({required int limit}) async {
              subCalls++;
              return const [
                RecommendedVideo(
                  id: 's1',
                  title: 'Sub One',
                  channel: 'C',
                  thumbnailUrl: '',
                  durationSeconds: 60,
                  durationText: '1:00',
                ),
              ];
            },
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final sub1 = await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      final sub2 = await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      final sub3 =
          await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10&refresh=1'));
      expect(sub1.statusCode, 200);
      expect((sub1.json['videos'] as List).first['id'], 's1');
      expect(sub2.json['cached'], isTrue);
      expect(sub3.json['cached'], isFalse);
      expect(subCalls, 2);
    });

    test('caches /api/playlists and /api/playlists/<id>/videos', () async {
      var plCalls = 0;
      var pvCalls = 0;
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
            playlists: ({required int limit}) async {
              plCalls++;
              return const [
                PlaylistSummary(
                  id: 'WL',
                  title: 'Watch later',
                  subtitle: 'Private',
                  thumbnailUrl: '',
                  videoCountText: '1 video',
                ),
              ];
            },
            playlistVideos: (playlistId, {required int limit}) async {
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
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final pl1 = await requestJson('GET', Uri.parse('$base/api/playlists?limit=20'));
      final pl2 = await requestJson('GET', Uri.parse('$base/api/playlists?limit=20'));
      expect(pl1.statusCode, 200);
      expect((pl1.json['playlists'] as List).first['id'], 'WL');
      expect(pl2.json['cached'], isTrue);
      expect(plCalls, 1);

      final pv1 = await requestJson('GET', Uri.parse('$base/api/playlists/WL/videos?limit=20'));
      final pv2 = await requestJson('GET', Uri.parse('$base/api/playlists/WL/videos?limit=20'));
      expect(pv1.statusCode, 200);
      expect(pv1.json['playlistId'], 'WL');
      expect((pv1.json['videos'] as List).first['id'], 'p1');
      expect(pv2.statusCode, 200);
      expect(pv2.json['cached'], isTrue);
      expect(pvCalls, 1);
    });

    test('returns 400 for invalid playlist IDs and 404 for unknown playlist subpath', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
            playlistVideos: (playlistId, {required int limit}) async => PlaylistVideosData(
              playlistId: playlistId,
              title: 'Unused',
              subtitle: '',
              videos: const [],
            ),
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      expect(
        (await requestJson('GET', Uri.parse('$base/api/playlists/bad%20id!/videos'))).statusCode,
        400,
      );
      expect(
        (await requestJson('GET', Uri.parse('$base/api/playlists/VL/videos'))).statusCode,
        400,
      );
      expect(
        (await requestJson('GET', Uri.parse('$base/api/playlists/%ZZ/videos'))).statusCode,
        400,
      );
      expect(
        (await requestJson('GET', Uri.parse('$base/api/playlists/WL/other'))).statusCode,
        404,
      );
    });

    test('invalidates /api/history cache after watch-progress ping', () async {
      var histCalls = 0;
      final watchtimeLogged = Completer<void>();

      final histReporter = WatchProgressReporter(
        extractor: FakeWatchSessionExtractor(),
        pingTransport: (uri, headers) async => 204,
        logger: (msg) {
          if (msg.contains('watchtime ping') &&
              msg.contains('-> HTTP 204') &&
              !watchtimeLogged.isCompleted) {
            watchtimeLogged.complete();
          }
        },
      );
      addTearDown(histReporter.close);
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          watchProgressReporter: histReporter,
          browse: MyouBrowseFetchers(history: ({required int limit}) async {
            histCalls++;
            return const [
              RecommendedVideo(
                id: 'hist1',
                title: 'Hist One',
                channel: 'C',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ];
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final hist1 = await requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      final hist2 = await requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      expect(hist1.statusCode, 200);
      expect(hist2.json['cached'], isTrue);
      expect(histCalls, 1);

      final wpResp = await requestJson('POST', Uri.parse('$base/api/watch-progress/hist1'), body: {
        'sessionId': 'sess_1234',
        'event': 'pause',
        'st': 0,
        'et': 10,
        'positionSec': 10,
        'durationSec': 60,
      });
      expect(wpResp.statusCode, 202);
      await watchtimeLogged.future;

      final hist3 = await requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      expect(hist3.json['cached'], isFalse);
      expect(histCalls, 2);
    });

    test('refresh=1 bypasses stale in-flight history response', () async {
      var histFetchNum = 0;
      final firstHistStarted = Completer<void>();
      final firstHistGate = Completer<List<RecommendedVideo>>();
      addTearDown(() {
        if (!firstHistGate.isCompleted) firstHistGate.complete(const []);
      });
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(history: ({required int limit}) {
            if (++histFetchNum == 1) {
              if (!firstHistStarted.isCompleted) firstHistStarted.complete();
              return firstHistGate.future;
            }
            return Future.value(const [
              RecommendedVideo(
                id: 'new_h',
                title: 'New',
                channel: 'C',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
              ),
            ]);
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final f1 = requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      await firstHistStarted.future;
      final f2 = await requestJson('GET', Uri.parse('$base/api/history?limit=10&refresh=1'));
      expect((f2.json['videos'] as List).first['id'], 'new_h');
      firstHistGate.complete(const [
        RecommendedVideo(
          id: 'old_h',
          title: 'Old',
          channel: 'C',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      await f1;
      final cachedHist = await requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      expect((cachedHist.json['videos'] as List).first['id'], 'new_h');
      expect(cachedHist.json['cached'], isTrue);
    });

    test('watch-progress invalidates in-flight playlist videos cache', () async {
      var pvFetchNum = 0;
      final firstPvStarted = Completer<void>();
      final firstPvGate = Completer<PlaylistVideosData>();
      final watchPingLogged = Completer<void>();
      addTearDown(() {
        if (!firstPvGate.isCompleted) {
          firstPvGate.complete(const PlaylistVideosData(playlistId: 'WL', title: 'WL', videos: []));
        }
      });
      RecommendedVideo pvVideo(String id) => RecommendedVideo(
            id: id,
            title: 'PV',
            channel: 'C',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          );
      final pvReporter = WatchProgressReporter(
        extractor: FakeWatchSessionExtractor(),
        pingTransport: (uri, _) async => 204,
        logger: (msg) {
          if (msg.contains('watchtime ping') &&
              msg.contains('-> HTTP 204') &&
              !watchPingLogged.isCompleted) {
            watchPingLogged.complete();
          }
        },
      );
      addTearDown(pvReporter.close);
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          watchProgressReporter: pvReporter,
          browse: MyouBrowseFetchers(playlistVideos: (playlistId, {required int limit}) {
            if (++pvFetchNum == 1) {
              if (!firstPvStarted.isCompleted) firstPvStarted.complete();
              return firstPvGate.future;
            }
            return Future.value(
              PlaylistVideosData(playlistId: playlistId, title: 'WL', videos: [pvVideo('pv_new')]),
            );
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final pv1Future = requestJson('GET', Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      await firstPvStarted.future;
      final wpResp = await requestJson('POST', Uri.parse('$base/api/watch-progress/pv_old'), body: {
        'sessionId': 'sess_pv',
        'event': 'pause',
        'st': 0,
        'et': 10,
        'positionSec': 10,
        'durationSec': 60,
      });
      expect(wpResp.statusCode, 202);
      await watchPingLogged.future;
      firstPvGate.complete(
        PlaylistVideosData(playlistId: 'WL', title: 'WL', videos: [pvVideo('pv_old')]),
      );
      await pv1Future;
      final pv2 = await requestJson('GET', Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      expect((pv2.json['videos'] as List).first['id'], 'pv_new');
    });

    test('returns 503 when a browse fetcher throws StateError', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
              subscriptions: ({required int limit}) async =>
                  throw StateError('Subscriptions requires authenticated YouTube cookies')),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final res = await requestJson('GET', Uri.parse('$base/api/subscriptions'));
      expect(res.statusCode, 503);
      expect(res.json['error'], contains('cookies'));
    });

    test('returns 503 when browse fetchers are unavailable', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      expect((await requestJson('GET', Uri.parse('$base/api/subscriptions'))).statusCode, 503);
      expect((await requestJson('GET', Uri.parse('$base/api/history'))).statusCode, 503);
      expect((await requestJson('GET', Uri.parse('$base/api/playlists'))).statusCode, 503);
      expect(
          (await requestJson('GET', Uri.parse('$base/api/playlists/WL/videos'))).statusCode, 503);
    });

    test('does not cache empty browse responses and caches non-empty ones for all 4 endpoints',
        () async {
      final calls = <String, int>{'sub': 0, 'hist': 0, 'pl': 0, 'pv': 0};
      const sampleVideo = RecommendedVideo(
        id: 'v1',
        title: 'Fresh Video',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );
      const samplePlaylist = PlaylistSummary(id: 'WL', title: 'Watch later', subtitle: 'Private');

      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
            subscriptions: ({required int limit}) async =>
                (calls['sub'] = calls['sub']! + 1) == 1 ? const [] : const [sampleVideo],
            history: ({required int limit}) async =>
                (calls['hist'] = calls['hist']! + 1) == 1 ? const [] : const [sampleVideo],
            playlists: ({required int limit}) async =>
                (calls['pl'] = calls['pl']! + 1) == 1 ? const [] : const [samplePlaylist],
            playlistVideos: (playlistId, {required int limit}) async => PlaylistVideosData(
              playlistId: playlistId,
              title: 'Watch later',
              videos: (calls['pv'] = calls['pv']! + 1) == 1 ? const [] : const [sampleVideo],
            ),
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      for (final (key, path, field) in [
        ('sub', '/api/subscriptions?limit=10', 'videos'),
        ('hist', '/api/history?limit=10', 'videos'),
        ('pl', '/api/playlists?limit=10', 'playlists'),
        ('pv', '/api/playlists/WL/videos?limit=10', 'videos'),
      ]) {
        final empty = await requestJson('GET', Uri.parse('$base$path'));
        final fresh = await requestJson('GET', Uri.parse('$base$path'));
        final cached = await requestJson('GET', Uri.parse('$base$path'));
        expect(empty.statusCode, 200, reason: key);
        expect(empty.json[field], isEmpty, reason: key);
        expect(fresh.statusCode, 200, reason: key);
        expect(fresh.json[field], hasLength(1), reason: key);
        expect(cached.statusCode, 200, reason: key);
        expect(cached.json['cached'], isTrue, reason: key);
        expect(calls[key], 2, reason: key);
      }
    });

    test('returns 502 Bad Gateway when a browse fetcher throws upstream errors', () async {
      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          browse: MyouBrowseFetchers(
            subscriptions: ({required int limit}) async =>
                throw const HttpException('Innertube /browse (FEsubscriptions) HTTP 429 (page=0)'),
            playlists: ({required int limit}) async =>
                throw const FormatException('invalid browse payload'),
            history: ({required int limit}) async => throw TimeoutException('browse timed out'),
            playlistVideos: (playlistId, {required int limit}) async =>
                throw const SocketException('connection refused'),
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final subResp = await requestJson('GET', Uri.parse('$base/api/subscriptions?limit=10'));
      expect(subResp.statusCode, HttpStatus.badGateway);
      expect(subResp.json['error'], contains('HTTP 429'));

      final plResp = await requestJson('GET', Uri.parse('$base/api/playlists?limit=10'));
      expect(plResp.statusCode, HttpStatus.badGateway);
      expect(plResp.json['error'], contains('invalid browse payload'));

      final histResp = await requestJson('GET', Uri.parse('$base/api/history?limit=10'));
      expect(histResp.statusCode, HttpStatus.badGateway);
      expect(histResp.json['error'], contains('browse timed out'));

      final pvResp = await requestJson('GET', Uri.parse('$base/api/playlists/WL/videos?limit=10'));
      expect(pvResp.statusCode, HttpStatus.badGateway);
      expect(pvResp.json['error'], contains('connection refused'));
    });
  });
}
