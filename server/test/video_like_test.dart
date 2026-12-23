import 'dart:convert';
import 'dart:io';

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

class _FakeVideoLikeRunner implements VideoLikeRunner {
  VideoLikeInfo nextInfo;
  Object? fetchError;
  Object? setError;
  final List<({String videoId, String status})> setCalls = [];

  _FakeVideoLikeRunner({required this.nextInfo});

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final err = fetchError;
    if (err != null) throw err;
    return nextInfo;
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, String status) async {
    setCalls.add((videoId: videoId, status: status));
    final err = setError;
    if (err != null) throw err;
    nextInfo = nextInfo.copyWith(status: status);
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
  group('InnertubeRelatedVideosFetcher.parseLikeInfoFromNextResponse', () {
    test('parses LIKE, DISLIKE, and INDIFFERENT with default and toggled counts', () {
      final liked = InnertubeRelatedVideosFetcher.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'LIKE', defaultTitle: '41', toggledTitle: '42'),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(liked.videoId, 'vid123');
      expect(liked.status, 'like');
      expect(liked.likeCountText, '41');
      expect(liked.likedCountText, '42');
      expect(liked.authenticated, isTrue);

      final disliked = InnertubeRelatedVideosFetcher.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'DISLIKE', defaultTitle: '19M', toggledTitle: '19M'),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(disliked.status, 'dislike');

      final none = InnertubeRelatedVideosFetcher.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: 'Like', toggledTitle: 'Liked'),
        videoId: 'vid123',
        authenticated: false,
      );
      expect(none.status, 'none');
      expect(none.likeCountText, '');
      expect(none.likedCountText, '');
      expect(none.authenticated, isFalse);
    });

    test('falls back to frameworkUpdates likeStatusEntity when inline entity is absent', () {
      final info = InnertubeRelatedVideosFetcher.parseLikeInfoFromNextResponse(
        _nextResponse(likeStatus: 'LIKE', defaultTitle: '99', toggledTitle: '100', inlineEntity: false),
        videoId: 'vid123',
        authenticated: true,
      );
      expect(info.status, 'like');
      expect(info.likeCountText, '99');
      expect(info.likedCountText, '100');
    });
  });

  group('InnertubeRelatedVideosFetcher fetchVideoLikeStatus & setVideoLikeStatus', () {
    test('caches authenticated /next result and updates cache after setVideoLikeStatus', () async {
      final requests = <({Uri uri, Map<String, String> headers, Map<String, dynamic> body})>[];
      final cookies = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=ok', sapisid: 'sapi123'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookies,
        transportOverride: (uri, headers, body) async {
          requests.add((
            uri: uri,
            headers: headers,
            body: jsonDecode(body) as Map<String, dynamic>,
          ));
          if (uri.path.endsWith('/next')) {
            return (
              statusCode: 200,
              body: jsonEncode(_nextResponse(likeStatus: 'INDIFFERENT', defaultTitle: '10', toggledTitle: '11')),
            );
          }
          return (statusCode: 200, body: jsonEncode({'responseContext': {}}));
        },
      );
      addTearDown(fetcher.close);

      final first = await fetcher.fetchVideoLikeStatus('vid12345');
      expect(first.status, 'none');
      expect(first.likeCountText, '10');
      expect(first.likedCountText, '11');
      expect(first.authenticated, isTrue);
      expect(requests.length, 1);

      // Cached hit: does not POST /next again.
      final second = await fetcher.fetchVideoLikeStatus('vid12345');
      expect(second.status, 'none');
      expect(requests.length, 1);

      // Set like -> dislike -> none.
      await fetcher.setVideoLikeStatus('vid12345', 'like');
      expect(requests.last.uri.path, '/youtubei/v1/like/like');
      expect(requests.last.headers['Cookie'], 'SID=ok');
      expect(requests.last.headers['Authorization'], startsWith('SAPISIDHASH '));
      expect(requests.last.body['target'], {'videoId': 'vid12345'});
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, 'like');

      await fetcher.setVideoLikeStatus('vid12345', 'dislike');
      expect(requests.last.uri.path, '/youtubei/v1/like/dislike');
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, 'dislike');

      await fetcher.setVideoLikeStatus('vid12345', 'none');
      expect(requests.last.uri.path, '/youtubei/v1/like/removelike');
      expect((await fetcher.fetchVideoLikeStatus('vid12345')).status, 'none');

      await expectLater(
        () => fetcher.setVideoLikeStatus('vid12345', 'bogus'),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('refreshes cookies and retries once on HTTP 401/403 or logged_in=0', () async {
      var attempt = 0;
      final cookies = _FakeCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 'old'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 'new'),
      );
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookies,
        transportOverride: (uri, headers, body) async {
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
            body: jsonEncode(_nextResponse(loggedIn: '1', likeStatus: 'LIKE', defaultTitle: '5', toggledTitle: '6')),
          );
        },
      );
      addTearDown(fetcher.close);

      final info = await fetcher.fetchVideoLikeStatus('vidRefresh');
      expect(cookies.refreshCalls, 1);
      expect(info.authenticated, isTrue);
      expect(info.status, 'like');

      // Now simulate stale snapshot returning 403 on POST /like/like.
      cookies.current = YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 'old');
      cookies.refreshed = YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 'new');
      await fetcher.setVideoLikeStatus('vidRefresh', 'like');
      expect(cookies.refreshCalls, 2);
    });

    test('throws StateError when cookies are missing on setVideoLikeStatus', () async {
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(current: null),
        transportOverride: (_, __, ___) async => (statusCode: 200, body: '{}'),
      );
      addTearDown(fetcher.close);

      await expectLater(
        () => fetcher.setVideoLikeStatus('vid123', 'like'),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('MyouProxyServer /api/video/<videoId>/like', () {
    test('handles GET, POST, validation, 405, 413, 502, and 503', () async {
      final runner = _FakeVideoLikeRunner(
        nextInfo: const VideoLikeInfo(
          videoId: 'vidOk123',
          status: 'none',
          likeCountText: '1.2K',
          likedCountText: '1.2K',
          authenticated: true,
        ),
      );
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
        videoLikeRunner: runner,
      );
      await server.start();
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      Future<({int status, Map<String, dynamic> body})> reqJson(
        String method,
        String path, {
        Object? payload,
      }) async {
        final req = await client.openUrl(method, Uri.parse('$base$path'));
        if (payload != null) {
          req.headers.contentType = ContentType.json;
          req.add(utf8.encode(payload is String ? payload : jsonEncode(payload)));
        }
        final resp = await req.close();
        final text = await utf8.decodeStream(resp);
        return (status: resp.statusCode, body: jsonDecode(text) as Map<String, dynamic>);
      }

      // GET success.
      final getRes = await reqJson('GET', '/api/video/vidOk123/like');
      expect(getRes.status, HttpStatus.ok);
      expect(getRes.body['status'], 'none');
      expect(getRes.body['likeCountText'], '1.2K');
      expect(getRes.body['authenticated'], isTrue);

      // POST success.
      final postRes = await reqJson('POST', '/api/video/vidOk123/like', payload: {'status': 'like'});
      expect(postRes.status, HttpStatus.ok);
      expect(postRes.body['status'], 'like');
      expect(runner.setCalls.single, (videoId: 'vidOk123', status: 'like'));

      // Invalid videoId / method / payload / size.
      expect((await reqJson('GET', '/api/video/bad!id/like')).status, HttpStatus.badRequest);
      expect((await reqJson('DELETE', '/api/video/vidOk123/like')).status, HttpStatus.methodNotAllowed);
      expect((await reqJson('POST', '/api/video/vidOk123/like', payload: 'not-json')).status, HttpStatus.badRequest);
      expect((await reqJson('POST', '/api/video/vidOk123/like', payload: {'status': 'love'})).status, HttpStatus.badRequest);
      expect(
        (await reqJson('POST', '/api/video/vidOk123/like', payload: {'status': 'x' * 3000})).status,
        HttpStatus.requestEntityTooLarge,
      );

      // Error mappings: StateError -> 503, HttpException -> 502.
      runner.setError = StateError('missing cookies');
      expect((await reqJson('POST', '/api/video/vidOk123/like', payload: {'status': 'dislike'})).status, HttpStatus.serviceUnavailable);
      runner.setError = const HttpException('upstream 500');
      expect((await reqJson('POST', '/api/video/vidOk123/like', payload: {'status': 'dislike'})).status, HttpStatus.badGateway);
      runner.fetchError = const HttpException('upstream 500');
      expect((await reqJson('GET', '/api/video/vidOk123/like')).status, HttpStatus.badGateway);
    });

    test('returns 503 when videoLikeRunner is not configured', () async {
      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _NoopYtDlpRunner(),
      );
      await server.start();
      addTearDown(server.stop);

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/video/vidOk123/like'));
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.serviceUnavailable);
      await resp.drain<void>();
    });
  });
}
