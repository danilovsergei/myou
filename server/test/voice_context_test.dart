import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/voice_transcriber.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeVocabTranscriber implements VocabularyAwareVoiceTranscriber {
  @override
  final bool isConfigured;

  @override
  final String providerName;

  List<String>? lastVocabulary;
  Uint8List? lastAudio;
  String? lastMime;
  int vocabCallCount = 0;
  int plainCallCount = 0;

  _FakeVocabTranscriber()
      : isConfigured = true,
        providerName = 'gemini';

  @override
  Future<String> transcribe(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
  }) async {
    plainCallCount++;
    lastAudio = audioBytes;
    lastMime = mimeType;
    return 'plain transcript';
  }

  @override
  Future<String> transcribeWithVocabulary(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    List<String> customVocabulary = const [],
  }) async {
    vocabCallCount++;
    lastAudio = audioBytes;
    lastMime = mimeType;
    lastVocabulary = List<String>.from(customVocabulary);
    return 'biased transcript';
  }

  @override
  void close() {}
}

class _FakeRefreshableCookieProvider implements RefreshableYouTubeCookieProvider {
  int getCalls = 0;
  int refreshCalls = 0;
  YouTubeCookieSnapshot current;
  final YouTubeCookieSnapshot refreshed;

  _FakeRefreshableCookieProvider({
    required this.current,
    required this.refreshed,
  });

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async {
    getCalls++;
    return current;
  }

  @override
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot}) async {
    refreshCalls++;
    current = refreshed;
    return refreshed;
  }
}

class _FakeChannelRunner extends YtDlpRunner implements ChannelVideosRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    return const [
      RecommendedVideo(
        id: 'rec1',
        title: 'Rec Video',
        channel: 'Home Rec Channel',
        durationSeconds: 600,
        durationText: '10:00',
        thumbnailUrl: 'https://example.com/1.jpg',
      ),
    ];
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};

  @override
  Future<ChannelVideosData> fetchChannelVideos(String channelId, {int limit = 30}) async {
    return ChannelVideosData(
      channelId: channelId,
      channelName: 'Browsed Channel Name',
      avatarUrl: '',
      videos: const [],
    );
  }
}

RecommendedVideo _vid(String id, String channel) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      durationSeconds: 300,
      durationText: '5:00',
      thumbnailUrl: 'https://example.com/$id.jpg',
    );

void main() {
  group('GeminiVoiceTranscriber.sanitizeCustomVocabulary', () {
    test('trims, collapses whitespace, deduplicates case-insensitively, drops invalid, and caps at maxTerms', () {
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

    test('parses outputs[].text fallback and returns empty string for silent interaction response', () async {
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

    test('uses :generateContent directly when customVocabulary is empty or sanitized empty', () async {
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

    test('falls back to :generateContent once when /v1beta/interactions returns 400 or 404', () async {
      final transcriber = GeminiVoiceTranscriber(apiKey: 'k', baseUrl: fakeBaseUrl);
      addTearDown(transcriber.close);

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
          body: {'error': {'message': 'unsupported'}},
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

    test('ignores non-model_output steps and joins separate model_output steps with a space', () async {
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
        body: {'error': {'message': 'rate limit $secretKey'}},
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
        body: {'error': {'message': 'boom for $secretKey'}},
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

  group('InnertubeRelatedVideosFetcher subscribed channels (FEchannels)', () {
    test('parses shelf/expandedShelf, gridRenderer, direct channelRenderer, ignores header chip tokens, follows continuationItemRenderer, and deduplicates >100 channels', () async {
      final page0Items = List<Map<String, dynamic>>.generate(
        105,
        (i) => {
          'channelRenderer': {
            'title': i.isEven
                ? {'simpleText': 'Sub Channel $i'}
                : {
                    'runs': [
                      {'text': 'Sub '},
                      {'text': 'Channel $i'},
                    ],
                  },
          },
        },
      );
      // Add duplicate inside page 0 to test case-insensitive dedup.
      page0Items.add({
        'channelRenderer': {
          'title': {'simpleText': 'sub channel 0'},
        },
      });

      final page0 = {
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'selected': true,
                  'content': {
                    'sectionListRenderer': {
                      'header': {
                        'chipBarViewModel': {
                          'chips': [
                            {
                              'chipViewModel': {
                                'tapCommand': {
                                  'innertubeCommand': {
                                    'continuationCommand': {'token': 'WRONG_SORT_TOKEN'},
                                  },
                                },
                              },
                            },
                          ],
                        },
                      },
                      'contents': [
                        {
                          'itemSectionRenderer': {
                            'contents': [
                              {
                                'shelfRenderer': {
                                  'content': {
                                    'expandedShelfContentsRenderer': {
                                      'items': page0Items,
                                    },
                                  },
                                },
                              },
                            ],
                          },
                        },
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'PAGE_1_TOKEN'},
                            },
                          },
                        },
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
      };

      final page1Items = <Map<String, dynamic>>[
        ...List<Map<String, dynamic>>.generate(
          10,
          (i) => {
            'channelRenderer': {
              'title': {'simpleText': 'Sub Channel ${105 + i}'},
            },
          },
        ),
        {
          'shelfRenderer': {
            'content': {
              'gridRenderer': {
                'items': List<Map<String, dynamic>>.generate(
                  5,
                  (i) => {
                    'gridChannelRenderer': {
                      'title': {'simpleText': 'Grid Channel $i'},
                    },
                  },
                ),
              },
            },
          },
        },
        // Duplicate of page 0 channel.
        {
          'channelRenderer': {
            'title': {'simpleText': 'SUB CHANNEL 1'},
          },
        },
      ];

      final page1 = {
        'onResponseReceivedActions': [
          {
            'appendContinuationItemsAction': {
              'continuationItems': page1Items,
            },
          },
        ],
      };

      final calls = <Map<String, dynamic>>[];
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeRefreshableCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=1', sapisid: 'abc'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=2', sapisid: 'def'),
        ),
        transportOverride: (uri, headers, body) async {
          final payload = jsonDecode(body) as Map<String, dynamic>;
          calls.add(payload);
          if (payload['browseId'] == 'FEchannels') {
            return (statusCode: HttpStatus.ok, body: jsonEncode(page0));
          }
          if (payload['continuation'] == 'PAGE_1_TOKEN') {
            return (statusCode: HttpStatus.ok, body: jsonEncode(page1));
          }
          return (statusCode: HttpStatus.badRequest, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final parsed0 = InnertubeRelatedVideosFetcher.parseBrowseSubscribedChannelsResponse(page0);
      expect(parsed0.channels, hasLength(105));
      expect(parsed0.continuationToken, 'PAGE_1_TOKEN');

      final truncated = InnertubeRelatedVideosFetcher.parseBrowseSubscribedChannelsResponse(
        page0,
        limit: 10,
      );
      expect(truncated.channels, hasLength(10));
      expect(truncated.continuationToken, 'PAGE_1_TOKEN');

      final channels = await fetcher.fetchSubscribedChannels(limit: 500);
      expect(channels, hasLength(120));
      expect(channels.first, 'Sub Channel 0');
      expect(channels.last, 'Grid Channel 4');
      expect(calls, hasLength(2));
      expect(calls[0]['browseId'], 'FEchannels');
      expect(calls[1]['continuation'], 'PAGE_1_TOKEN');

      final limited = await fetcher.fetchSubscribedChannels(limit: 5);
      expect(limited, hasLength(5));
    });

    test('retries once on stale cookie (401/logged_in=0)', () async {
      final cookieProvider = _FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new'),
      );
      var attempt = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: cookieProvider,
        transportOverride: (uri, headers, body) async {
          attempt++;
          if (attempt == 1) {
            return (
              statusCode: HttpStatus.ok,
              body: jsonEncode({
                'responseContext': {
                  'serviceTrackingParams': [
                    {
                      'params': [
                        {'key': 'logged_in', 'value': '0'},
                      ],
                    },
                  ],
                },
              }),
            );
          }
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode({
              'contents': {
                'twoColumnBrowseResultsRenderer': {
                  'tabs': [
                    {
                      'tabRenderer': {
                        'selected': true,
                        'content': {
                          'sectionListRenderer': {
                            'contents': [
                              {
                                'channelRenderer': {
                                  'title': {'simpleText': 'Refreshed Sub'},
                                },
                              },
                            ],
                          },
                        },
                      },
                    },
                  ],
                },
              },
            }),
          );
        },
      );
      addTearDown(fetcher.close);

      final channels = await fetcher.fetchSubscribedChannels();
      expect(channels, ['Refreshed Sub']);
      expect(cookieProvider.refreshCalls, 1);
    });
  });

  group('MyouProxyServer voice context collector', () {
    Future<({int statusCode, Map<String, dynamic> json})> sendJson(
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
      return (statusCode: resp.statusCode, json: jsonDecode(text) as Map<String, dynamic>);
    }

    Future<void> waitUntil(bool Function() condition, {Duration timeout = const Duration(seconds: 2)}) async {
      final deadline = DateTime.now().add(timeout);
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(condition(), isTrue, reason: 'Timed out waiting for condition');
    }

    test('warms up on startup, prioritizes subscribed > history > passive, reports /health count, and passes vocabulary to /api/transcribe', () async {
      final transcriber = _FakeVocabTranscriber();
      var subChannelsCalls = 0;
      var historyCalls = 0;

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeChannelRunner(),
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        subscribedChannelsFetcher: ({required int limit}) async {
          subChannelsCalls++;
          return ['Sub Alpha', 'Sub Beta'];
        },
        historyFetcher: ({required int limit}) async {
          historyCalls++;
          return [_vid('h1', 'sub alpha'), _vid('h2', 'History One')];
        },
      );
      await server.start();
      final client = HttpClient();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await waitUntil(() => subChannelsCalls >= 1 && historyCalls >= 1);

        // Passive harvest from /api/recommendations and /api/channel/<id>/videos
        await sendJson(client, 'GET', Uri.parse('$base/api/recommendations?limit=5'));
        await sendJson(client, 'GET', Uri.parse('$base/api/channel/UC123456/videos'));

        final health = await sendJson(client, 'GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 5);

        final transcribe = await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([82, 73, 70, 70, 1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcribe.statusCode, HttpStatus.ok);
        expect(transcriber.vocabCallCount, 1);
        expect(transcriber.plainCallCount, 0);
        expect(transcriber.lastVocabulary, [
          'Sub Alpha',
          'History One',
          'Sub Beta',
          'Browsed Channel Name',
          'Home Rec Channel',
        ]);
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });

    test('falls back to subscriptionsFetcher when subscribedChannelsFetcher fails or returns empty', () async {
      final transcriber = _FakeVocabTranscriber();
      var subsCalls = 0;

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        subscribedChannelsFetcher: ({required int limit}) async {
          throw StateError('FEchannels unavailable');
        },
        subscriptionsFetcher: ({required int limit}) async {
          subsCalls++;
          return [_vid('s1', 'Fallback Sub Creator')];
        },
        historyFetcher: ({required int limit}) async => [_vid('h1', 'Watched Creator')],
      );
      await server.start();
      final client = HttpClient();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await waitUntil(() => subsCalls >= 1);
        final health = await sendJson(client, 'GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 2);

        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Watched Creator', 'Fallback Sub Creator']);
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });

    test('falls back to subscriptionsFetcher when subscribedChannelsFetcher returns empty', () async {
      final transcriber = _FakeVocabTranscriber();
      var subsCalls = 0;

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        subscribedChannelsFetcher: ({required int limit}) async => const [],
        subscriptionsFetcher: ({required int limit}) async {
          subsCalls++;
          return [_vid('s1', 'Empty Fallback Sub')];
        },
        historyFetcher: ({required int limit}) async => [_vid('h1', 'Watched Creator')],
      );
      await server.start();
      final client = HttpClient();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await waitUntil(() => subsCalls >= 1);
        final health = await sendJson(client, 'GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 2);

        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Watched Creator', 'Empty Fallback Sub']);
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });

    test('caps combined server voice vocabulary at 500 terms', () async {
      final transcriber = _FakeVocabTranscriber();

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        subscribedChannelsFetcher: ({required int limit}) async =>
            List<String>.generate(480, (i) => 'Sub Creator $i'),
        historyFetcher: ({required int limit}) async =>
            List<RecommendedVideo>.generate(50, (i) => _vid('h$i', 'Hist Creator $i')),
      );
      await server.start();
      final client = HttpClient();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await server.refreshVoiceContext();
        final health = await sendJson(client, 'GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 500);

        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, hasLength(500));
        expect(transcriber.lastVocabulary!.first, 'Hist Creator 0');
        expect(transcriber.lastVocabulary!.last, 'Sub Creator 449');
      } finally {
        client.close(force: true);
        await server.stop();
      }
    });

    test('preserves previous vocabulary on failed refresh, picks up new watched channels periodically, and cancels timer on stop()', () async {
      final transcriber = _FakeVocabTranscriber();
      var historyCalls = 0;
      var shouldFailHistory = false;
      List<RecommendedVideo> historyItems = [_vid('h1', 'Initial Watched')];

      final server = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: const Duration(milliseconds: 80),
        subscribedChannelsFetcher: ({required int limit}) async => ['Stable Sub'],
        historyFetcher: ({required int limit}) async {
          historyCalls++;
          if (shouldFailHistory) {
            throw const HttpException('temporary outage');
          }
          return historyItems;
        },
      );
      await server.start();
      final client = HttpClient();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await waitUntil(() => historyCalls >= 1);
        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Initial Watched', 'Stable Sub']);

        // Simulate transient error — old list must be preserved.
        shouldFailHistory = true;
        final callsBeforeFail = historyCalls;
        await waitUntil(() => historyCalls >= callsBeforeFail + 1);
        final healthDuringFail = await sendJson(client, 'GET', Uri.parse('$base/health'));
        expect(healthDuringFail.json['voice_vocabulary_count'], 2);
        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Initial Watched', 'Stable Sub']);

        // Simulate new video watched in another client — next tick picks it up.
        shouldFailHistory = false;
        historyItems = [_vid('h2', 'New Other Client Channel'), _vid('h1', 'Initial Watched')];
        final callsBeforeRecover = historyCalls;
        await waitUntil(() => historyCalls >= callsBeforeRecover + 1);
        await sendJson(
          client,
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, [
          'New Other Client Channel',
          'Initial Watched',
          'Stable Sub',
        ]);
      } finally {
        client.close(force: true);
        await server.stop();
      }

      // Timer must be cancelled after stop().
      final callsAfterStop = historyCalls;
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(historyCalls, callsAfterStop);
    });
  });
}
