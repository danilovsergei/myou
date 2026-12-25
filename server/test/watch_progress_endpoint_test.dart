import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/watch_progress_reporter.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_watch_session_extractor.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

const _defaultWatchProgressRecommendations = [
  RecommendedVideo(
    id: 'rec1',
    title: 'Rec 1',
    channel: 'Chan',
    thumbnailUrl: 'https://i.ytimg.com/vi/rec1/hqdefault.jpg',
    durationSeconds: 120,
    durationText: '2:00',
  ),
];

void main() {
  group('WatchProgressUpdate.fromJson', () {
    test('accepts valid payloads for all events and defaults st/et when omitted', () {
      for (final event in WatchProgressEvent.all) {
        final update = WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess_1.a-b',
          'event': event,
          'positionSec': 42.5,
          'durationSec': 120,
          'isLive': false,
        });
        expect(update.videoId, 'abc123');
        expect(update.sessionId, 'sess_1.a-b');
        expect(update.event, event);
        expect(update.st, 0);
        expect(update.et, 42.5);
        expect(update.positionSec, 42.5);
        expect(update.durationSec, 120);
        expect(update.isLive, isFalse);
      }

      final explicit = WatchProgressUpdate.fromJson('abc123', {
        'sessionId': 'sess-2',
        'event': WatchProgressEvent.seek,
        'st': 10,
        'et': 40,
        'positionSec': 300,
        'durationSec': 600,
        'isLive': true,
      });
      expect(explicit.st, 10);
      expect(explicit.et, 40);
      expect(explicit.positionSec, 300);
      expect(explicit.isLive, isTrue);
    });

    test('rejects missing/invalid sessionId, unknown event, negative values, or et < st', () {
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'event': 'start',
          'positionSec': 5,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'bad id!',
          'event': 'start',
          'positionSec': 5,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess1',
          'event': 'unknown',
          'positionSec': 5,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess1',
          'event': 'progress',
          'positionSec': -1,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess1',
          'event': 'progress',
          'st': -2,
          'et': 5,
          'positionSec': 5,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess1',
          'event': 'progress',
          'st': 10,
          'et': 20,
          'positionSec': 20,
          'durationSec': -5,
        }),
        throwsFormatException,
      );
      expect(
        () => WatchProgressUpdate.fromJson('abc123', {
          'sessionId': 'sess1',
          'event': 'progress',
          'st': 50,
          'et': 20,
          'positionSec': 50,
        }),
        throwsFormatException,
      );
    });
  });

  group('ProcessWatchSessionExtractor', () {
    test('passes browser and videoId as positional CLI args and parses JSON output', () async {
      String? capturedExe;
      List<String>? capturedArgs;
      final extractor = ProcessWatchSessionExtractor(
        browser: 'chrome',
        pythonPath: '/usr/bin/python3.13',
        ytdlpPath: '/opt/myou/server/bin/yt-dlp',
        processRunner: (exe, args) async {
          capturedExe = exe;
          capturedArgs = args;
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'playbackUrl': 'https://s.youtube.com/api/stats/playback?ei=abc&len=95',
              'watchtimeUrl': 'https://s.youtube.com/api/stats/watchtime?ei=abc&len=95',
              'cookieHeader': 'SID=xyz',
              'userAgent': 'UA/1.0',
              'cpn': 'abcdef0123456789',
              'lengthSec': 95,
            }),
            '',
          );
        },
      );

      final session = await extractor.extractWatchSession('vid_123');
      expect(capturedExe, '/usr/bin/python3.13');
      expect(capturedArgs, isNotNull);
      expect(capturedArgs!.length, 5);
      expect(capturedArgs![0], '-c');
      expect(capturedArgs![1].contains('vid_123'), isFalse);
      expect(capturedArgs![2], 'chrome');
      expect(capturedArgs![3], 'vid_123');
      expect(capturedArgs![4], '/opt/myou/server/bin/yt-dlp');

      expect(session, isNotNull);
      expect(session!.videoId, 'vid_123');
      expect(session.cookieHeader, 'SID=xyz');
      expect(session.userAgent, 'UA/1.0');
      expect(session.cpn, 'abcdef0123456789');
      expect(session.lengthSec, 95);
    });

    test('returns null cleanly on non-zero exit or malformed JSON without leaking cookies',
        () async {
      final logs = <String>[];
      final failExtractor = ProcessWatchSessionExtractor(
        pythonPath: 'python3',
        logger: logs.add,
        processRunner: (exe, args) async => ProcessResult(0, 1, '', 'cookie error'),
      );
      expect(await failExtractor.extractWatchSession('vid_1'), isNull);

      final badJsonExtractor = ProcessWatchSessionExtractor(
        pythonPath: 'python3',
        logger: logs.add,
        processRunner: (exe, args) async => ProcessResult(0, 0, 'not-json SID=supersecret', ''),
      );
      expect(await badJsonExtractor.extractWatchSession('vid_2'), isNull);
      expect(logs.any((l) => l.contains('supersecret')), isFalse);
    });
  });

  group('MyouProxyServer /api/watch-progress endpoint', () {
    Future<({MyouProxyServer server, Uri baseUri})> startEndpointServer({
      FakeYtDlpRunner? runner,
      WatchProgressReporter? reporter,
    }) async {
      final resolvedReporter = reporter ??
          WatchProgressReporter(
            extractor: FakeWatchSessionExtractor.withSample(),
            pingTransport: (uri, headers) async => 204,
          );
      if (reporter == null) {
        addTearDown(resolvedReporter.close);
      }
      final server = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: runner ?? FakeYtDlpRunner(recommendations: _defaultWatchProgressRecommendations),
          watchProgressReporter: resolvedReporter,
        ),
      );
      await server.start();
      addTearDown(server.stop);
      return (server: server, baseUri: Uri.parse('http://127.0.0.1:${server.boundHttpPort}'));
    }

    test('OPTIONS includes POST in Access-Control-Allow-Methods', () async {
      final ctx = await startEndpointServer();
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req =
          await client.openUrl('OPTIONS', ctx.baseUri.resolve('/api/watch-progress/abc123'));
      final resp = await req.close();
      await resp.drain<void>();
      expect(resp.statusCode, HttpStatus.ok);
      expect(resp.headers.value('access-control-allow-methods'), contains('POST'));
    });

    test('GET returns 405 Method Not Allowed with Allow header', () async {
      final ctx = await startEndpointServer();
      final resp = await requestJson('GET', ctx.baseUri.resolve('/api/watch-progress/abc123'));
      expect(resp.statusCode, HttpStatus.methodNotAllowed);
      expect(resp.allow, contains('POST'));
    });

    test('oversized body (> 8192 bytes) returns 413 and JSON array returns 400', () async {
      final ctx = await startEndpointServer();
      final oversized = '{"sessionId":"s1","event":"start","pad":"${'x' * 9000}"}';
      final resp413 = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/abc123'),
        body: oversized,
        contentType: 'application/json',
      );
      expect(resp413.statusCode, HttpStatus.requestEntityTooLarge);

      final resp400 = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/abc123'),
        body: '[1,2,3]',
        contentType: 'application/json',
      );
      expect(resp400.statusCode, HttpStatus.badRequest);
    });

    test('invalid videoId or malformed/invalid JSON body returns 400', () async {
      final ctx = await startEndpointServer();
      final badId = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/bad!id'),
        body: {'sessionId': 's1', 'event': 'start', 'positionSec': 5},
      );
      expect(badId.statusCode, HttpStatus.badRequest);

      final badJson = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/abc123'),
        body: '{not json',
        contentType: 'application/json',
      );
      expect(badJson.statusCode, HttpStatus.badRequest);

      final badPayload = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/abc123'),
        body: {'sessionId': 's1', 'event': 'bogus', 'positionSec': 5},
      );
      expect(badPayload.statusCode, HttpStatus.badRequest);
    });

    test(
        'valid POST returns 202 immediately while extractor is pending and invalidates recommendations cache',
        () async {
      final pendingExtraction = Completer<YouTubeWatchSession?>();
      final watchtimeLogged = Completer<void>();
      addTearDown(() {
        if (!pendingExtraction.isCompleted) pendingExtraction.complete(null);
      });
      final localExtractor = FakeWatchSessionExtractor(
        handler: (videoId, _) => pendingExtraction.future,
      );
      final localRunner = FakeYtDlpRunner(recommendations: _defaultWatchProgressRecommendations);
      final localReporter = WatchProgressReporter(
        extractor: localExtractor,
        pingTransport: (uri, headers) async => 204,
        logger: (msg) {
          if (msg.contains('watchtime ping') &&
              msg.contains('-> HTTP 204') &&
              !watchtimeLogged.isCompleted) {
            watchtimeLogged.complete();
          }
        },
      );
      addTearDown(localReporter.close);
      final ctx = await startEndpointServer(runner: localRunner, reporter: localReporter);

      // Warm recommendations cache
      final r1 = await getJson(ctx.server.boundHttpPort, '/api/recommendations?limit=10');
      expect(r1.statusCode, HttpStatus.ok);
      expect(r1.json['cached'], isFalse);
      final r2 = await getJson(ctx.server.boundHttpPort, '/api/recommendations?limit=10');
      expect(r2.json['cached'], isTrue);
      expect(localRunner.recommendationsCalls, 1);

      // POST returns 202 immediately even though extraction is still blocked.
      final postResp = await requestJson(
        'POST',
        ctx.baseUri.resolve('/api/watch-progress/abc123'),
        body: {
          'sessionId': 's1',
          'event': 'start',
          'st': 0,
          'et': 5,
          'positionSec': 5,
          'durationSec': 120,
        },
      );
      expect(postResp.statusCode, HttpStatus.accepted);
      expect(postResp.json['status'], 'accepted');
      expect(postResp.json['videoId'], 'abc123');
      expect(postResp.json['event'], 'start');
      expect(pendingExtraction.isCompleted, isFalse);

      // Complete extraction and wait for watchtime ping completion + synchronous cache invalidation.
      pendingExtraction.complete(sampleWatchSession(videoId: 'abc123'));
      await watchtimeLogged.future;

      final r3 = await getJson(ctx.server.boundHttpPort, '/api/recommendations?limit=10');
      expect(r3.statusCode, HttpStatus.ok);
      expect(r3.json['cached'], isFalse);
      expect(localRunner.recommendationsCalls, 2);
    });

    test('extraction slot queue hands off FIFO without allowing newcomers to barge', () async {
      final order = <String>[];
      final v1Started = Completer<void>();
      final v1Release = Completer<void>();
      final v2Started = Completer<void>();
      final v2Release = Completer<void>();
      addTearDown(() {
        if (!v1Release.isCompleted) v1Release.complete();
        if (!v2Release.isCompleted) v2Release.complete();
      });

      final reporter = WatchProgressReporter(
        maxConcurrentExtractions: 1,
        extractor: FakeWatchSessionExtractor(
          handler: (videoId, _) async {
            order.add('start:$videoId');
            if (videoId == 'v1') {
              if (!v1Started.isCompleted) v1Started.complete();
              await v1Release.future;
            } else if (videoId == 'v2') {
              if (!v2Started.isCompleted) v2Started.complete();
              await v2Release.future;
            }
            return sampleWatchSession(videoId: videoId);
          },
        ),
        pingTransport: (uri, headers) async => 204,
      );
      addTearDown(reporter.close);

      WatchProgressUpdate startUpdate(String id) => WatchProgressUpdate(
            videoId: id,
            sessionId: 's_$id',
            event: WatchProgressEvent.start,
            st: 0,
            et: 5,
            positionSec: 5,
            durationSec: 120,
          );

      final f1 = reporter.handleUpdate(startUpdate('v1'));
      await v1Started.future;
      final f2 = reporter.handleUpdate(startUpdate('v2'));
      v1Release.complete();
      // Submit v3 immediately before v2's microtask wakes up.
      final f3 = reporter.handleUpdate(startUpdate('v3'));
      await v2Started.future;
      v2Release.complete();
      await Future.wait([f1, f2, f3]);

      expect(order, ['start:v1', 'start:v2', 'start:v3']);
    });
  });
}
