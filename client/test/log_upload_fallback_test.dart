import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/log_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(() {
    LogService.instance.resetForTesting();
  });

  group('LogService.uploadLogs proxy relay fallback', () {
    test(
      'falls back to proxy /api/logs/upload when dpaste.org returns 403 HTML Security Check',
      () async {
        LogService.instance.log('[MYOU_PLAYER] vpn test entry');
        final requests = <String>[];

        final client = MockClient((req) async {
          requests.add('${req.method} ${req.url}');
          if (req.url.toString() == 'https://dpaste.org/api/') {
            return http.Response(
              '<!DOCTYPE html><html><head><title>Security Check</title></head><body>blocked</body></html>',
              403,
            );
          }
          if (req.url.toString() == 'http://127.0.0.1:8090/api/logs/upload') {
            expect(req.method, 'POST');
            expect(req.headers['content-type'], contains('text/plain'));
            expect(req.body, contains('[MYOU_PLAYER] vpn test entry'));
            return http.Response(jsonEncode({'url': 'https://dpaste.org/FromProxy'}), 200);
          }
          return http.Response(jsonEncode({'logs': []}), 200);
        });

        final url = await LogService.instance.uploadLogs(
          proxyBaseUrl: 'http://127.0.0.1:8090',
          httpClient: client,
        );
        expect(url, 'https://dpaste.org/FromProxy');
        expect(
          requests,
          containsAllInOrder([
            'POST https://dpaste.org/api/',
            'POST http://127.0.0.1:8090/api/logs/upload',
          ]),
        );
      },
    );

    test(
      'falls back to proxy when dpaste.org throws SocketException or TimeoutException',
      () async {
        LogService.instance.log('[PROXY] network blip');
        for (final err in [
          const SocketException('Connection reset'),
          TimeoutException('timed out'),
        ]) {
          final client = MockClient((req) async {
            if (req.url.toString() == 'https://dpaste.org/api/') {
              throw err;
            }
            if (req.url.toString() == 'http://127.0.0.1:8090/api/logs/upload') {
              return http.Response(jsonEncode({'url': 'https://dpaste.org/AfterErr'}), 200);
            }
            return http.Response(jsonEncode({'logs': []}), 200);
          });

          final url = await LogService.instance.uploadLogs(
            proxyBaseUrl: 'http://127.0.0.1:8090',
            httpClient: client,
          );
          expect(url, 'https://dpaste.org/AfterErr');
        }
      },
    );

    test(
      'falls back to proxy when dpaste returns 200 with HTML or URL containing whitespace',
      () async {
        LogService.instance.log('[MYOU_PLAYER] invalid 200');
        for (final body in ['<html>not a url</html>', 'https://dpaste.org/AbC\njunk']) {
          final client = MockClient((req) async {
            if (req.url.toString() == 'https://dpaste.org/api/') {
              return http.Response(body, 200);
            }
            if (req.url.toString() == 'http://127.0.0.1:8090/api/logs/upload') {
              return http.Response(jsonEncode({'url': 'https://dpaste.org/FromRelay'}), 200);
            }
            return http.Response(jsonEncode({'logs': []}), 200);
          });

          final url = await LogService.instance.uploadLogs(
            proxyBaseUrl: 'http://127.0.0.1:8090',
            httpClient: client,
          );
          expect(url, 'https://dpaste.org/FromRelay');
        }
      },
    );

    test(
      'throws combined direct and relay errors when both dpaste (403 HTML) and proxy (502) fail',
      () async {
        LogService.instance.log('[MYOU_PLAYER] both fail');
        final client = MockClient((req) async {
          if (req.url.toString() == 'https://dpaste.org/api/') {
            return http.Response(
              '<!DOCTYPE html><html><head><title>Security Check</title></head><body>data:font/woff2;base64,AAAA</body></html>',
              403,
            );
          }
          if (req.url.toString() == 'http://127.0.0.1:8090/api/logs/upload') {
            return http.Response(jsonEncode({'error': 'upstream failed'}), 502);
          }
          return http.Response(jsonEncode({'logs': []}), 200);
        });

        await expectLater(
          () => LogService.instance.uploadLogs(
            proxyBaseUrl: 'http://127.0.0.1:8090',
            httpClient: client,
          ),
          throwsA(
            isA<Exception>().having(
              (e) => e.toString(),
              'message',
              allOf(
                contains('HTTP 403 (Security Check)'),
                contains('proxy relay failed'),
                contains('502'),
                contains('upstream failed'),
                isNot(contains('<!DOCTYPE')),
                isNot(contains('base64')),
              ),
            ),
          ),
        );
      },
    );
  });
}
