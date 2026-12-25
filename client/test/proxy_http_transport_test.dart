import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_http_transport.dart';

import 'test_helpers/tracking_http_client.dart';

void main() {
  group('ProxyHttpTransport', () {
    test('normalizeBaseUrl trims whitespace, keeps https portless URL, and defaults http port', () {
      expect(ProxyHttpTransport.normalizeBaseUrl('  '), ProxyHttpTransport.defaultBaseUrl);
      expect(ProxyHttpTransport.normalizeBaseUrl('  myou.local/  '), 'http://myou.local:8090');
      expect(ProxyHttpTransport.normalizeBaseUrl('192.0.2.10'), 'http://192.0.2.10:8090');
      expect(ProxyHttpTransport.normalizeBaseUrl('192.0.2.10:8095/'), 'http://192.0.2.10:8095');
      expect(
        ProxyHttpTransport.normalizeBaseUrl('https://proxy.example.com///'),
        'https://proxy.example.com',
      );
      expect(
        ProxyHttpTransport.normalizeBaseUrl('http://127.0.0.1:9000/'),
        'http://127.0.0.1:9000',
      );
      expect(ProxyHttpTransport.normalizeBaseUrl('http://[::1]'), 'http://[::1]:8090');
      expect(
        ProxyHttpTransport.normalizeBaseUrl('http://proxy.local/api'),
        'http://proxy.local:8090/api',
      );
    });

    test('isRetryableTransportError classifies transient transport exceptions', () {
      expect(ProxyHttpTransport.isRetryableTransportError(TimeoutException('t')), isTrue);
      expect(ProxyHttpTransport.isRetryableTransportError(const SocketException('s')), isTrue);
      expect(ProxyHttpTransport.isRetryableTransportError(http.ClientException('c')), isTrue);
      expect(ProxyHttpTransport.isRetryableTransportError(const HttpException('h')), isTrue);
      expect(ProxyHttpTransport.isRetryableTransportError(const HandshakeException('hs')), isTrue);
      expect(ProxyHttpTransport.isRetryableTransportError(const FormatException('f')), isFalse);
    });

    test('resetClient(ifSameAs:) skips duplicate reset for already-replaced client', () {
      final created = <TrackingHttpClient>[];
      final transport = ProxyHttpTransport.withClientFactory(
        initialRequestTimeout: const Duration(seconds: 2),
        retryRequestTimeout: const Duration(seconds: 2),
        retryDelay: Duration.zero,
        maxRetries: 1,
        httpClientFactory: () {
          final client = TrackingHttpClient((_) async => http.Response('ok', 200));
          created.add(client);
          return client;
        },
      );
      addTearDown(transport.dispose);

      final first = transport.client;
      transport.resetClient(ifSameAs: first);
      expect(created, hasLength(2));
      expect(created.first.closed, isTrue);

      transport.resetClient(ifSameAs: first);
      expect(created, hasLength(2));
      expect(created.last.closed, isFalse);

      transport.dispose();
      expect(created.last.closed, isTrue);
    });

    test('getWithFreshSocketRetry does not retry non-transport exceptions', () async {
      var attempts = 0;
      final transport = ProxyHttpTransport(
        initialRequestTimeout: const Duration(seconds: 2),
        retryRequestTimeout: const Duration(seconds: 2),
        retryDelay: Duration.zero,
        maxRetries: 2,
        httpClient: MockClient((_) async {
          attempts++;
          throw const FormatException('bad payload');
        }),
      );
      addTearDown(transport.dispose);

      await expectLater(
        () => transport.getWithFreshSocketRetry(
          Uri.parse('http://127.0.0.1:8090/health'),
          label: 'badPayload',
        ),
        throwsFormatException,
      );
      expect(attempts, 1);
    });

    test('getWithFreshSocketRetry notifies onExhausted after final retry', () async {
      var exhausted = false;
      var attempts = 0;
      final transport = ProxyHttpTransport.withClientFactory(
        initialRequestTimeout: const Duration(seconds: 2),
        retryRequestTimeout: const Duration(seconds: 2),
        retryDelay: Duration.zero,
        maxRetries: 1,
        httpClientFactory: () => MockClient((_) async {
          attempts++;
          throw const SocketException('offline');
        }),
      );
      addTearDown(transport.dispose);

      await expectLater(
        () => transport.getWithFreshSocketRetry(
          Uri.parse('http://127.0.0.1:8090/health'),
          label: 'offline',
          onExhausted: () => exhausted = true,
        ),
        throwsA(isA<SocketException>()),
      );
      expect(attempts, 2);
      expect(exhausted, isTrue);
    });
  });

  group('ProxyHttpTransport.normalizeBaseUrl & validateBaseUrl', () {
    test('handles uppercase scheme, empty host, and bare IPv6', () {
      expect(ProxyHttpTransport.normalizeBaseUrl('HTTPS://MyHost.local/'), 'HTTPS://MyHost.local');
      expect(ProxyHttpTransport.normalizeBaseUrl('http://'), 'http://');
      expect(ProxyHttpTransport.normalizeBaseUrl('::1'), 'http://[::1]:8090');
      expect(
        ProxyHttpTransport.normalizeBaseUrl('2001:db8::1/api'),
        'http://[2001:db8::1]:8090/api',
      );
    });

    test('validateBaseUrl rejects invalid ports and accepts valid HTTP URLs', () {
      expect(
        ProxyHttpTransport.validateBaseUrl('http://127.0.0.1:0'),
        contains('Port must be between 1 and 65535'),
      );
      expect(
        ProxyHttpTransport.validateBaseUrl('http://127.0.0.1:99999'),
        contains('Port must be between 1 and 65535'),
      );
      expect(
        ProxyHttpTransport.validateBaseUrl('http://user:pass@127.0.0.1:8090'),
        contains('credentials, query parameters, or fragments'),
      );
      expect(
        ProxyHttpTransport.validateBaseUrl('http://127.0.0.1:8090?foo=bar'),
        contains('credentials, query parameters, or fragments'),
      );
      expect(
        ProxyHttpTransport.validateBaseUrl('http://127.0.0.1:8090#frag'),
        contains('credentials, query parameters, or fragments'),
      );
      expect(ProxyHttpTransport.validateBaseUrl('http://127.0.0.1:8090'), isNull);
    });
  });
}
