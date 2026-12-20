import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/watch_progress_reporter.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeWatchSessionExtractor implements WatchSessionExtractor {
  final List<String> calls = [];
  Future<YouTubeWatchSession?> Function(String videoId, int callIndex)? handler;

  @override
  Future<YouTubeWatchSession?> extractWatchSession(String videoId) async {
    calls.add(videoId);
    if (handler != null) {
      return handler!(videoId, calls.length);
    }
    return _sampleSession(videoId: videoId);
  }
}

class _FakeYtDlpRunner implements YtDlpRunner {
  int recommendationsCalls = 0;
  List<RecommendedVideo> recommendations = const [
    RecommendedVideo(
      id: 'rec1',
      title: 'Rec 1',
      channel: 'Chan',
      thumbnailUrl: 'https://i.ytimg.com/vi/rec1/hqdefault.jpg',
      durationSeconds: 120,
      durationText: '2:00',
    ),
  ];

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    recommendationsCalls++;
    return recommendations;
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    return {'id': videoId, 'formats': const []};
  }
}

YouTubeWatchSession _sampleSession({
  String videoId = 'abc123',
  String playbackUrl = 'https://s.youtube.com/api/stats/playback?ei=ei1&len=120&docid=abc123',
  String watchtimeUrl = 'https://s.youtube.com/api/stats/watchtime?ei=ei1&len=120&docid=abc123',
  String cookieHeader = 'SID=secret_cookie; SAPISID=secret_sapi',
  String userAgent = 'TestAgent/1.0',
  String cpn = 'CPN1234567890abc',
  double lengthSec = 120,
}) {
  return YouTubeWatchSession(
    videoId: videoId,
    playbackUrl: playbackUrl,
    watchtimeUrl: watchtimeUrl,
    cookieHeader: cookieHeader,
    userAgent: userAgent,
    cpn: cpn,
    lengthSec: lengthSec,
  );
}

Future<({int status, String body, HttpHeaders headers})> _sendRequest(
  String method,
  Uri uri, {
  Map<String, dynamic>? jsonBody,
  String? rawBody,
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    if (jsonBody != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(jsonBody));
    } else if (rawBody != null) {
      req.headers.contentType = ContentType.json;
      req.write(rawBody);
    }
    final resp = await req.close();
    final body = await utf8.decodeStream(resp);
    return (status: resp.statusCode, body: body, headers: resp.headers);
  } finally {
    client.close(force: true);
  }
}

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

  group('WatchProgressReporter', () {
    test('start extracts once and sends playback then watchtime GET with auth headers', () async {
      final extractor = _FakeWatchSessionExtractor();
      final pings = <({Uri uri, Map<String, String> headers})>[];
      var reportedCount = 0;

      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add((uri: uri, headers: Map.of(headers)));
          return 204;
        },
        onReported: () => reportedCount++,
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );

      expect(extractor.calls, ['abc123']);
      expect(pings.length, 2);

      final playback = pings[0];
      expect(playback.uri.path, '/api/stats/playback');
      expect(playback.uri.queryParameters['ver'], '2');
      expect(playback.uri.queryParameters['cpn'], 'CPN1234567890abc');
      expect(playback.uri.queryParameters['el'], 'detailpage');
      expect(playback.uri.queryParameters['cmt'], '5.0');
      expect(playback.headers['Cookie'], 'SID=secret_cookie; SAPISID=secret_sapi');
      expect(playback.headers['User-Agent'], 'TestAgent/1.0');
      expect(playback.headers['Referer'], 'https://www.youtube.com/');

      final watchtime = pings[1];
      expect(watchtime.uri.path, '/api/stats/watchtime');
      expect(watchtime.uri.queryParameters['ver'], '2');
      expect(watchtime.uri.queryParameters['cpn'], 'CPN1234567890abc');
      expect(watchtime.uri.queryParameters['el'], 'detailpage');
      expect(watchtime.uri.queryParameters['st'], '0.0');
      expect(watchtime.uri.queryParameters['et'], '5.0');
      expect(watchtime.uri.queryParameters['cmt'], '5.0');
      expect(watchtime.uri.queryParameters['state'], 'playing');
      expect(watchtime.headers['Cookie'], 'SID=secret_cookie; SAPISID=secret_sapi');
      expect(reportedCount, greaterThanOrEqualTo(1));

      reporter.close();
    });

    test('progress, pause, and seek reuse cached session without re-extracting', () async {
      final extractor = _FakeWatchSessionExtractor();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.progress,
          st: 5,
          et: 65,
          positionSec: 65,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.pause,
          st: 65,
          et: 80,
          positionSec: 80,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.seek,
          st: 80,
          et: 90,
          positionSec: 100,
          durationSec: 120,
        ),
      );

      expect(extractor.calls, ['abc123']);
      expect(pings.length, 5); // 1 playback + 4 watchtime
      expect(pings[0].path, '/api/stats/playback');
      expect(pings[2].queryParameters['st'], '5.0');
      expect(pings[2].queryParameters['et'], '65.0');
      expect(pings[2].queryParameters['state'], 'playing');
      expect(pings[3].queryParameters['st'], '65.0');
      expect(pings[3].queryParameters['et'], '80.0');
      expect(pings[3].queryParameters['state'], 'paused');
      expect(pings[4].queryParameters['st'], '80.0');
      expect(pings[4].queryParameters['et'], '90.0');
      expect(pings[4].queryParameters['cmt'], '100.0');
      expect(pings[4].queryParameters['state'], 'paused');

      reporter.close();
    });

    test('concurrent start and progress share a single extraction and execute in order', () async {
      final extractor = _FakeWatchSessionExtractor();
      final extractionCompleter = Completer<YouTubeWatchSession?>();
      extractor.handler = (videoId, callIndex) => extractionCompleter.future;

      final sent = <String>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          sent.add('${uri.path}:${uri.queryParameters['st'] ?? ''}-${uri.queryParameters['et'] ?? ''}');
          return 204;
        },
      );

      final f1 = reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      final f2 = reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.progress,
          st: 5,
          et: 65,
          positionSec: 65,
          durationSec: 120,
        ),
      );

      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(extractor.calls.length, 1);

      extractionCompleter.complete(_sampleSession());
      await Future.wait([f1, f2]);

      expect(extractor.calls.length, 1);
      expect(sent, [
        '/api/stats/playback:-',
        '/api/stats/watchtime:0.0-5.0',
        '/api/stats/watchtime:5.0-65.0',
      ]);

      reporter.close();
    });

    test('ended clamps et and cmt to len - 1, sets final=1, and evicts session', () async {
      final extractor = _FakeWatchSessionExtractor();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.ended,
          st: 60,
          et: 120,
          positionSec: 120,
          durationSec: 120,
        ),
      );

      final endedPing = pings.last;
      expect(endedPing.path, '/api/stats/watchtime');
      expect(endedPing.queryParameters['et'], '119.0');
      expect(endedPing.queryParameters['cmt'], '119.0');
      expect(endedPing.queryParameters['state'], 'paused');
      expect(endedPing.queryParameters['final'], '1');

      // Session evicted: a subsequent update for the same sessionId triggers a fresh extraction.
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      expect(extractor.calls.length, 2);

      reporter.close();
    });

    test('exit with et > st sends final watchtime; exit with et == st skips redundant ping and evicts', () async {
      final extractor = _FakeWatchSessionExtractor();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );

      // Case 1: exit with new progress
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.exit,
          st: 5,
          et: 35,
          positionSec: 35,
          durationSec: 120,
        ),
      );
      expect(pings.length, 3);
      expect(pings.last.queryParameters['final'], '1');
      expect(pings.last.queryParameters['state'], 'paused');
      expect(pings.last.queryParameters['et'], '35.0');

      // Case 2: exit after already-flushed pause (st == et)
      pings.clear();
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's2',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's2',
          event: WatchProgressEvent.pause,
          st: 5,
          et: 20,
          positionSec: 20,
          durationSec: 120,
        ),
      );
      final pingsBeforeExit = pings.length;
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's2',
          event: WatchProgressEvent.exit,
          st: 20,
          et: 20,
          positionSec: 20,
          durationSec: 120,
        ),
      );
      expect(pings.length, pingsBeforeExit);

      // Verify s2 was evicted
      final callsBefore = extractor.calls.length;
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's2',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      expect(extractor.calls.length, callsBefore + 1);

      reporter.close();
    });

    test('live stream sends playback start ping without clamping to zero length', () async {
      final extractor = _FakeWatchSessionExtractor()
        ..handler = (videoId, _) async => _sampleSession(
              videoId: videoId,
              playbackUrl: 'https://s.youtube.com/api/stats/playback?ei=ei1&docid=$videoId',
              watchtimeUrl: 'https://s.youtube.com/api/stats/watchtime?ei=ei1&docid=$videoId',
              lengthSec: 0,
            );
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'live1',
          sessionId: 'ls1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 10,
          positionSec: 10,
          durationSec: 0,
          isLive: true,
        ),
      );

      expect(pings.length, 2);
      expect(pings[0].path, '/api/stats/playback');
      expect(pings[1].path, '/api/stats/watchtime');
      expect(pings[1].queryParameters['et'], '10.0');

      reporter.close();
    });

    test('rejects non-HTTPS or non-youtube.com tracking URLs without sending cookies', () async {
      final extractor = _FakeWatchSessionExtractor()
        ..handler = (videoId, _) async => _sampleSession(
              videoId: videoId,
              playbackUrl: 'http://s.youtube.com/api/stats/playback?ei=1',
              watchtimeUrl: 'https://evil.example.com/api/stats/watchtime?ei=1',
            );
      final pings = <Uri>[];
      var reportedCount = 0;
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 200;
        },
        onReported: () => reportedCount++,
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's1',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );

      expect(pings, isEmpty);
      expect(reportedCount, 0);

      expect(WatchProgressReporter.isAllowedTrackingUri(Uri.parse('https://s.youtube.com/api/stats/playback')), isTrue);
      expect(WatchProgressReporter.isAllowedTrackingUri(Uri.parse('https://youtube.com/api/stats/watchtime')), isTrue);
      expect(WatchProgressReporter.isAllowedTrackingUri(Uri.parse('http://s.youtube.com/api/stats/playback')), isFalse);
      expect(WatchProgressReporter.isAllowedTrackingUri(Uri.parse('https://notyoutube.com/api/stats/playback')), isFalse);
      expect(WatchProgressReporter.isAllowedTrackingUri(Uri.parse('https://s.youtube.com:8443/api/stats/playback')), isFalse);

      reporter.close();
    });

    test('ping transport exception on playback still attempts watchtime and evicts ended/exit session', () async {
      final extractor = _FakeWatchSessionExtractor();
      final attempted = <String>[];
      var reportedCount = 0;
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          attempted.add(uri.path);
          if (uri.path == '/api/stats/playback') {
            throw const SocketException('transient failure');
          }
          return 204;
        },
        onReported: () => reportedCount++,
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_err',
          event: WatchProgressEvent.exit,
          st: 0,
          et: 15,
          positionSec: 15,
          durationSec: 120,
        ),
      );

      expect(attempted, ['/api/stats/playback', '/api/stats/watchtime']);
      expect(reportedCount, 1);

      // Session was evicted despite playback exception.
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_err',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      expect(extractor.calls.length, 2);

      reporter.close();
    });

    test('exit with st == et when no session exists skips extraction', () async {
      final extractor = _FakeWatchSessionExtractor();
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async => 204,
      );

      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_missing',
          event: WatchProgressEvent.exit,
          st: 20,
          et: 20,
          positionSec: 20,
          durationSec: 120,
        ),
      );
      expect(extractor.calls, isEmpty);
      reporter.close();
    });
  });

  group('ProcessWatchSessionExtractor', () {
    test('resolvePythonExecutable parses script shebang and falls back to python3', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_py_resolve_');
      try {
        final scriptFile = File('${tempDir.path}/yt-dlp')
          ..writeAsStringSync('#!/usr/bin/python3.13\nimport sys\n');
        expect(
          ProcessWatchSessionExtractor.resolvePythonExecutable(ytdlpPath: scriptFile.path),
          '/usr/bin/python3.13',
        );

        final envScript = File('${tempDir.path}/yt-dlp-env')
          ..writeAsStringSync('#!/usr/bin/env python3\nimport sys\n');
        expect(
          ProcessWatchSessionExtractor.resolvePythonExecutable(ytdlpPath: envScript.path),
          'python3',
        );

        final binaryFile = File('${tempDir.path}/yt-dlp-bin')
          ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0x02, 0x01]);
        expect(
          ProcessWatchSessionExtractor.resolvePythonExecutable(ytdlpPath: binaryFile.path),
          'python3',
        );

        expect(
          ProcessWatchSessionExtractor.resolvePythonExecutable(
            pythonOverride: '/custom/python3',
            ytdlpPath: scriptFile.path,
          ),
          '/custom/python3',
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });

    test('passes browser and videoId as positional CLI args and parses JSON output', () async {
      String? capturedExe;
      List<String>? capturedArgs;
      final extractor = ProcessWatchSessionExtractor(
        browser: 'chrome',
        pythonOverride: '/usr/bin/python3.13',
        ytdlpOverride: '/opt/myou/server/bin/yt-dlp',
        processRunnerOverride: (exe, args) async {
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

    test('returns null cleanly on non-zero exit or malformed JSON without leaking cookies', () async {
      final logs = <String>[];
      final failExtractor = ProcessWatchSessionExtractor(
        pythonOverride: 'python3',
        logger: logs.add,
        processRunnerOverride: (exe, args) async => ProcessResult(0, 1, '', 'cookie error'),
      );
      expect(await failExtractor.extractWatchSession('vid_1'), isNull);

      final badJsonExtractor = ProcessWatchSessionExtractor(
        pythonOverride: 'python3',
        logger: logs.add,
        processRunnerOverride: (exe, args) async => ProcessResult(0, 0, 'not-json SID=supersecret', ''),
      );
      expect(await badJsonExtractor.extractWatchSession('vid_2'), isNull);
      expect(logs.any((l) => l.contains('supersecret')), isFalse);
    });
  });

  group('MyouProxyServer /api/watch-progress endpoint', () {
    late _FakeYtDlpRunner fakeRunner;
    late _FakeWatchSessionExtractor fakeExtractor;
    late WatchProgressReporter reporter;
    late MyouProxyServer server;
    late Uri baseUri;

    setUp(() async {
      fakeRunner = _FakeYtDlpRunner();
      fakeExtractor = _FakeWatchSessionExtractor();
      reporter = WatchProgressReporter(
        extractor: fakeExtractor,
        pingTransport: (uri, headers) async => 204,
      );
      server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: fakeRunner,
        watchProgressReporter: reporter,
      );
      // Wire invalidation only through MyouProxyServer's own behavior check below.
      await server.start();
      baseUri = Uri.parse('http://127.0.0.1:${server.boundHttpPort}');
    });

    tearDown(() async {
      await server.stop();
    });

    test('OPTIONS includes POST in Access-Control-Allow-Methods', () async {
      final resp = await _sendRequest('OPTIONS', baseUri.resolve('/api/watch-progress/abc123'));
      expect(resp.status, HttpStatus.ok);
      expect(resp.headers.value('access-control-allow-methods'), contains('POST'));
    });

    test('GET returns 405 Method Not Allowed with Allow header', () async {
      final resp = await _sendRequest('GET', baseUri.resolve('/api/watch-progress/abc123'));
      expect(resp.status, HttpStatus.methodNotAllowed);
      expect(resp.headers.value('allow'), contains('POST'));
    });

    test('oversized body (> 8192 bytes) returns 413 and JSON array returns 400', () async {
      final oversized = '{"sessionId":"s1","event":"start","pad":"${'x' * 9000}"}';
      final resp413 = await _sendRequest(
        'POST',
        baseUri.resolve('/api/watch-progress/abc123'),
        rawBody: oversized,
      );
      expect(resp413.status, HttpStatus.requestEntityTooLarge);

      final resp400 = await _sendRequest(
        'POST',
        baseUri.resolve('/api/watch-progress/abc123'),
        rawBody: '[1,2,3]',
      );
      expect(resp400.status, HttpStatus.badRequest);
    });

    test('invalid videoId or malformed/invalid JSON body returns 400', () async {
      final badId = await _sendRequest(
        'POST',
        baseUri.resolve('/api/watch-progress/bad!id'),
        jsonBody: {'sessionId': 's1', 'event': 'start', 'positionSec': 5},
      );
      expect(badId.status, HttpStatus.badRequest);

      final badJson = await _sendRequest(
        'POST',
        baseUri.resolve('/api/watch-progress/abc123'),
        rawBody: '{not json',
      );
      expect(badJson.status, HttpStatus.badRequest);

      final badPayload = await _sendRequest(
        'POST',
        baseUri.resolve('/api/watch-progress/abc123'),
        jsonBody: {'sessionId': 's1', 'event': 'bogus', 'positionSec': 5},
      );
      expect(badPayload.status, HttpStatus.badRequest);
    });

    test('valid POST returns 202 immediately while extractor is pending and invalidates recommendations cache', () async {
      final pendingExtraction = Completer<YouTubeWatchSession?>();
      final localExtractor = _FakeWatchSessionExtractor()
        ..handler = (videoId, _) => pendingExtraction.future;
      final localRunner = _FakeYtDlpRunner();
      final localServer = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: localRunner,
        watchSessionExtractorOverride: localExtractor,
        watchPingTransportOverride: (uri, headers) async => 204,
      );
      await localServer.start();
      final localBase = Uri.parse('http://127.0.0.1:${localServer.boundHttpPort}');

      try {
        // Warm recommendations cache
        final r1 = await _sendRequest('GET', localBase.resolve('/api/recommendations?limit=10'));
        expect(r1.status, HttpStatus.ok);
        expect(jsonDecode(r1.body)['cached'], isFalse);
        final r2 = await _sendRequest('GET', localBase.resolve('/api/recommendations?limit=10'));
        expect(jsonDecode(r2.body)['cached'], isTrue);
        expect(localRunner.recommendationsCalls, 1);

        // POST returns 202 immediately even though extraction is still blocked.
        final postResp = await _sendRequest(
          'POST',
          localBase.resolve('/api/watch-progress/abc123'),
          jsonBody: {
            'sessionId': 's1',
            'event': 'start',
            'st': 0,
            'et': 5,
            'positionSec': 5,
            'durationSec': 120,
          },
        );
        expect(postResp.status, HttpStatus.accepted);
        final postJson = jsonDecode(postResp.body) as Map<String, dynamic>;
        expect(postJson['status'], 'accepted');
        expect(postJson['videoId'], 'abc123');
        expect(postJson['event'], 'start');
        expect(pendingExtraction.isCompleted, isFalse);

        // Complete extraction and wait briefly for background ping + cache invalidation.
        pendingExtraction.complete(_sampleSession(videoId: 'abc123'));
        await Future<void>.delayed(const Duration(milliseconds: 50));

        final r3 = await _sendRequest('GET', localBase.resolve('/api/recommendations?limit=10'));
        expect(r3.status, HttpStatus.ok);
        expect(jsonDecode(r3.body)['cached'], isFalse);
        expect(localRunner.recommendationsCalls, 2);
      } finally {
        await localServer.stop();
      }
    });
  });
}
