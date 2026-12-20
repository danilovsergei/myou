import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';

void main() {
  test('reportWatchProgress POSTs JSON payload with expected headers and body', () async {
    http.Request? captured;
    final client = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((req) async {
        captured = req;
        return http.Response('{"status":"accepted"}', 202);
      }),
    );

    final payload = {
      'sessionId': 'sess_1',
      'event': 'progress',
      'st': 5.0,
      'et': 65.0,
      'positionSec': 65.0,
      'durationSec': 120.0,
      'isLive': false,
    };

    await client.reportWatchProgress(videoId: 'abc123', payload: payload);

    expect(captured, isNotNull);
    expect(captured!.method, 'POST');
    expect(captured!.url.toString(), 'http://127.0.0.1:8090/api/watch-progress/abc123');
    expect(captured!.headers['content-type'], contains('application/json'));
    expect(jsonDecode(captured!.body), payload);

    client.dispose();
  });

  test('reportWatchProgress is best-effort and does not throw or clear isConnected on failures', () async {
    var call = 0;
    final client = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((req) async {
        call++;
        if (call == 1) {
          return http.Response('{"status":"ok"}', 200);
        }
        if (call == 2) {
          return http.Response('{"error":"boom"}', 500);
        }
        throw const SocketException('network down');
      }),
    );

    expect(await client.checkHealth(), isTrue);
    expect(client.isConnected, isTrue);

    await expectLater(
      client.reportWatchProgress(
        videoId: 'abc123',
        payload: {'sessionId': 's1', 'event': 'start', 'positionSec': 5},
      ),
      completes,
    );
    expect(client.isConnected, isTrue);

    await expectLater(
      client.reportWatchProgress(
        videoId: 'abc123',
        payload: {'sessionId': 's1', 'event': 'progress', 'positionSec': 65},
      ),
      completes,
    );
    expect(client.isConnected, isTrue);

    client.dispose();
  });
}
