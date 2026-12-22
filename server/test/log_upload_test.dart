import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_server/log_uploader.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

class _FakeLogUploader implements LogUploader {
  Future<String> Function(String content)? onUpload;

  @override
  Future<String> upload(String content) async {
    if (onUpload != null) return onUpload!(content);
    return 'https://dpaste.org/AbCdE';
  }

  @override
  void close() {}
}

void main() {
  group('DpasteLogUploader', () {
    late HttpServer fakeDpaste;
    late HttpServer fakePasteRs;
    int dpasteStatus = HttpStatus.created;
    String dpasteBody = '"https://dpaste.org/AbCdE"\n';
    int pasteRsStatus = HttpStatus.created;
    String pasteRsBody = 'https://paste.rs/ZyxWv\n';
    late List<({String method, String? contentType, String body})> dpasteRequests;
    late List<({String method, String? contentType, String body})> pasteRsRequests;

    setUp(() async {
      dpasteRequests = [];
      pasteRsRequests = [];
      dpasteStatus = HttpStatus.created;
      dpasteBody = '"https://dpaste.org/AbCdE"\n';
      pasteRsStatus = HttpStatus.created;
      pasteRsBody = 'https://paste.rs/ZyxWv\n';

      fakeDpaste = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fakeDpaste.listen((req) async {
        final body = await utf8.decodeStream(req);
        dpasteRequests.add((
          method: req.method,
          contentType: req.headers.value('content-type'),
          body: body,
        ));
        req.response.statusCode = dpasteStatus;
        req.response.write(dpasteBody);
        await req.response.close();
      });

      fakePasteRs = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fakePasteRs.listen((req) async {
        final body = await utf8.decodeStream(req);
        pasteRsRequests.add((
          method: req.method,
          contentType: req.headers.value('content-type'),
          body: body,
        ));
        req.response.statusCode = pasteRsStatus;
        req.response.write(pasteRsBody);
        await req.response.close();
      });
    });

    tearDown(() async {
      await fakeDpaste.close(force: true);
      await fakePasteRs.close(force: true);
    });

    test('posts form-urlencoded payload to dpaste.org and returns unquoted URL', () async {
      final uploader = DpasteLogUploader(
        dpasteUri: Uri.parse('http://127.0.0.1:${fakeDpaste.port}/api/'),
        fallbackPasteRsUri: Uri.parse('http://127.0.0.1:${fakePasteRs.port}/'),
      );
      addTearDown(uploader.close);

      final url = await uploader.upload('line 1\nline 2');
      expect(url, 'https://dpaste.org/AbCdE');
      expect(dpasteRequests, hasLength(1));
      expect(pasteRsRequests, isEmpty);

      final req = dpasteRequests.single;
      expect(req.method, 'POST');
      expect(req.contentType, contains('application/x-www-form-urlencoded'));
      final fields = Uri.splitQueryString(req.body);
      expect(fields['content'], 'line 1\nline 2');
      expect(fields['format'], 'url');
      expect(fields['expires'], '604800');
      expect(fields['lexer'], '_text');
    });

    test('falls back to paste.rs when dpaste returns 403 Security Check HTML or invalid 200 body', () async {
      final uploader = DpasteLogUploader(
        dpasteUri: Uri.parse('http://127.0.0.1:${fakeDpaste.port}/api/'),
        fallbackPasteRsUri: Uri.parse('http://127.0.0.1:${fakePasteRs.port}/'),
      );
      addTearDown(uploader.close);

      dpasteStatus = HttpStatus.forbidden;
      dpasteBody = '<!DOCTYPE html><html><head><title>Security Check</title></head><body>blocked</body></html>';

      final url1 = await uploader.upload('vpn log payload');
      expect(url1, 'https://paste.rs/ZyxWv');
      expect(pasteRsRequests, hasLength(1));
      expect(pasteRsRequests.single.contentType, contains('text/plain'));
      expect(pasteRsRequests.single.body, 'vpn log payload');

      dpasteStatus = HttpStatus.ok;
      dpasteBody = '<html>not a url</html>';
      final url2 = await uploader.upload('second payload');
      expect(url2, 'https://paste.rs/ZyxWv');
      expect(pasteRsRequests, hasLength(2));
    });

    test('throws sanitized 502 error when both dpaste (HTML Security Check) and paste.rs fail', () async {
      dpasteStatus = HttpStatus.forbidden;
      dpasteBody =
          '<!DOCTYPE html><html><head><title>Security Check</title></head><body>data:font/woff2;base64,AAA</body></html>';
      pasteRsStatus = HttpStatus.serviceUnavailable;
      pasteRsBody = 'temporarily unavailable';

      final uploader = DpasteLogUploader(
        dpasteUri: Uri.parse('http://127.0.0.1:${fakeDpaste.port}/api/'),
        fallbackPasteRsUri: Uri.parse('http://127.0.0.1:${fakePasteRs.port}/'),
      );
      addTearDown(uploader.close);

      await expectLater(
        () => uploader.upload('logs'),
        throwsA(
          isA<LogUploadException>()
              .having((e) => e.statusCode, 'statusCode', HttpStatus.badGateway)
              .having((e) => e.message, 'message', allOf(contains('Security Check'), isNot(contains('<!DOCTYPE')), isNot(contains('base64')))),
        ),
      );
    });

    test('throws 400 on empty or whitespace-only content', () async {
      final uploader = DpasteLogUploader(
        dpasteUri: Uri.parse('http://127.0.0.1:${fakeDpaste.port}/api/'),
        fallbackPasteRsUri: null,
      );
      addTearDown(uploader.close);

      await expectLater(
        () => uploader.upload('   \n  '),
        throwsA(isA<LogUploadException>().having((e) => e.statusCode, 'statusCode', HttpStatus.badRequest)),
      );
    });

    test('falls back to paste.rs when dpaste returns malformed non-UTF-8 bytes or internal-whitespace URL', () async {
      final rawServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => rawServer.close(force: true));
      var mode = 'bad_utf8';
      rawServer.listen((req) async {
        await req.drain<void>();
        req.response.statusCode = HttpStatus.ok;
        if (mode == 'bad_utf8') {
          req.response.add([0xFF, 0xFE, 0xFD]);
        } else {
          req.response.write('https://dpaste.org/AbC\njunk');
        }
        await req.response.close();
      });

      final uploader = DpasteLogUploader(
        dpasteUri: Uri.parse('http://127.0.0.1:${rawServer.port}/api/'),
        fallbackPasteRsUri: Uri.parse('http://127.0.0.1:${fakePasteRs.port}/'),
      );
      addTearDown(uploader.close);

      expect(await uploader.upload('bad utf8 test'), 'https://paste.rs/ZyxWv');
      mode = 'whitespace_url';
      expect(await uploader.upload('whitespace url test'), 'https://paste.rs/ZyxWv');
    });
  });

  group('MyouProxyServer POST /api/logs/upload', () {
    Future<({int statusCode, String? allow, Map<String, dynamic> json})> send(
      HttpClient client,
      String method,
      Uri uri, {
      Uint8List? body,
      String? contentType,
    }) async {
      final req = await client.openUrl(method, uri);
      if (contentType != null) req.headers.set('content-type', contentType);
      if (body != null) req.add(body);
      final resp = await req.close();
      final text = await utf8.decodeStream(resp);
      return (
        statusCode: resp.statusCode,
        allow: resp.headers.value('allow'),
        json: jsonDecode(text) as Map<String, dynamic>,
      );
    }

    test('handles text/plain, JSON, 405, 400 empty, 413 oversized, and 502 propagation', () async {
      String? seenContent;
      LogUploadException? nextError;
      final fake = _FakeLogUploader()
        ..onUpload = (content) async {
          if (nextError != null) throw nextError;
          seenContent = content;
          return 'https://dpaste.org/RelayOk';
        };

      final server = MyouProxyServer(httpPort: 0, udpPort: 0, logUploader: fake);
      await server.start();
      final client = HttpClient();
      final uri = Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/logs/upload');
      try {
        // GET -> 405
        final getRes = await send(client, 'GET', uri);
        expect(getRes.statusCode, HttpStatus.methodNotAllowed);
        expect(getRes.allow, contains('POST'));

        // Empty body -> 400
        final emptyRes = await send(client, 'POST', uri, body: Uint8List(0), contentType: 'text/plain');
        expect(emptyRes.statusCode, HttpStatus.badRequest);

        // Oversized (> 1 MB) -> 413
        final tooBig = Uint8List.fromList(List.filled(1024 * 1024 + 1, 65));
        final bigRes = await send(client, 'POST', uri, body: tooBig, contentType: 'text/plain');
        expect(bigRes.statusCode, HttpStatus.requestEntityTooLarge);

        // Malformed UTF-8 -> 400
        final badUtf8Res = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList([0xFF, 0xFE, 0xFD]),
          contentType: 'text/plain',
        );
        expect(badUtf8Res.statusCode, HttpStatus.badRequest);

        // Malformed JSON / missing content field -> 400
        final badJsonRes = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList(utf8.encode('{bad json')),
          contentType: 'application/json',
        );
        expect(badJsonRes.statusCode, HttpStatus.badRequest);

        final missingFieldRes = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList(utf8.encode(jsonEncode({'other': 'value'}))),
          contentType: 'application/json',
        );
        expect(missingFieldRes.statusCode, HttpStatus.badRequest);

        // text/plain -> 200
        final textRes = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList(utf8.encode('hello logs')),
          contentType: 'text/plain; charset=utf-8',
        );
        expect(textRes.statusCode, HttpStatus.ok);
        expect(textRes.json['url'], 'https://dpaste.org/RelayOk');
        expect(seenContent, 'hello logs');

        // application/json -> 200
        final jsonRes = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList(utf8.encode(jsonEncode({'content': 'json logs'}))),
          contentType: 'application/json',
        );
        expect(jsonRes.statusCode, HttpStatus.ok);
        expect(jsonRes.json['url'], 'https://dpaste.org/RelayOk');
        expect(seenContent, 'json logs');

        // LogUploadException -> 502
        nextError = const LogUploadException(502, 'HTTP 403 (Security Check)');
        final errRes = await send(
          client,
          'POST',
          uri,
          body: Uint8List.fromList(utf8.encode('failing logs')),
          contentType: 'text/plain',
        );
        expect(errRes.statusCode, HttpStatus.badGateway);
        expect(errRes.json['error'], 'HTTP 403 (Security Check)');
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });
  });
}
