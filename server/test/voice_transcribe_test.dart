import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/voice_transcriber.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_voice_transcriber.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('GeminiVoiceTranscriber', () {
    late HttpServer fakeGemini;
    late String fakeBaseUrl;
    late List<
        ({
          String method,
          Uri uri,
          String? apiKey,
          String? contentType,
          Map<String, dynamic> body
        })> requests;
    int nextStatus = HttpStatus.ok;
    Map<String, dynamic> nextResponse = const {};

    setUp(() async {
      requests = [];
      nextStatus = HttpStatus.ok;
      nextResponse = {
        'candidates': [
          {
            'content': {
              'parts': [
                {'text': '  "lo-fi  beats\n'},
                {'text': ' to study"  '},
              ],
            },
            'finishReason': 'STOP',
          },
        ],
      };

      fakeGemini = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fakeBaseUrl = 'http://127.0.0.1:${fakeGemini.port}';
      fakeGemini.listen((req) async {
        final rawBody = await utf8.decodeStream(req);
        requests.add((
          method: req.method,
          uri: req.uri,
          apiKey: req.headers.value('x-goog-api-key'),
          contentType: req.headers.value('content-type'),
          body: jsonDecode(rawBody) as Map<String, dynamic>,
        ));
        req.response.statusCode = nextStatus;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(nextResponse));
        await req.response.close();
      });
    });

    tearDown(() async {
      await fakeGemini.close(force: true);
    });

    test(
        'POSTs base64 audio with x-goog-api-key header (never in query string) and normalizes multi-part output',
        () async {
      const secretKey = 'test-secret-key-xyz';
      final transcriber = GeminiVoiceTranscriber(
        apiKey: secretKey,
        baseUrl: fakeBaseUrl,
      );
      addTearDown(transcriber.close);

      final wavBytes = Uint8List.fromList([82, 73, 70, 70, 1, 2, 3, 4]);
      final text = await transcriber.transcribe(wavBytes, mimeType: 'audio/wav');

      expect(transcriber.isConfigured, isTrue);
      expect(transcriber.providerName, 'gemini');
      expect(text, 'lo-fi beats to study');

      expect(requests, hasLength(1));
      final req = requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/v1beta/models/gemini-transcribe-1:generateContent');
      expect(req.uri.hasQuery, isFalse);
      expect(req.uri.toString(), isNot(contains(secretKey)));
      expect(req.apiKey, secretKey);
      expect(req.contentType, contains('application/json'));

      final contents = req.body['contents'] as List<dynamic>;
      final parts = (contents.single as Map<String, dynamic>)['parts'] as List<dynamic>;
      final inlineData =
          (parts.single as Map<String, dynamic>)['inline_data'] as Map<String, dynamic>;
      expect(inlineData['mime_type'], 'audio/wav');
      expect(inlineData['data'], base64Encode(wavBytes));
    });

    test('returns empty string when candidate has no content field (silent audio)', () async {
      nextResponse = {
        'candidates': [
          {'finishReason': 'STOP', 'index': 0},
        ],
      };
      final transcriber = GeminiVoiceTranscriber(
        apiKey: 'test-key',
        baseUrl: fakeBaseUrl,
      );
      addTearDown(transcriber.close);

      final text = await transcriber.transcribe(Uint8List.fromList([1, 2, 3, 4]));
      expect(text, '');
    });

    test(
        'maps HTTP 429 to 429, upstream auth/server errors to 502, empty key to 503, and empty audio to 400',
        () async {
      const secretKey = 'super-secret-do-not-leak';
      final unconfigured = GeminiVoiceTranscriber(apiKey: '   ', baseUrl: fakeBaseUrl);
      addTearDown(unconfigured.close);
      expect(unconfigured.isConfigured, isFalse);
      await expectLater(
        () => unconfigured.transcribe(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<VoiceTranscribeException>().having((e) => e.statusCode, 'statusCode', 503)),
      );

      final transcriber = GeminiVoiceTranscriber(apiKey: secretKey, baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

      await expectLater(
        () => transcriber.transcribe(Uint8List(0)),
        throwsA(isA<VoiceTranscribeException>().having((e) => e.statusCode, 'statusCode', 400)),
      );

      nextStatus = HttpStatus.tooManyRequests;
      nextResponse = {
        'error': {'message': 'Quota exceeded for key $secretKey'},
      };
      await expectLater(
        () => transcriber.transcribe(Uint8List.fromList([1, 2, 3])),
        throwsA(
          isA<VoiceTranscribeException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.message, 'message', isNot(contains(secretKey))),
        ),
      );

      for (final upstreamStatus in [
        HttpStatus.unauthorized,
        HttpStatus.forbidden,
        HttpStatus.internalServerError,
      ]) {
        nextStatus = upstreamStatus;
        nextResponse = {
          'error': {'message': 'Upstream failure $upstreamStatus for $secretKey'},
        };
        await expectLater(
          () => transcriber.transcribe(Uint8List.fromList([1, 2, 3])),
          throwsA(
            isA<VoiceTranscribeException>()
                .having((e) => e.statusCode, 'statusCode', 502)
                .having((e) => e.message, 'message', isNot(contains(secretKey))),
          ),
        );
      }
    });
  });

  group('MyouProxyServer /health and POST /api/transcribe', () {
    test('/health reports voice_transcribe=false when unconfigured and /api/transcribe returns 503',
        () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
      );
      await server.start();
      final client = HttpClient();
      try {
        final health = await requestJson(
          'GET',
          Uri.parse('http://127.0.0.1:${server.boundHttpPort}/health'),
          client: client,
        );
        expect(health.statusCode, HttpStatus.ok);
        expect(health.json['voice_transcribe'], isFalse);

        final resp = await requestJson(
          'POST',
          Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/transcribe'),
          client: client,
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(resp.statusCode, HttpStatus.serviceUnavailable);
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });

    Future<({MyouProxyServer server, Uri transcribeUri, HttpClient client})> startTranscribeServer(
      FakeVoiceTranscriber fake,
    ) async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(voiceTranscriber: fake),
      );
      await server.start();
      final client = HttpClient();
      addTearDown(() async {
        client.close(force: true);
        await server.stop();
      });
      return (
        server: server,
        transcribeUri: Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/transcribe'),
        client: client,
      );
    }

    test('validates method, MIME type, empty body, and 2 MB cap', () async {
      final ctx = await startTranscribeServer(
        FakeVoiceTranscriber(isConfigured: true, providerName: 'gemini'),
      );
      final health = await getJson(ctx.server.boundHttpPort, '/health', client: ctx.client);
      expect(health.statusCode, HttpStatus.ok);
      expect(health.json['voice_transcribe'], isTrue);

      final methodRes = await requestJson('GET', ctx.transcribeUri, client: ctx.client);
      expect(methodRes.statusCode, HttpStatus.methodNotAllowed);

      final badMime = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: Uint8List.fromList([1, 2, 3]),
        contentType: 'text/plain',
      );
      expect(badMime.statusCode, HttpStatus.badRequest);

      final missingMimeReq = await ctx.client.postUrl(ctx.transcribeUri);
      missingMimeReq.add([1, 2, 3]);
      final missingMimeResp = await missingMimeReq.close();
      await missingMimeResp.drain<void>();
      expect(missingMimeResp.statusCode, HttpStatus.badRequest);

      final originReq = await ctx.client.postUrl(ctx.transcribeUri);
      originReq.headers.set('origin', 'https://evil.example');
      originReq.headers.contentType = ContentType('audio', 'wav');
      originReq.add([1, 2, 3]);
      final originResp = await originReq.close();
      await originResp.drain<void>();
      expect(originResp.statusCode, HttpStatus.forbidden);

      final empty = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: Uint8List(0),
        contentType: 'audio/wav',
      );
      expect(empty.statusCode, HttpStatus.badRequest);

      final tooBig = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: Uint8List(2 * 1024 * 1024 + 1),
        contentType: 'audio/wav',
      );
      expect(tooBig.statusCode, HttpStatus.requestEntityTooLarge);
    });

    test('transcribes valid audio POST and propagates 429/502 errors', () async {
      String? receivedMime;
      Uint8List? receivedBytes;
      VoiceTranscribeException? nextError;
      final ctx = await startTranscribeServer(
        FakeVoiceTranscriber(
          isConfigured: true,
          providerName: 'gemini',
          onTranscribe: (bytes, mime) async {
            if (nextError != null) throw nextError;
            receivedBytes = bytes;
            receivedMime = mime;
            return 'rust async tutorial';
          },
        ),
      );
      final wav = Uint8List.fromList([82, 73, 70, 70, 10, 20, 30, 40]);
      final okRes = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: wav,
        contentType: 'audio/wav',
      );
      expect(okRes.statusCode, HttpStatus.ok);
      expect(okRes.json['text'], 'rust async tutorial');
      expect(okRes.json['provider'], 'gemini');
      expect(receivedMime, 'audio/wav');
      expect(receivedBytes, wav);

      nextError = const VoiceTranscribeException(429, 'rate limited');
      final rateRes = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: wav,
        contentType: 'audio/wav',
      );
      expect(rateRes.statusCode, HttpStatus.tooManyRequests);
      expect(rateRes.json['error'], 'rate limited');

      nextError = const VoiceTranscribeException(502, 'upstream down');
      final badGwRes = await requestJson(
        'POST',
        ctx.transcribeUri,
        client: ctx.client,
        body: wav,
        contentType: 'audio/wav',
      );
      expect(badGwRes.statusCode, HttpStatus.badGateway);
      expect(badGwRes.json['error'], 'upstream down');
    });

    test('rejects baseUrl with embedded userInfo', () {
      expect(
        () => GeminiVoiceTranscriber(
          apiKey: 'k',
          baseUrl: 'https://user:pass@example.com',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });
}
