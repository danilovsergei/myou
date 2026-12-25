import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/log_service.dart';

import 'test_helpers/device_channel_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LogService.instance.resetForTesting();
  });

  group('LogService', () {
    test('initializes rolling session logs and rotates previous_session.log', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_log_rot_');
      addTearDown(() => tempDir.delete(recursive: true));

      await LogService.instance.initialize(logDirectory: tempDir);
      LogService.instance.log('[MYOU_PLAYER] first session line');
      await LogService.instance.flushDiskLogs();

      final currentFile = File('${tempDir.path}/${LogService.currentSessionFileName}');
      expect(currentFile.existsSync(), isTrue);
      expect(currentFile.readAsStringSync(), contains('[MYOU_PLAYER] first session line'));

      LogService.instance.resetForTesting();
      await LogService.instance.initialize(logDirectory: tempDir);
      final prevFile = File('${tempDir.path}/${LogService.previousSessionFileName}');
      expect(prevFile.existsSync(), isTrue);
      expect(prevFile.readAsStringSync(), contains('[MYOU_PLAYER] first session line'));
    });

    test(
      'recordCrashSync writes last_crash.log and export includes exit reasons, crash, prev, current, and server logs',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_log_exp_');
        addTearDown(() => tempDir.delete(recursive: true));

        await LogService.instance.initialize(logDirectory: tempDir);
        LogService.instance.log('[MYOU_PLAYER] old line');
        await LogService.instance.flushDiskLogs();
        LogService.instance.resetForTesting();
        await LogService.instance.initialize(logDirectory: tempDir);

        mockDeviceChannel((call) async {
          if (call.method == 'getHistoricalExitReasons') {
            return [
              {
                'timestampMs': 1797574000000,
                'pid': 1234,
                'reason': 'CRASH_NATIVE',
                'status': 11,
                'importance': 100,
                'pssKb': 102400,
                'rssKb': 204800,
                'description': 'Native crash in libmpv',
                'traceSnippet': 'backtrace #00',
              },
            ];
          }
          return null;
        });

        final mockHttp = MockClient((req) async {
          expect(req.url.toString(), 'http://127.0.0.1:8090/api/logs');
          return http.Response(
            jsonEncode({
              'logs': ['[23:00:00.000] [STREAM] vid1:137 -> HTTP 206'],
            }),
            200,
          );
        });

        LogService.instance.recordCrashSync(
          StateError('boom'),
          StackTrace.current,
          source: 'TestCrash',
        );
        LogService.instance.log('[MPV] vf: hardware failed');

        final report = await LogService.instance.exportFormattedLogsWithServerLogs(
          proxyBaseUrl: 'http://127.0.0.1:8090',
          httpClient: mockHttp,
        );

        expect(report, contains('Myou Diagnostics Report'));
        expect(report, contains('CRASH_NATIVE'));
        expect(report, contains('11 (SIGSEGV)'));
        expect(report, contains('Bad state: boom'));
        expect(report, contains('[MYOU_PLAYER] old line'));
        expect(report, contains('[MPV] vf: hardware failed'));
        expect(report, contains('[STREAM] vid1:137 -> HTTP 206'));
      },
    );

    test(
      'uploadLogs posts dpaste.org format=url fields, strips quotes, and throws clean error on non-2xx status',
      () async {
        LogService.instance.log('[PROXY] resolveVideo ok');

        final okClient = MockClient((req) async {
          if (req.url.toString() == 'https://dpaste.org/api/') {
            expect(req.method, 'POST');
            expect(req.bodyFields['format'], 'url');
            expect(req.bodyFields['expires'], '604800');
            expect(req.bodyFields['lexer'], '_text');
            expect(req.bodyFields['content'], contains('[PROXY] resolveVideo ok'));
            return http.Response('"https://dpaste.org/AbCdE"\n', 201);
          }
          return http.Response('{"logs":[]}', 200);
        });

        final link = await LogService.instance.uploadLogs(httpClient: okClient);
        expect(link, 'https://dpaste.org/AbCdE');

        final failClient = MockClient((req) async {
          if (req.url.toString() == 'https://dpaste.org/api/') {
            return http.Response('rate limited', 429);
          }
          return http.Response('{"logs":[]}', 200);
        });
        await expectLater(
          () => LogService.instance.uploadLogs(httpClient: failClient),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf(contains('HTTP 429'), isNot(contains('Error uploading logs: Exception:'))),
            ),
          ),
        );
      },
    );
  });
}
