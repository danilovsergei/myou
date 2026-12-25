import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_transport.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('InnertubeTransport', () {
    test('buildHeaders omits auth/cookie when cookies is null and sets them when provided', () {
      final transport = InnertubeTransport(
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );

      final anon = transport.buildHeaders(referer: 'https://www.youtube.com/');
      expect(anon['Origin'], InnertubeTransport.origin);
      expect(anon.containsKey('Cookie'), isFalse);
      expect(anon.containsKey('Authorization'), isFalse);

      final snapshot = YouTubeCookieSnapshot(
        cookieHeader: 'SID=abc; SAPISID=sapi_val',
        sapisid: 'sapi_val',
        userAgent: 'CustomUA/1.0',
      );
      final headers = transport.buildHeaders(
        referer: 'https://www.youtube.com/watch?v=test123',
        cookies: snapshot,
      );
      expect(headers['Referer'], 'https://www.youtube.com/watch?v=test123');
      expect(headers['User-Agent'], 'CustomUA/1.0');
      expect(headers['Cookie'], 'SID=abc; SAPISID=sapi_val');
      expect(headers['Authorization'], startsWith('SAPISIDHASH '));
    });

    test('requireCookies rejects missing provider, null snapshot, and empty cookie header',
        () async {
      final noProvider = InnertubeTransport(
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      await expectLater(() => noProvider.requireCookies('Subs'), throwsStateError);

      final nullSnap = InnertubeTransport(
        cookieProvider: FakeCookieProvider(null),
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      await expectLater(() => nullSnap.requireCookies('Subs'), throwsStateError);

      final emptySnap = InnertubeTransport(
        cookieProvider: FakeCookieProvider(YouTubeCookieSnapshot(cookieHeader: '', sapisid: '')),
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      await expectLater(() => emptySnap.requireCookies('Subs'), throwsStateError);
    });

    test('postBrowsePage handles browseId, continuation, auth errors, 500, and non-map JSON',
        () async {
      final bodies = <Map<String, dynamic>>[];
      var response = (statusCode: 200, body: '{"responseContext":{}}');
      final transport = InnertubeTransport(
        transport: (uri, headers, body) async {
          bodies.add(jsonDecode(body) as Map<String, dynamic>);
          return response;
        },
      );

      final ok = await transport.postBrowsePage(
        browseId: 'FEsubscriptions',
        headers: const {},
        logTag: 'SUB',
        page: 0,
      );
      expect(ok, isA<Map<String, dynamic>>());
      expect(bodies.last['browseId'], 'FEsubscriptions');
      expect(bodies.last.containsKey('continuation'), isFalse);

      await transport.postBrowsePage(
        browseId: 'FEsubscriptions',
        headers: const {},
        logTag: 'SUB',
        page: 1,
        continuationToken: 'tok_2',
      );
      expect(bodies.last['continuation'], 'tok_2');
      expect(bodies.last.containsKey('browseId'), isFalse);

      response = (statusCode: 401, body: '');
      await expectLater(
        () => transport.postBrowsePage(browseId: 'FE', headers: const {}, logTag: 'SUB', page: 0),
        throwsA(isA<InnertubeAuthException>().having((e) => e.statusCode, 'statusCode', 401)),
      );

      response = (statusCode: 403, body: '');
      await expectLater(
        () => transport.postBrowsePage(browseId: 'FE', headers: const {}, logTag: 'SUB', page: 0),
        throwsA(isA<InnertubeAuthException>().having((e) => e.statusCode, 'statusCode', 403)),
      );

      response = (statusCode: 500, body: 'oops');
      await expectLater(
        () => transport.postBrowsePage(browseId: 'FE', headers: const {}, logTag: 'SUB', page: 0),
        throwsA(isA<HttpException>()),
      );

      response = (statusCode: 200, body: '[]');
      await expectLater(
        () => transport.postBrowsePage(browseId: 'FE', headers: const {}, logTag: 'SUB', page: 0),
        throwsFormatException,
      );

      response = (
        statusCode: 200,
        body: jsonEncode(loggedInResponseContext('0')),
      );
      await expectLater(
        () => transport.postBrowsePage(browseId: 'FE', headers: const {}, logTag: 'SUB', page: 0),
        throwsA(isA<InnertubeAuthException>()),
      );
    });

    test('withAuthRetry refreshes once on auth error and handles failure branches cleanly',
        () async {
      final initial = YouTubeCookieSnapshot(cookieHeader: 'SID=stale', sapisid: 's1');
      final fresh = YouTubeCookieSnapshot(cookieHeader: 'SID=fresh', sapisid: 's2');
      final provider = FakeRefreshableCookieProvider(current: initial, refreshed: fresh);
      final transport = InnertubeTransport(
        cookieProvider: provider,
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );

      final seenCookies = <String>[];
      final result = await transport.withAuthRetry<String>(
        logTag: 'SUB',
        cookies: initial,
        action: (snap) async {
          seenCookies.add(snap.cookieHeader);
          if (snap.cookieHeader == 'SID=stale') throw const InnertubeAuthException('expired');
          return 'ok';
        },
      );
      expect(result, 'ok');
      expect(seenCookies, ['SID=stale', 'SID=fresh']);
      expect(provider.refreshCalls, 1);

      // Second auth error must not loop.
      var attempts = 0;
      await expectLater(
        () => transport.withAuthRetry<String>(
          logTag: 'SUB',
          cookies: initial,
          action: (_) async {
            attempts++;
            throw const InnertubeAuthException('still expired');
          },
        ),
        throwsA(isA<StateError>()),
      );
      expect(attempts, 2);

      // Non-refreshable provider calls onAuthFailure.
      var onFailureCalled = false;
      final staticTransport = InnertubeTransport(
        cookieProvider: FakeCookieProvider(initial),
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      await expectLater(
        staticTransport.withAuthRetry<String>(
          logTag: 'SUB',
          cookies: initial,
          action: (_) async => throw const InnertubeAuthException('denied'),
          onAuthFailure: (e) async {
            onFailureCalled = true;
            return 'fallback';
          },
        ),
        completion('fallback'),
      );
      expect(onFailureCalled, isTrue);

      // Empty refreshed snapshot fails loudly without retrying.
      final emptyRefresh = InnertubeTransport(
        cookieProvider: FakeRefreshableCookieProvider(current: initial, refreshed: null),
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );
      await expectLater(
        () => emptyRefresh.withAuthRetry<String>(
          logTag: 'SUB',
          cookies: initial,
          action: (_) async => throw const InnertubeAuthException('denied'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('throwPublicAuthError formats bracketed logTag and HttpException for status', () {
      final transport = InnertubeTransport(
        transport: (uri, headers, body) async => (statusCode: 200, body: '{}'),
      );

      expect(
        () => transport.throwPublicAuthError('SUB', const InnertubeAuthException('logged_in=0')),
        throwsA(isA<StateError>().having((e) => e.message, 'message', startsWith('[SUB] '))),
      );
      expect(
        () => transport.throwPublicAuthError(
          'SUB',
          const InnertubeAuthException('HTTP 403', statusCode: 403),
        ),
        throwsA(isA<HttpException>()),
      );
    });

    test('postJson sends UTF-8 encoded non-ASCII request body over loopback HTTP', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      String? receivedContentType;
      String? receivedBody;
      server.listen((req) async {
        receivedContentType = req.headers.contentType?.toString();
        receivedBody = await utf8.decodeStream(req);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.contentType = ContentType.json;
        req.response.write('{"ok":true}');
        await req.response.close();
      });

      final transport = InnertubeTransport();
      addTearDown(transport.close);

      const query = 'Привет 世界 🎬';
      final payload = jsonEncode({'query': query});
      final headers = transport.buildHeaders(referer: 'https://www.youtube.com/');
      final res = await transport.postJson(
        Uri.parse('http://127.0.0.1:${server.port}/youtubei/v1/search'),
        headers,
        payload,
      );

      expect(res.statusCode, HttpStatus.ok);
      expect(receivedContentType, contains('charset=utf-8'));
      expect(jsonDecode(receivedBody!), {'query': query});
    });
  });
}
