import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

class _FakeVideoLikeRunner implements VideoLikeRunner {
  VideoLikeInfo nextInfo;
  Object? fetchError;
  Object? setError;
  final List<({String videoId, String status})> setCalls = [];

  _FakeVideoLikeRunner({required this.nextInfo});

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final err = fetchError;
    if (err != null) throwTestError(err);
    return nextInfo;
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, String status) async {
    setCalls.add((videoId: videoId, status: status));
    final err = setError;
    if (err != null) throwTestError(err);
    nextInfo = nextInfo.copyWith(status: VideoLikeStatus.fromApi(status));
  }
}

Map<String, dynamic> _nextResponse({
  String likeStatus = 'INDIFFERENT',
  String defaultTitle = '19M',
  String toggledTitle = '19M',
  bool inlineEntity = true,
  String loggedIn = '1',
}) {
  final likeVm = <String, dynamic>{
    'toggleButtonViewModel': {
      'toggleButtonViewModel': {
        'defaultButtonViewModel': {
          'buttonViewModel': {
            'iconName': 'LIKE',
            'title': defaultTitle,
          },
        },
        'toggledButtonViewModel': {
          'buttonViewModel': {
            'iconName': 'LIKE',
            'title': toggledTitle,
          },
        },
      },
    },
    if (inlineEntity)
      'likeStatusEntity': {
        'likeStatus': likeStatus,
      },
  };

  return {
    ...loggedInResponseContext(loggedIn, service: 'GFEEDBACK'),
    'contents': {
      'twoColumnWatchNextResults': {
        'results': {
          'results': {
            'contents': [
              {
                'videoPrimaryInfoRenderer': {
                  'videoActions': {
                    'menuRenderer': {
                      'topLevelButtons': [
                        {
                          'segmentedLikeDislikeButtonViewModel': {
                            'likeButtonViewModel': {
                              'likeButtonViewModel': likeVm,
                            },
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
      },
    },
    if (!inlineEntity)
      'frameworkUpdates': {
        'entityBatchUpdate': {
          'mutations': [
            {
              'payload': {
                'likeStatusEntity': {
                  'likeStatus': likeStatus,
                },
              },
            },
          ],
        },
      },
  };
}

void main() {
  group('InnertubeParsers.parseLikeInfoFromNextResponse', () {
    test('parses LIKE, DISLIKE, and INDIFFERENT with default and toggled counts', () {
      final liked = InnertubeParsers.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'LIKE', defaultTitle: '41', toggledTitle: '42'),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(liked.videoId, 'vid123');
      expect(liked.status, VideoLikeStatus.like);
      expect(liked.likeCountText, '41');
      expect(liked.likedCountText, '42');
      expect(liked.authenticated, isTrue);

      final disliked = InnertubeParsers.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'DISLIKE', defaultTitle: '19M', toggledTitle: '19M'),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(disliked.status, VideoLikeStatus.dislike);

      final none = InnertubeParsers.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: 'Like', toggledTitle: 'Liked'),
        videoId: 'vid123',
        authenticated: false,
      );
      expect(none.status, VideoLikeStatus.none);
      expect(none.likeCountText, '');
      expect(none.likedCountText, '');
      expect(none.authenticated, isFalse);
    });

    test('falls back to frameworkUpdates likeStatusEntity when inline entity is absent', () {
      final info = InnertubeParsers.parseLikeInfoFromNextResponse(
        _nextResponse(
            likeStatus: 'LIKE', defaultTitle: '99', toggledTitle: '100', inlineEntity: false),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(info.status, VideoLikeStatus.like);
      expect(info.likeCountText, '99');
      expect(info.likedCountText, '100');
    });
  });

  group('InnertubeClient fetchVideoLikeStatus & setVideoLikeStatus', () {
    test('caches authenticated /next result and updates cache after setVideoLikeStatus', () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      final cookies = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sapi123'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: cookies,
        transport: (uri, headers, body) async {
          requests.add((
            uri: uri,
            headers: headers,
            body: jsonDecode(body) as Map<String, dynamic>,
          ));
          if (uri.path.endsWith('/next')) {
            return (
              statusCode: 200,
              body: jsonEncode(
                  _nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: '10', toggledTitle: '11')),
            );
          }
          return (statusCode: 200, body: jsonEncode({'responseContext': {}}));
        },
      );
      addTearDown(fetcher.close);

      final first = await fetcher.fetchVideoLikeStatus('vid12345');
      expect(first.status, VideoLikeStatus.none);
      expect(first.likeCountText, '10');
      expect(first.likedCountText, '11');
      expect(first.authenticated, isTrue);
      expect(requests.length, 1);

      // Cached hit: does not POST /next again.
      final second = await fetcher.fetchVideoLikeStatus('vid12345');
      expect(second.status, VideoLikeStatus.none);
      expect(requests.length, 1);

      // Set like -> dislike -> none.
      await fetcher.setVideoLikeStatus('vid12345', 'like');
      expect(requests.last.uri.path, '/youtubei/v1/like/like');
      expect(requests.last.headers['Cookie'], 'SID=ok');
      expect(requests.last.headers['Authorization'], startsWith('SAPISIDHASH '));
      expect(requests.last.body['target'], {'videoId': 'vid12345'});
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, VideoLikeStatus.like);

      await fetcher.setVideoLikeStatus('vid12345', 'dislike');
      expect(requests.last.uri.path, '/youtubei/v1/like/dislike');
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, VideoLikeStatus.dislike);

      await fetcher.setVideoLikeStatus('vid12345', 'none');
      expect(requests.last.uri.path, '/youtubei/v1/like/removelike');
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, VideoLikeStatus.none);

      await expectLater(
        () => fetcher.setVideoLikeStatus('vid12345', 'bogus'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('refreshes cookies and retries once on HTTP 401/403 or logged_in=0', () async {
      var attempt = 0;
      final cookies = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 'old'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 'new'),
      );
      final fetcher = InnertubeClient(
        cookieProvider: cookies,
        transport: (uri, headers, body) async {
          attempt++;
          if (uri.path.endsWith('/next') && attempt == 1) {
            return (
              statusCode: 200,
              body: jsonEncode(_nextResponse(loggedIn: '0', likeStatus: 'INDIFFERENT')),
            );
          }
          if (uri.path.endsWith('/like/like') && headers['Cookie'] == 'SID=stale') {
            return (statusCode: 403, body: 'forbidden');
          }
          return (
            statusCode: 200,
            body: jsonEncode(_nextResponse(
                loggedIn: '1', likeStatus: 'LIKE', defaultTitle: '5', toggledTitle: '6')),
          );
        },
      );
      addTearDown(fetcher.close);

      final info = await fetcher.fetchVideoLikeStatus('vidRefresh');
      expect(cookies.refreshCalls, 1);
      expect(info.authenticated, isTrue);
      expect(info.status, VideoLikeStatus.like);

      // Now simulate stale snapshot returning 403 on POST /like/like.
      cookies.current = YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 'old');
      cookies.refreshed = YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 'new');
      await fetcher.setVideoLikeStatus('vidRefresh', 'like');
      expect(cookies.refreshCalls, 2);
    });

    test('throws StateError when cookies are missing on setVideoLikeStatus', () async {
      final fetcher = InnertubeClient(
        cookieProvider: FakeRefreshableCookieProvider(current: null),
        transport: (_, __, ___) async => (statusCode: 200, body: '{}'),
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.setVideoLikeStatus('vid123', 'like'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('MyouProxyServer /api/video/<videoId>/like', () {
    Future<({MyouProxyServer server, _FakeVideoLikeRunner runner, Uri uri})>
        startLikeServer() async {
      final runner = _FakeVideoLikeRunner(
        nextInfo: const VideoLikeInfo(
          videoId: 'vidOk123',
          status: VideoLikeStatus.none,
          likeCountText: '1.2K',
          likedCountText: '1.2K',
          authenticated: true,
        ),
      );
      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner(), videoLike: runner),
      );
      await server.start();
      addTearDown(server.stop);
      return (
        server: server,
        runner: runner,
        uri: Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/video/vidOk123/like'),
      );
    }

    test('GET and POST update like status and persist through runner', () async {
      final ctx = await startLikeServer();
      final getRes = await requestJson('GET', ctx.uri);
      expect(getRes.statusCode, HttpStatus.ok);
      expect(getRes.json['status'], 'none');
      expect(getRes.json['likeCountText'], '1.2K');
      expect(getRes.json['authenticated'], isTrue);

      final postRes = await requestJson('POST', ctx.uri, body: {'status': 'like'});
      expect(postRes.statusCode, HttpStatus.ok);
      expect(postRes.json['status'], 'like');
      expect(ctx.runner.setCalls.single, (videoId: 'vidOk123', status: 'like'));
    });

    test('validates inputs and maps StateError/HttpException to 503/502', () async {
      final ctx = await startLikeServer();
      final badIdUri =
          Uri.parse('http://127.0.0.1:${ctx.server.boundHttpPort}/api/video/bad!id/like');

      expect((await requestJson('GET', badIdUri)).statusCode, HttpStatus.badRequest);
      expect((await requestJson('DELETE', ctx.uri)).statusCode, HttpStatus.methodNotAllowed);
      expect(
        (await requestJson('POST', ctx.uri, body: 'not-json', contentType: 'application/json'))
            .statusCode,
        HttpStatus.badRequest,
      );
      expect(
        (await requestJson('POST', ctx.uri, body: {'status': 'love'})).statusCode,
        HttpStatus.badRequest,
      );
      expect(
        (await requestJson('POST', ctx.uri, body: {'status': 'x' * 3000})).statusCode,
        HttpStatus.requestEntityTooLarge,
      );

      ctx.runner.setError = StateError('missing cookies');
      expect(
        (await requestJson('POST', ctx.uri, body: {'status': 'dislike'})).statusCode,
        HttpStatus.serviceUnavailable,
      );
      ctx.runner.setError = const HttpException('upstream 500');
      expect(
        (await requestJson('POST', ctx.uri, body: {'status': 'dislike'})).statusCode,
        HttpStatus.badGateway,
      );
      ctx.runner.fetchError = const HttpException('upstream 500');
      expect((await requestJson('GET', ctx.uri)).statusCode, HttpStatus.badGateway);
    });

    test('returns 503 when videoLikeRunner is not configured', () async {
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

      final resp = await getJson(server.boundHttpPort, '/api/video/vidOk123/like');
      expect(resp.statusCode, HttpStatus.serviceUnavailable);
    });
  });

  group('InnertubeClient /next race and mutation-gen eviction', () {
    test(
        'stale in-flight fetchRelatedVideos /next does not overwrite newer setVideoLikeStatus cache',
        () async {
      final slowNext = Completer<({int statusCode, String body})>();
      final nextStarted = Completer<void>();
      addTearDown(() {
        if (!slowNext.isCompleted) slowNext.complete((statusCode: 200, body: '{}'));
      });
      var nextCall = 0;

      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sapi123'),
        ),
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/next')) {
            nextCall++;
            if (nextCall == 1) {
              return (
                statusCode: 200,
                body: jsonEncode(
                  _nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: '50', toggledTitle: '50'),
                ),
              );
            }
            if (!nextStarted.isCompleted) nextStarted.complete();
            return slowNext.future;
          }
          return (statusCode: 200, body: '');
        },
      );
      addTearDown(fetcher.close);

      final initial = await fetcher.fetchVideoLikeStatus('vidRace');
      expect(initial.status, VideoLikeStatus.none);

      final relatedFuture = fetcher.fetchRelatedVideos('vidRace');
      await nextStarted.future;
      await fetcher.setVideoLikeStatus('vidRace', 'like');
      expect((await fetcher.fetchVideoLikeStatus('vidRace')).status, VideoLikeStatus.like);

      slowNext.complete((
        statusCode: 200,
        body: jsonEncode(
          _nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: '50', toggledTitle: '50'),
        ),
      ));
      await relatedFuture;

      expect((await fetcher.fetchVideoLikeStatus('vidRace')).status, VideoLikeStatus.like);
    });

    test(
        'mutation-gen eviction rejects stale in-flight /next and preserves caching for fresh videos',
        () async {
      final slowNext = Completer<({int statusCode, String body})>();
      final nextStarted = Completer<void>();
      addTearDown(() {
        if (!slowNext.isCompleted) slowNext.complete((statusCode: 200, body: '{}'));
      });
      final authNextCallsByVideo = <String, int>{};

      final fetcher = InnertubeClient(
        cookieProvider: FakeCookieProvider(
          YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sapi123'),
        ),
        transport: (uri, headers, body) async {
          if (uri.path.endsWith('/next')) {
            final decoded = jsonDecode(body) as Map<String, dynamic>;
            final vid = decoded['videoId'] as String;
            final isAuthed = headers['Cookie'] != null;
            if (isAuthed) {
              authNextCallsByVideo[vid] = (authNextCallsByVideo[vid] ?? 0) + 1;
              if (vid == 'vidAba' && authNextCallsByVideo[vid] == 1) {
                if (!nextStarted.isCompleted) nextStarted.complete();
                return slowNext.future;
              }
            }
            return (
              statusCode: 200,
              body: jsonEncode(
                _nextResponse(likeStatus: 'DISLIKE', defaultTitle: '10', toggledTitle: '10'),
              ),
            );
          }
          return (statusCode: 200, body: '');
        },
      );
      addTearDown(fetcher.close);

      // Start in-flight /next at readSeq=0 returning stale LIKE.
      final staleFuture = fetcher.fetchRelatedVideos('vidAba');
      await nextStarted.future;
      await fetcher.setVideoLikeStatus('vidAba', 'dislike');
      // Drive >256 distinct mutations so vidAba is evicted from _likeMutationGen and floor advances.
      for (var i = 0; i < 260; i++) {
        await fetcher.setVideoLikeStatus('vidFlood$i', 'like');
      }

      slowNext.complete((
        statusCode: 200,
        body: jsonEncode(
          _nextResponse(likeStatus: 'LIKE', defaultTitle: '10', toggledTitle: '10'),
        ),
      ));
      await staleFuture;

      final after = await fetcher.fetchVideoLikeStatus('vidAba');
      expect(after.status, VideoLikeStatus.dislike);
      expect(authNextCallsByVideo['vidAba'], 2);

      // Unmutated videos fetched after floor advancement must still cache normally.
      await fetcher.fetchVideoLikeStatus('vidFreshAfterEviction');
      await fetcher.fetchVideoLikeStatus('vidFreshAfterEviction');
      expect(authNextCallsByVideo['vidFreshAfterEviction'], 1);
    });
  });
}
