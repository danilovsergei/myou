import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/watch_progress_reporter.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_watch_session_extractor.dart';

WatchProgressUpdate _update(
  String event, {
  String videoId = 'abc123',
  String sessionId = 's1',
  double st = 0,
  double et = 5,
  double pos = 5,
  double dur = 120,
}) =>
    WatchProgressUpdate(
      videoId: videoId,
      sessionId: sessionId,
      event: event,
      st: st,
      et: et,
      positionSec: pos,
      durationSec: dur,
    );

void main() {
  group('WatchProgressReporter', () {
    test('start extracts once and sends playback then watchtime GET with auth headers', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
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
      addTearDown(reporter.close);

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
      expect(reportedCount, 1);
    });

    test('progress, pause, and seek reuse cached session without re-extracting', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );
      addTearDown(reporter.close);

      await reporter.handleUpdate(_update(WatchProgressEvent.start));
      await reporter.handleUpdate(_update(WatchProgressEvent.progress, st: 5, et: 65, pos: 65));
      await reporter.handleUpdate(_update(WatchProgressEvent.pause, st: 65, et: 80, pos: 80));
      await reporter.handleUpdate(_update(WatchProgressEvent.seek, st: 80, et: 90, pos: 100));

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
    });

    test('concurrent start and progress share a single extraction and execute in order', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
      final extractStarted = Completer<void>();
      final extractionCompleter = Completer<YouTubeWatchSession?>();
      addTearDown(() {
        if (!extractionCompleter.isCompleted) extractionCompleter.complete(null);
      });
      extractor.handler = (videoId, callIndex) {
        if (!extractStarted.isCompleted) extractStarted.complete();
        return extractionCompleter.future;
      };

      final sent = <String>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          sent.add(
              '${uri.path}:${uri.queryParameters['st'] ?? ''}-${uri.queryParameters['et'] ?? ''}');
          return 204;
        },
      );
      addTearDown(reporter.close);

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

      await extractStarted.future;
      await pumpEventQueue();
      expect(extractor.calls.length, 1);

      extractionCompleter.complete(sampleWatchSession());
      await Future.wait([f1, f2]);

      expect(extractor.calls.length, 1);
      expect(sent, [
        '/api/stats/playback:-',
        '/api/stats/watchtime:0.0-5.0',
        '/api/stats/watchtime:5.0-65.0',
      ]);
    });

    test('ended clamps et and cmt to len - 1, sets final=1, and evicts session', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );
      addTearDown(reporter.close);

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
    });

    test('exit with et > st sends final watchtime ping', () async {
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: FakeWatchSessionExtractor.withSample(),
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );
      addTearDown(reporter.close);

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
    });

    test('exit with et == st skips redundant ping and evicts session', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
      final pings = <Uri>[];
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pings.add(uri);
          return 204;
        },
      );
      addTearDown(reporter.close);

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
    });

    test('live stream sends playback start ping without clamping to zero length', () async {
      final extractor = FakeWatchSessionExtractor.withSample()
        ..handler = (videoId, _) async => sampleWatchSession(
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
      addTearDown(reporter.close);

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
    });

    test('rejects non-HTTPS or non-youtube.com tracking URLs without sending cookies', () async {
      final extractor = FakeWatchSessionExtractor.withSample()
        ..handler = (videoId, _) async => sampleWatchSession(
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
      addTearDown(reporter.close);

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

      expect(
          WatchProgressReporter.isAllowedTrackingUri(
              Uri.parse('https://s.youtube.com/api/stats/playback')),
          isTrue);
      expect(
          WatchProgressReporter.isAllowedTrackingUri(
              Uri.parse('https://youtube.com/api/stats/watchtime')),
          isTrue);
      expect(
          WatchProgressReporter.isAllowedTrackingUri(
              Uri.parse('http://s.youtube.com/api/stats/playback')),
          isFalse);
      expect(
          WatchProgressReporter.isAllowedTrackingUri(
              Uri.parse('https://notyoutube.com/api/stats/playback')),
          isFalse);
      expect(
          WatchProgressReporter.isAllowedTrackingUri(
              Uri.parse('https://s.youtube.com:8443/api/stats/playback')),
          isFalse);
    });

    test(
        'ping transport exception on playback still attempts watchtime and evicts ended/exit session',
        () async {
      final extractor = FakeWatchSessionExtractor.withSample();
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
      addTearDown(reporter.close);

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
    });

    test('exit with st == et when no session exists skips extraction', () async {
      final extractor = FakeWatchSessionExtractor.withSample();
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async => 204,
      );
      addTearDown(reporter.close);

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
    });

    test('close() during in-flight extraction skips session storage and pings', () async {
      final extractionStarted = Completer<void>();
      final extractionGate = Completer<YouTubeWatchSession?>();
      addTearDown(() {
        if (!extractionGate.isCompleted) extractionGate.complete(null);
      });
      var pingCount = 0;
      final extractor = FakeWatchSessionExtractor(
        handler: (videoId, _) {
          if (!extractionStarted.isCompleted) extractionStarted.complete();
          return extractionGate.future;
        },
      );
      final reporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: (uri, headers) async {
          pingCount++;
          return 204;
        },
      );

      final pending = reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_close_race',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await extractionStarted.future;
      reporter.close();
      extractionGate.complete(sampleWatchSession(videoId: 'abc123'));
      await pending;

      expect(pingCount, 0);

      // Subsequent updates after close() must also be ignored without re-extracting.
      await reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_close_race',
          event: WatchProgressEvent.progress,
          st: 5,
          et: 15,
          positionSec: 15,
          durationSec: 120,
        ),
      );
      expect(extractor.calls, ['abc123']);
      expect(pingCount, 0);
    });

    test('close() does not close a caller-injected HttpClient', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.write('still-open');
        await req.response.close();
      });

      final injected = HttpClient();
      addTearDown(() => injected.close(force: true));
      final reporter = WatchProgressReporter(
        extractor: FakeWatchSessionExtractor(),
        httpClient: injected,
      );
      reporter.close();

      // Caller-injected client must still be usable after reporter.close().
      final req = await injected.getUrl(Uri.parse('http://127.0.0.1:${server.port}/ping'));
      final resp = await req.close();
      expect(await utf8.decodeStream(resp), 'still-open');
    });

    test('close() during in-flight playback ping skips watchtime ping and onReported', () async {
      final pingStarted = Completer<void>();
      final pingGate = Completer<int>();
      addTearDown(() {
        if (!pingGate.isCompleted) pingGate.complete(204);
      });
      final pingPaths = <String>[];
      var reportedCount = 0;
      final reporter = WatchProgressReporter(
        extractor: FakeWatchSessionExtractor.withSample(),
        onReported: () => reportedCount++,
        pingTransport: (uri, headers) {
          pingPaths.add(uri.path);
          if (uri.path.contains('playback')) {
            if (!pingStarted.isCompleted) pingStarted.complete();
            return pingGate.future;
          }
          return Future<int>.value(204);
        },
      );

      final pending = reporter.handleUpdate(
        const WatchProgressUpdate(
          videoId: 'abc123',
          sessionId: 's_close_mid_ping',
          event: WatchProgressEvent.start,
          st: 0,
          et: 5,
          positionSec: 5,
          durationSec: 120,
        ),
      );
      await pingStarted.future;
      reporter.close();
      pingGate.complete(204);
      await pending;

      expect(pingPaths, ['/api/stats/playback']);
      expect(reportedCount, 0);
    });

    test('caps concurrent extractWatchSession calls and drops updates when queue saturated',
        () async {
      var active = 0, maxActive = 0, totalCalls = 0;
      final twoStarted = Completer<void>(), gate = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete();
      });
      final reporter = WatchProgressReporter(
        maxSessions: 2,
        maxConcurrentExtractions: 2,
        extractor: FakeWatchSessionExtractor(handler: (_, __) async {
          totalCalls++;
          if (++active > maxActive) maxActive = active;
          if (active == 2 && !twoStarted.isCompleted) twoStarted.complete();
          await gate.future;
          active--;
          return null;
        }),
        pingTransport: (_, __) async => 204,
      );
      addTearDown(reporter.close);
      final futures = [
        for (var i = 0; i < 6; i++)
          reporter.handleUpdate(WatchProgressUpdate(
              videoId: 'v$i',
              sessionId: 's$i',
              event: WatchProgressEvent.start,
              st: 0,
              et: 5,
              positionSec: 5)),
      ];
      await twoStarted.future;
      expect(maxActive, 2);
      gate.complete();
      await Future.wait(futures);
      expect(maxActive, 2);
      expect(totalCalls, 4);
    });
  });

  group('ProcessWatchSessionExtractor zipapp sys.path import', () {
    test('extractorScript imports yt_dlp from zipapp passed as argv[3]', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_zipapp_import_');
      try {
        final outPath = '${tempDir.path}/yt-dlp';
        final buildScript = r'''
import io, sys, zipfile
buf = io.BytesIO()
with zipfile.ZipFile(buf, 'w') as zf:
    zf.writestr('yt_dlp/__init__.py', "from yt_dlp.extractor.youtube._video import YoutubeIE\nclass YoutubeDL:\n    def __init__(self, opts): self.params = {}; self.cookiejar = self\n    def __enter__(self): return self\n    def __exit__(self, *a): pass\n    def extract_info(self, url, download=False): YoutubeIE()._mark_watched('v1', [{'playbackTracking': {'videostatsPlaybackUrl': {'baseUrl': 'https://s.youtube.com/api/stats/playback?len=60'}, 'videostatsWatchtimeUrl': {'baseUrl': 'https://s.youtube.com/api/stats/watchtime?len=60'}}}])\n    def add_cookie_header(self, req): pass\n")
    zf.writestr('yt_dlp/extractor/__init__.py', ''); zf.writestr('yt_dlp/extractor/youtube/__init__.py', '')
    zf.writestr('yt_dlp/extractor/youtube/_video.py', "class YoutubeIE:\n    def _mark_watched(self, vid, pr): pass\n")
    zf.writestr('yt_dlp/utils/__init__.py', "def get_first(o, k, expected_type=None):\n    c = o[0]\n    for x in k: c = c[x]\n    return c\ndef url_or_none(v): return v\n")
open(sys.argv[1], 'wb').write(b'#!/usr/bin/env python3\n' + buf.getvalue())
''';
        final buildRes = await Process.run('python3', ['-c', buildScript, outPath]);
        expect(buildRes.exitCode, 0, reason: 'stderr: ${buildRes.stderr}');

        final res = await Process.run(
          'python3',
          ['-c', ProcessWatchSessionExtractor.extractorScript, 'chrome', 'vid1', outPath],
        );
        expect(res.exitCode, 0, reason: 'stdout: ${res.stdout}\nstderr: ${res.stderr}');
        final parsed = jsonDecode((res.stdout as String).trim()) as Map<String, dynamic>;
        expect(parsed['playbackUrl'], contains('s.youtube.com/api/stats/playback'));
        expect(parsed['watchtimeUrl'], contains('s.youtube.com/api/stats/watchtime'));
        expect(parsed['lengthSec'], 60.0);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
