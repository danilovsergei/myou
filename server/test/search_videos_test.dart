import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeRecOnlyRunner implements YtDlpRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};
}

class _FakeSearchAndRecRunner implements YtDlpRunner, SearchVideosRunner {
  int searchCalls = 0;
  String? lastQuery;
  int? lastLimit;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async {
    searchCalls++;
    lastQuery = query;
    lastLimit = limit;
    return [
      RecommendedVideo(
        id: 'search_1',
        title: 'Result for $query',
        channel: 'Flutter Dev',
        channelId: 'UC_FLUTTER',
        thumbnailUrl: 'https://i.ytimg.com/vi/search_1/hq720.jpg',
        durationSeconds: 300,
        durationText: '5:00',
        uploadTimestamp: 1797465600,
        uploadDate: '20261217',
      ),
    ];
  }
}

Future<({int statusCode, Map<String, dynamic> body})> _getJson(int port, String pathAndQuery) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$pathAndQuery'));
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    return (
      statusCode: resp.statusCode,
      body: jsonDecode(raw) as Map<String, dynamic>,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('ProcessYtDlpRunner search args and execution', () {
    test('buildSearchArgs includes approximate_date, trimmed ytsearch prefix, and optional cookie flag', () {
      final cookieless = ProcessYtDlpRunner.buildSearchArgs(
        query: '  flutter tutorial  ',
        limit: 20,
        denoPath: '/home/geonix/bin/deno',
      );
      expect(cookieless, containsAllInOrder(['--js-runtimes', 'deno:/home/geonix/bin/deno']));
      expect(cookieless, containsAllInOrder(['--extractor-args', 'youtubetab:approximate_date']));
      expect(cookieless, contains('--flat-playlist'));
      expect(cookieless, contains('--lazy-playlist'));
      expect(cookieless, contains('--skip-download'));
      expect(cookieless, contains('--dump-json'));
      expect(cookieless, isNot(contains('--cookies-from-browser')));
      expect(cookieless.last, 'ytsearch20:flutter tutorial');

      final withCookies = ProcessYtDlpRunner.buildSearchArgs(
        query: '-leading-dash',
        limit: 150,
        browserForCookies: 'chrome',
      );
      expect(withCookies, containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(withCookies.last, 'ytsearch100:-leading-dash');

      final lowerBound = ProcessYtDlpRunner.buildSearchArgs(query: 'zero', limit: 0);
      expect(lowerBound.last, 'ytsearch1:zero');
    });

    test('searchVideos parses cookieless NDJSON and preserves uploadTimestamp/uploadDate', () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        processRunnerOverride: (_, args) async {
          calls.add(args);
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': '1xipg02Wu8s',
              'title': 'Flutter Basic Training',
              'channel': 'Fireship',
              'channel_id': 'UCsBjURrPoezykLs9EqgamOA',
              'duration': 729,
              'timestamp': 1639785600,
              'upload_date': '20211218',
            }),
            '',
          );
        },
      );

      final videos = await runner.searchVideos('flutter', limit: 5);
      expect(calls, hasLength(1));
      expect(calls.single.last, 'ytsearch5:flutter');
      expect(videos, hasLength(1));
      expect(videos.first.id, '1xipg02Wu8s');
      expect(videos.first.uploadTimestamp, 1639785600);
      expect(videos.first.uploadDate, '20211218');
    });

    test('searchVideos falls back to Chrome cookies on cookieless failure and throws when both fail', () async {
      final calls = <List<String>>[];
      final fallbackRunner = ProcessYtDlpRunner(
        browser: 'chrome',
        processRunnerOverride: (_, args) async {
          calls.add(args);
          if (args.contains('--cookies-from-browser')) {
            return ProcessResult(
              0,
              0,
              jsonEncode({'id': 'v_cookie', 'title': 'Cookie Result', 'channel': 'Chan', 'duration': 60}),
              '',
            );
          }
          return ProcessResult(0, 1, '', 'ERROR: bot check');
        },
      );

      final recovered = await fallbackRunner.searchVideos('test query', limit: 10);
      expect(calls, hasLength(2));
      expect(calls[1], containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(recovered.single.id, 'v_cookie');

      final failingRunner = ProcessYtDlpRunner(
        processRunnerOverride: (_, __) async => ProcessResult(0, 1, '', 'boom'),
      );
      await expectLater(
        () => failingRunner.searchVideos('test query'),
        throwsA(isA<ProcessException>()),
      );
    });

    test('searchVideos does NOT retry with cookies when cookieless returns empty stdout with exitCode 0', () async {
      int invocations = 0;
      final runner = ProcessYtDlpRunner(
        processRunnerOverride: (_, __) async {
          invocations++;
          return ProcessResult(0, 0, '', '');
        },
      );

      final videos = await runner.searchVideos('obscure_none');
      expect(videos, isEmpty);
      expect(invocations, 1);
    });
  });

  group('MyouProxyServer GET /api/search', () {
    test('validates query param q (missing, blank, >200 chars -> 400)', () async {
      final runner = _FakeSearchAndRecRunner();
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: runner);
      await server.start();
      addTearDown(server.stop);

      final missing = await _getJson(server.boundHttpPort, '/api/search');
      expect(missing.statusCode, 400);

      final blank = await _getJson(server.boundHttpPort, '/api/search?q=%20%20%20');
      expect(blank.statusCode, 400);

      final tooLong = await _getJson(server.boundHttpPort, '/api/search?q=${'a' * 201}');
      expect(tooLong.statusCode, 400);
      expect(runner.searchCalls, 0);
    });

    test('caches results case-insensitively and bypasses cache on refresh=1', () async {
      final runner = _FakeSearchAndRecRunner();
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: runner);
      await server.start();
      addTearDown(server.stop);

      final first = await _getJson(server.boundHttpPort, '/api/search?q=Flutter+Tutorial&limit=15');
      expect(first.statusCode, 200);
      expect(first.body['query'], 'Flutter Tutorial');
      expect(first.body['cached'], false);
      expect((first.body['videos'] as List).length, 1);
      expect(runner.searchCalls, 1);
      expect(runner.lastLimit, 15);

      final second = await _getJson(server.boundHttpPort, '/api/search?q=flutter+tutorial&limit=15');
      expect(second.statusCode, 200);
      expect(second.body['cached'], true);
      expect(runner.searchCalls, 1);

      final refreshed = await _getJson(server.boundHttpPort, '/api/search?q=flutter+tutorial&limit=15&refresh=1');
      expect(refreshed.statusCode, 200);
      expect(refreshed.body['cached'], false);
      expect(runner.searchCalls, 2);
    });

    test('returns 501 when runner does not support SearchVideosRunner', () async {
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: _FakeRecOnlyRunner());
      await server.start();
      addTearDown(server.stop);

      final res = await _getJson(server.boundHttpPort, '/api/search?q=flutter');
      expect(res.statusCode, 501);
    });

    test('deduplicates concurrent searches, isolates forceRefresh race, and returns 500 on runner failure', () async {
      final slowFirst = Completer<List<RecommendedVideo>>();
      int invocations = 0;

      final racingRunner = _RacingSearchRunner((query) {
        invocations++;
        if (invocations == 1) return slowFirst.future;
        if (query == 'fail') return Future.error(StateError('yt-dlp crashed'));
        return Future.value(const [
          RecommendedVideo(
            id: 'fresh_2',
            title: 'Fresh Search Result',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
        ]);
      });

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeRecOnlyRunner(),
        searchRunner: racingRunner,
      );
      await server.start();
      addTearDown(server.stop);

      // Two concurrent calls share one in-flight future; then refresh=1 starts a newer one.
      final req1 = _getJson(server.boundHttpPort, '/api/search?q=race&limit=10');
      final req2 = _getJson(server.boundHttpPort, '/api/search?q=race&limit=10');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(invocations, 1);

      final refreshRes = await _getJson(server.boundHttpPort, '/api/search?q=race&limit=10&refresh=1');
      expect(refreshRes.statusCode, 200);
      expect((refreshRes.body['videos'] as List).first['id'], 'fresh_2');
      expect(invocations, 2);

      // Now finish the slower first future -> cached lookup must STILL serve fresh_2.
      slowFirst.complete(const [
        RecommendedVideo(
          id: 'stale_1',
          title: 'Stale Search Result',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      final r1 = await req1;
      final r2 = await req2;
      expect(r1.statusCode, 200);
      expect(r2.statusCode, 200);

      final cachedCheck = await _getJson(server.boundHttpPort, '/api/search?q=race&limit=10');
      expect(cachedCheck.body['cached'], true);
      expect((cachedCheck.body['videos'] as List).first['id'], 'fresh_2');

      final errRes = await _getJson(server.boundHttpPort, '/api/search?q=fail');
      expect(errRes.statusCode, 500);
      expect(errRes.body['error'].toString(), contains('yt-dlp crashed'));
    });

    test('bounds search cache at 32 entries on repeated unique queries', () async {
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: _FakeSearchAndRecRunner());
      await server.start();
      addTearDown(server.stop);

      for (int i = 0; i < 34; i++) {
        final res = await _getJson(server.boundHttpPort, '/api/search?q=query_$i');
        expect(res.statusCode, 200);
        expect(res.body['cached'], false);
      }

      // Querying an early evicted entry triggers a fresh fetch (cached: false).
      final earlyAgain = await _getJson(server.boundHttpPort, '/api/search?q=query_0');
      expect(earlyAgain.statusCode, 200);
      expect(earlyAgain.body['cached'], false);
    });
  });
}

class _RacingSearchRunner implements SearchVideosRunner {
  final Future<List<RecommendedVideo>> Function(String query) _fn;
  _RacingSearchRunner(this._fn);

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) => _fn(query);
}
