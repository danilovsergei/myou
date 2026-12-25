import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/http_client_utils.dart';
import 'package:test/test.dart';

void main() {
  group('http_client_utils', () {
    test('sendHttpRequestWithTimeout aborts stalled upstream request', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final release = Completer<void>();
      addTearDown(() {
        if (!release.isCompleted) release.complete();
      });
      server.listen((req) async {
        await release.future;
        try {
          req.response.statusCode = HttpStatus.ok;
          await req.response.close();
        } catch (_) {
          // Request may already be aborted after client timeout.
        }
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      await expectLater(
        () => sendHttpRequestWithTimeout(
          client,
          'GET',
          Uri.parse('http://127.0.0.1:${server.port}/hang'),
          timeout: const Duration(milliseconds: 60),
          timeoutMessage: 'stalled test request',
        ),
        throwsA(
            isA<TimeoutException>().having((e) => e.message, 'message', 'stalled test request')),
      );
    });

    test('readUtf8StreamWithTimeout reads body, enforces maxBytes, and supports truncation',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.add(utf8.encode('0123456789'));
        await req.response.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final okResp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${server.port}/ok'),
        timeout: const Duration(seconds: 2),
      );
      expect(await readUtf8StreamWithTimeout(okResp, const Duration(seconds: 2)), '0123456789');

      final bigResp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${server.port}/big'),
        timeout: const Duration(seconds: 2),
      );
      await expectLater(
        () => readUtf8StreamWithTimeout(bigResp, const Duration(seconds: 2), maxBytes: 5),
        throwsA(isA<HttpException>()),
      );

      final truncResp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${server.port}/trunc'),
        timeout: const Duration(seconds: 2),
      );
      expect(
        await readUtf8StreamWithTimeout(
          truncResp,
          const Duration(seconds: 2),
          maxBytes: 5,
          truncateOnOverflow: true,
        ),
        '01234',
      );
    });

    Future<({int port, Completer<void> disconnected})> startDrippingServer({
      int statusCode = HttpStatus.ok,
      List<int> chunk = const [0x61],
      Duration interval = const Duration(milliseconds: 20),
    }) async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final disconnected = Completer<void>();
      final release = Completer<void>();
      final timers = <Timer>[];
      addTearDown(() {
        for (final t in timers) {
          t.cancel();
        }
        if (!release.isCompleted) release.complete();
      });
      server.listen((req) async {
        req.response.bufferOutput = false;
        req.response.statusCode = statusCode;
        final timer = Timer.periodic(interval, (_) {
          try {
            req.response.add(chunk);
          } catch (_) {
            if (!disconnected.isCompleted) disconnected.complete();
          }
        });
        timers.add(timer);
        unawaited(
          req.response.done.then(
            (_) {
              if (!disconnected.isCompleted) disconnected.complete();
            },
            onError: (_) {
              if (!disconnected.isCompleted) disconnected.complete();
            },
          ),
        );
        await release.future;
        timer.cancel();
      });
      return (port: server.port, disconnected: disconnected);
    }

    test('readUtf8StreamWithTimeout enforces total deadline against slow-drip upstream', () async {
      final upstream = await startDrippingServer(interval: const Duration(milliseconds: 25));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final resp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${upstream.port}/drip'),
        timeout: const Duration(seconds: 2),
      );
      final deadline = DateTime.now().add(const Duration(milliseconds: 90));
      await expectLater(
        () => readUtf8StreamWithTimeout(
          resp,
          const Duration(milliseconds: 90),
          deadline: deadline,
          timeoutMessage: 'drip exceeded deadline',
        ),
        throwsA(
          isA<TimeoutException>().having((e) => e.message, 'message', 'drip exceeded deadline'),
        ),
      );
      await upstream.disconnected.future.timeout(const Duration(seconds: 2));
    });

    test('cancelHttpResponse cancels response stream so upstream observes disconnect', () async {
      final upstream = await startDrippingServer(
        statusCode: HttpStatus.forbidden,
        chunk: List<int>.filled(1024, 0x78),
      );

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final resp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${upstream.port}/stall403'),
        timeout: const Duration(seconds: 2),
      );
      await cancelHttpResponse(resp).timeout(const Duration(seconds: 2));
      await expectLater(
          upstream.disconnected.future.timeout(const Duration(seconds: 2)), completes);
    });

    test('readUtf8StreamWithTimeout cancels upstream when deadline is already expired', () async {
      final upstream = await startDrippingServer(chunk: List<int>.filled(1024, 0x62));

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final resp = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${upstream.port}/expired'),
        timeout: const Duration(seconds: 2),
      );
      final expiredDeadline = DateTime.now().subtract(const Duration(milliseconds: 1));
      await expectLater(
        () => readUtf8StreamWithTimeout(
          resp,
          const Duration(seconds: 5),
          deadline: expiredDeadline,
          timeoutMessage: 'already expired',
        ),
        throwsA(
          isA<TimeoutException>()
              .having((e) => e.message, 'message', 'already expired')
              .having((e) => e.duration, 'duration', const Duration(seconds: 5)),
        ),
      );
      await upstream.disconnected.future.timeout(const Duration(seconds: 2));
    });

    test('sendHttpRequestWithTimeout aborts request when configure throws', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final receivedPaths = <String>[];
      server.listen((req) async {
        receivedPaths.add(req.uri.path);
        req.response.statusCode = HttpStatus.ok;
        await req.response.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      HttpClientRequest? capturedReq;
      await expectLater(
        () => sendHttpRequestWithTimeout(
          client,
          'POST',
          Uri.parse('http://127.0.0.1:${server.port}/boom'),
          timeout: const Duration(seconds: 2),
          configure: (req) {
            capturedReq = req;
            throw StateError('configure failed');
          },
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'configure failed')),
      );
      expect(capturedReq, isNotNull);
      await expectLater(
        () => capturedReq!.done,
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'configure failed')),
      );
      final sentinel = await sendHttpRequestWithTimeout(
        client,
        'GET',
        Uri.parse('http://127.0.0.1:${server.port}/sentinel'),
        timeout: const Duration(seconds: 2),
      );
      await cancelHttpResponse(sentinel);
      expect(receivedPaths, ['/sentinel']);
    });

    test('openValidatedUpstreamWithRedirects handles redirects and rejects SSRF targets', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        switch (req.uri.path) {
          case '/rel':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/final');
          case '/final':
            req.response.statusCode = HttpStatus.ok;
            req.response.write('OK');
          case '/ssrf':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, 'http://evil.invalid/x');
          case '/noloc':
            req.response.statusCode = HttpStatus.found;
          case '/loop':
            req.response.statusCode = HttpStatus.found;
            req.response.headers.set(HttpHeaders.locationHeader, '/loop');
          default:
            req.response.statusCode = HttpStatus.notFound;
        }
        await req.response.close();
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final base = Uri.parse('http://127.0.0.1:${server.port}');
      Future<HttpClientResponse> open(Uri u) => sendHttpRequestWithTimeout(
            client,
            'GET',
            u,
            timeout: const Duration(seconds: 2),
            configure: (r) => r.followRedirects = false,
          );

      final ok = await openValidatedUpstreamWithRedirects(
        initialUri: base.resolve('/rel'),
        extraAllowedHosts: const {'127.0.0.1'},
        open: open,
      );
      expect(ok.effectiveUri.path, '/final');
      expect(await readUtf8StreamWithTimeout(ok.resp, const Duration(seconds: 2)), 'OK');

      await expectLater(
        () => openValidatedUpstreamWithRedirects(
          initialUri: base.resolve('/ssrf'),
          extraAllowedHosts: const {'127.0.0.1'},
          open: open,
        ),
        throwsA(isA<DisallowedUpstreamUriException>()),
      );
      await expectLater(
        () => openValidatedUpstreamWithRedirects(
          initialUri: base.resolve('/noloc'),
          extraAllowedHosts: const {'127.0.0.1'},
          open: open,
        ),
        throwsA(isA<HttpException>().having((e) => e.message, 'msg', contains('Location'))),
      );
      await expectLater(
        () => openValidatedUpstreamWithRedirects(
          initialUri: base.resolve('/loop'),
          extraAllowedHosts: const {'127.0.0.1'},
          open: open,
          maxRedirects: 2,
        ),
        throwsA(isA<HttpException>().having((e) => e.message, 'msg', contains('too many'))),
      );
    });

    test('runUpstreamMapped maps TlsException to 502', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        await runUpstreamMapped<void>(
          req,
          () async => throw const TlsException('handshake failed'),
          sendJson: (r, status, payload) async {
            r.response.statusCode = status;
            r.response.write(payload['error']);
            await r.response.close();
          },
          log: (_) {},
        );
      });

      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:${server.port}/tls'));
      final resp = await req.close();
      final body = await readUtf8StreamWithTimeout(resp, const Duration(seconds: 2));
      expect(resp.statusCode, HttpStatus.badGateway);
      expect(body, 'handshake failed');
    });
  });
}
