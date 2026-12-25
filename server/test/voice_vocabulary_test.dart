import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:myou_server/voice_transcriber.dart';
import 'package:test/test.dart';

void main() {
  group('GeminiVoiceTranscriber.sanitizeCustomVocabulary', () {
    test(
        'trims, collapses whitespace, deduplicates case-insensitively, drops invalid, and caps at maxTerms',
        () {
      final raw = [
        '',
        '   ',
        'A', // 1-char dropped
        '  Darius   M\nUnleashed  ',
        'darius m unleashed', // duplicate case-insensitive
        'petrelfimovofficial',
        'X' * 101, // >100 chars dropped
        'Y' * 100, // exactly 100 chars kept
        'Максим Кац',
      ];

      final cleaned = GeminiVoiceTranscriber.sanitizeCustomVocabulary(raw);
      expect(cleaned, [
        'Darius M Unleashed',
        'petrelfimovofficial',
        'Y' * 100,
        'Максим Кац',
      ]);

      final many = List<String>.generate(1200, (i) => 'Channel $i');
      final cappedDefault = GeminiVoiceTranscriber.sanitizeCustomVocabulary(many);
      expect(cappedDefault, hasLength(1000));
      expect(cappedDefault.first, 'Channel 0');
      expect(cappedDefault.last, 'Channel 999');

      final cappedSmall = GeminiVoiceTranscriber.sanitizeCustomVocabulary(many, maxTerms: 5);
      expect(cappedSmall, hasLength(5));
      expect(cappedSmall.last, 'Channel 4');
    });
  });

  group('GeminiVoiceTranscriber.transcribeWithVocabulary', () {
    late HttpServer fakeGemini;
    late String fakeBaseUrl;
    late List<({String method, Uri uri, String? apiKey, Map<String, dynamic> body})> requests;
    late Map<String, ({int statusCode, Map<String, dynamic> body})> routeResponses;

    setUp(() async {
      requests = [];
      routeResponses = {};
      fakeGemini = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      fakeBaseUrl = 'http://127.0.0.1:${fakeGemini.port}';
      fakeGemini.listen((req) async {
        final rawBody = await utf8.decodeStream(req);
        requests.add((
          method: req.method,
          uri: req.uri,
          apiKey: req.headers.value('x-goog-api-key'),
          body: jsonDecode(rawBody) as Map<String, dynamic>,
        ));
        final resp = routeResponses[req.uri.path] ??
            (
              statusCode: HttpStatus.ok,
              body: {
                'steps': [
                  {
                    'type': 'model_output',
                    'content': [
                      {'type': 'text', 'text': '  "Darius M  '},
                      {'type': 'text', 'text': 'Unleashed"  '},
                    ],
                  },
                ],
              },
            );
        req.response.statusCode = resp.statusCode;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(resp.body));
        await req.response.close();
      });
    });

    tearDown(() async {
      await fakeGemini.close(force: true);
    });

    test('POSTs to /v1beta/interactions with custom_vocabulary and parses steps output', () async {
      const secretKey = 'secret-interactions-key';
      final transcriber = GeminiVoiceTranscriber(apiKey: secretKey, baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

      final wav = Uint8List.fromList([82, 73, 70, 70, 1, 2, 3, 4]);
      final text = await transcriber.transcribeWithVocabulary(
        wav,
        mimeType: 'audio/wav',
        customVocabulary: [
          '  Darius M Unleashed ',
          'darius m unleashed',
          'a',
          'petrelfimovofficial',
          'Максим Кац',
          'テレ東卓球チャンネル',
          '𝙍𝙤𝙢𝙖 𝘽𝙇𝙕',
        ],
      );

      expect(text, 'Darius M Unleashed');
      expect(requests, hasLength(1));
      final req = requests.single;
      expect(req.method, 'POST');
      expect(req.uri.path, '/v1beta/interactions');
      expect(req.apiKey, secretKey);
      expect(req.body['model'], 'gemini-transcribe-1');
      expect(req.body['store'], isFalse);

      final input = req.body['input'] as List<dynamic>;
      final audioPart = input.single as Map<String, dynamic>;
      expect(audioPart['type'], 'audio');
      expect(audioPart['mime_type'], 'audio/wav');
      expect(audioPart['data'], base64Encode(wav));

      final genConfig = req.body['generation_config'] as Map<String, dynamic>;
      final txConfig = genConfig['transcription_config'] as Map<String, dynamic>;
      expect(txConfig['custom_vocabulary'], [
        'Darius M Unleashed',
        'petrelfimovofficial',
        'Максим Кац',
        'テレ東卓球チャンネル',
        '𝙍𝙤𝙢𝙖 𝘽𝙇𝙕',
      ]);
    });

    test('parses outputs[].text fallback and returns empty string for silent interaction response',
        () async {
      final transcriber = GeminiVoiceTranscriber(apiKey: 'k', baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

      routeResponses['/v1beta/interactions'] = (
        statusCode: HttpStatus.ok,
        body: {
          'outputs': [
            {'text': 'Fallback output channel'},
          ],
        },
      );
      expect(
        await transcriber.transcribeWithVocabulary(
          Uint8List.fromList([1, 2, 3, 4]),
          customVocabulary: ['Fallback Channel'],
        ),
        'Fallback output channel',
      );

      routeResponses['/v1beta/interactions'] = (
        statusCode: HttpStatus.ok,
        body: {'status': 'completed'},
      );
      expect(
        await transcriber.transcribeWithVocabulary(
          Uint8List.fromList([1, 2, 3, 4]),
          customVocabulary: ['Fallback Channel'],
        ),
        '',
      );
    });

    test('uses :generateContent directly when customVocabulary is empty or sanitized empty',
        () async {
      routeResponses['/v1beta/models/gemini-transcribe-1:generateContent'] = (
        statusCode: HttpStatus.ok,
        body: {
          'candidates': [
            {
              'content': {
                'parts': [
                  {'text': 'plain audio'},
                ],
              },
            },
          ],
        },
      );
      final transcriber = GeminiVoiceTranscriber(apiKey: 'k', baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

      final text = await transcriber.transcribeWithVocabulary(
        Uint8List.fromList([1, 2, 3, 4]),
        customVocabulary: [' ', 'x'],
      );
      expect(text, 'plain audio');
      expect(requests, hasLength(1));
      expect(requests.single.uri.path, '/v1beta/models/gemini-transcribe-1:generateContent');
    });

    test('falls back to :generateContent once when /v1beta/interactions returns 400 or 404',
        () async {
      for (final status in [HttpStatus.badRequest, HttpStatus.notFound]) {
        requests.clear();
        final logs = <String>[];
        final loggingTranscriber = GeminiVoiceTranscriber(
          apiKey: 'k',
          baseUrl: fakeBaseUrl,
          logger: logs.add,
        );
        addTearDown(loggingTranscriber.close);
        routeResponses['/v1beta/interactions'] = (
          statusCode: status,
          body: {
            'error': {'message': 'unsupported'}
          },
        );
        routeResponses['/v1beta/models/gemini-transcribe-1:generateContent'] = (
          statusCode: HttpStatus.ok,
          body: {
            'candidates': [
              {
                'content': {
                  'parts': [
                    {'text': 'recovered transcript'},
                  ],
                },
              },
            ],
          },
        );

        final text = await loggingTranscriber.transcribeWithVocabulary(
          Uint8List.fromList([1, 2, 3, 4]),
          customVocabulary: ['Some Channel'],
        );
        expect(text, 'recovered transcript');
        expect(requests.map((r) => r.uri.path).toList(), [
          '/v1beta/interactions',
          '/v1beta/models/gemini-transcribe-1:generateContent',
        ]);
        expect(logs.single, contains('HTTP $status'));
        expect(logs.single, contains('falling back to :generateContent'));
      }
    });

    test('ignores non-model_output steps and joins separate model_output steps with a space',
        () async {
      final transcriber = GeminiVoiceTranscriber(apiKey: 'k', baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

      routeResponses['/v1beta/interactions'] = (
        statusCode: HttpStatus.ok,
        body: {
          'steps': [
            {
              'type': 'thought',
              'content': [
                {'type': 'text', 'text': 'internal reasoning'},
              ],
            },
            {
              'type': 'model_output',
              'content': [
                {'type': 'text', 'text': 'Darius'},
              ],
            },
            {
              'type': 'model_output',
              'content': [
                {'type': 'text', 'text': 'Unleashed'},
              ],
            },
          ],
        },
      );

      final text = await transcriber.transcribeWithVocabulary(
        Uint8List.fromList([1, 2, 3, 4]),
        customVocabulary: ['Darius M Unleashed'],
      );
      expect(text, 'Darius Unleashed');
    });

    test('maps 429, 500 (redacted), empty audio (400), and unconfigured key (503)', () async {
      const secretKey = 'super-secret-do-not-expose';
      final unconfigured = GeminiVoiceTranscriber(apiKey: '', baseUrl: fakeBaseUrl);
      addTearDown(unconfigured.close);
      await expectLater(
        () => unconfigured.transcribeWithVocabulary(
          Uint8List.fromList([1, 2]),
          customVocabulary: ['Channel'],
        ),
        throwsA(isA<VoiceTranscribeException>().having((e) => e.statusCode, 'statusCode', 503)),
      );

      final transcriber = GeminiVoiceTranscriber(apiKey: secretKey, baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);
      await expectLater(
        () => transcriber.transcribeWithVocabulary(Uint8List(0), customVocabulary: ['Channel']),
        throwsA(isA<VoiceTranscribeException>().having((e) => e.statusCode, 'statusCode', 400)),
      );

      routeResponses['/v1beta/interactions'] = (
        statusCode: HttpStatus.tooManyRequests,
        body: {
          'error': {'message': 'rate limit $secretKey'}
        },
      );
      await expectLater(
        () => transcriber.transcribeWithVocabulary(
          Uint8List.fromList([1, 2, 3]),
          customVocabulary: ['Channel'],
        ),
        throwsA(
          isA<VoiceTranscribeException>()
              .having((e) => e.statusCode, 'statusCode', 429)
              .having((e) => e.message, 'message', isNot(contains(secretKey))),
        ),
      );

      routeResponses['/v1beta/interactions'] = (
        statusCode: HttpStatus.internalServerError,
        body: {
          'error': {'message': 'boom for $secretKey'}
        },
      );
      await expectLater(
        () => transcriber.transcribeWithVocabulary(
          Uint8List.fromList([1, 2, 3]),
          customVocabulary: ['Channel'],
        ),
        throwsA(
          isA<VoiceTranscribeException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.message, 'message', isNot(contains(secretKey))),
        ),
      );
    });
  });
}
