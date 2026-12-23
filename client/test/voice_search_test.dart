import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/voice_input_service.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeVoicePlatformBridge implements VoicePlatformBridge {
  @override
  void Function(double level)? onLevel;

  @override
  void Function(Uint8List wavBytes)? onRecordingComplete;

  @override
  void Function(String code, String message)? onRecordingError;

  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  int fallbackCalls = 0;

  Future<void> Function()? onStart;
  Future<void> Function()? onStop;
  Future<void> Function()? onCancel;
  Future<String> Function()? onFallback;

  @override
  Future<void> startRecording() async {
    startCalls++;
    if (onStart != null) {
      await onStart!();
    }
  }

  @override
  Future<void> stopRecording() async {
    stopCalls++;
    if (onStop != null) {
      await onStop!();
    }
  }

  @override
  Future<void> cancelRecording() async {
    cancelCalls++;
    if (onCancel != null) {
      await onCancel!();
    }
  }

  @override
  Future<String> recognizeSpeechFallback() async {
    fallbackCalls++;
    if (onFallback != null) {
      return onFallback!();
    }
    return '';
  }

  @override
  void dispose() {
    onLevel = null;
    onRecordingComplete = null;
    onRecordingError = null;
  }
}

class _FakeVoiceProxyClient extends ProxyClient {
  Future<String> Function(Uint8List bytes, String mimeType)? onTranscribe;
  Future<List<RecommendedVideo>> Function(String query)? onSearch;
  bool? availableOverride;

  _FakeVoiceProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  bool? get voiceTranscribeAvailable => availableOverride ?? super.voiceTranscribeAvailable;

  @override
  Future<String> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (onTranscribe != null) {
      return onTranscribe!(audioBytes, mimeType);
    }
    return '';
  }

  @override
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async {
    if (onSearch != null) {
      return onSearch!(query);
    }
    return const [];
  }
}

Uint8List _sampleWav({int payloadBytes = 32}) => Uint8List(44 + payloadBytes);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient voice transcription contract', () {
    test('checkHealth tracks voice_transcribe and setBaseUrl resets it to null', () async {
      var voiceEnabled = true;
      final mockClient = MockClient((req) async {
        return http.Response(
          jsonEncode({'status': 'ok', 'voice_transcribe': voiceEnabled}),
          200,
        );
      });
      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);

      expect(client.voiceTranscribeAvailable, isNull);
      expect(await client.checkHealth(), isTrue);
      expect(client.voiceTranscribeAvailable, isTrue);

      voiceEnabled = false;
      expect(await client.checkHealth(), isTrue);
      expect(client.voiceTranscribeAvailable, isFalse);

      await client.setBaseUrl('http://127.0.0.1:9090');
      expect(client.voiceTranscribeAvailable, isNull);
    });

    test('transcribeAudio POSTs audio bytes, trims text, updates availability, and throws ProxyHttpException', () async {
      var status = 200;
      String? seenMethod;
      String? seenPath;
      String? seenContentType;
      Uint8List? seenBody;

      final mockClient = MockClient((req) async {
        seenMethod = req.method;
        seenPath = req.url.path;
        seenContentType = req.headers['content-type'];
        seenBody = req.bodyBytes;
        if (status == 200) {
          return http.Response(jsonEncode({'text': '  lo-fi beats  ', 'provider': 'gemini'}), 200);
        }
        return http.Response(jsonEncode({'error': 'not configured'}), status);
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
      final wav = _sampleWav();

      final text = await client.transcribeAudio(wav);
      expect(text, 'lo-fi beats');
      expect(seenMethod, 'POST');
      expect(seenPath, '/api/transcribe');
      expect(seenContentType, contains('audio/wav'));
      expect(seenBody, wav);
      expect(client.voiceTranscribeAvailable, isTrue);

      status = 503;
      await expectLater(
        () => client.transcribeAudio(wav),
        throwsA(
          isA<ProxyHttpException>()
              .having((e) => e.statusCode, 'statusCode', 503)
              .having((e) => e.message, 'message', 'not configured'),
        ),
      );
      expect(client.voiceTranscribeAvailable, isFalse);

      // Reset to unknown via baseUrl change and verify 404 also marks unavailable
      await client.setBaseUrl('http://127.0.0.1:8091');
      expect(client.voiceTranscribeAvailable, isNull);
      status = 404;
      await expectLater(
        () => client.transcribeAudio(wav),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
      expect(client.voiceTranscribeAvailable, isFalse);
    });
  });

  group('VoiceInputService', () {
    test('records audio, emits levels, transcribes via Gemini, and returns to idle', () async {
      final proxy = _FakeVoiceProxyClient()
        ..onTranscribe = (bytes, mime) async {
          expect(mime, 'audio/wav');
          expect(bytes.length, 76);
          return 'flutter tutorials';
        };
      final bridge = _FakeVoicePlatformBridge();
      final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(service.dispose);

      final states = <VoiceInputState>[];
      service.addListener(() => states.add(service.state));

      final future = service.captureSpeech();
      expect(service.state, VoiceInputState.listening);
      expect(bridge.startCalls, 1);

      bridge.onLevel?.call(0.65);
      expect(service.level, closeTo(0.65, 0.001));

      await service.stopListening();
      expect(bridge.stopCalls, 1);

      bridge.onRecordingComplete?.call(_sampleWav());
      final result = await future;
      expect(result.text, 'flutter tutorials');
      expect(result.usedFallback, isFalse);
      expect(result.cancelled, isFalse);
      expect(service.state, VoiceInputState.idle);
      expect(bridge.fallbackCalls, 0);
      expect(states, containsAllInOrder([VoiceInputState.listening, VoiceInputState.transcribing, VoiceInputState.idle]));
    });

    test('falls back to Android RecognizerIntent on 503, 429, and network errors', () async {
      for (final err in [
        const ProxyHttpException(503, 'unconfigured'),
        const ProxyHttpException(429, 'rate limited'),
        Exception('socket closed'),
      ]) {
        final proxy = _FakeVoiceProxyClient()..onTranscribe = (_, _) async => throw err;
        final bridge = _FakeVoicePlatformBridge()..onFallback = () async => 'fallback query';
        final service = VoiceInputService(proxyClient: proxy, bridge: bridge);

        final future = service.captureSpeech();
        bridge.onRecordingComplete?.call(_sampleWav());
        final result = await future;

        expect(result.text, 'fallback query');
        expect(result.usedFallback, isTrue);
        expect(bridge.fallbackCalls, 1);
        expect(service.state, VoiceInputState.idle);
        service.dispose();
      }
    });

    test('skips recording and uses fallback immediately when voiceTranscribeAvailable is false', () async {
      final proxy = _FakeVoiceProxyClient()..availableOverride = false;
      final bridge = _FakeVoicePlatformBridge()..onFallback = () async => 'direct fallback';
      final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(service.dispose);

      final result = await service.captureSpeech();
      expect(result.text, 'direct fallback');
      expect(result.usedFallback, isTrue);
      expect(bridge.startCalls, 0);
      expect(bridge.fallbackCalls, 1);
    });

    test('falls back on AUDIO_RECORD_FAILED and MissingPluginException, but throws on PERMISSION_DENIED', () async {
      final proxy = _FakeVoiceProxyClient();

      // AUDIO_RECORD_FAILED -> fallback
      final bridge1 = _FakeVoicePlatformBridge();
      bridge1.onFallback = () async => 'from android';
      bridge1.onStart = () async {
        throw PlatformException(code: 'AUDIO_RECORD_FAILED', message: 'busy');
      };
      final svc1 = VoiceInputService(proxyClient: proxy, bridge: bridge1);
      final res1 = await svc1.captureSpeech();
      expect(res1.text, 'from android');
      expect(res1.usedFallback, isTrue);
      svc1.dispose();

      // MissingPluginException -> fallback
      final bridge2 = _FakeVoicePlatformBridge();
      bridge2.onFallback = () async => 'from missing plugin';
      bridge2.onStart = () async {
        throw MissingPluginException('no impl');
      };
      final svc2 = VoiceInputService(proxyClient: proxy, bridge: bridge2);
      final res2 = await svc2.captureSpeech();
      expect(res2.text, 'from missing plugin');
      expect(res2.usedFallback, isTrue);
      svc2.dispose();

      // PERMISSION_DENIED -> throws VoiceInputException without fallback
      final bridge3 = _FakeVoicePlatformBridge()
        ..onStart = () async => throw PlatformException(code: 'PERMISSION_DENIED', message: 'Microphone denied');
      final svc3 = VoiceInputService(proxyClient: proxy, bridge: bridge3);
      await expectLater(
        () => svc3.captureSpeech(),
        throwsA(isA<VoiceInputException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')),
      );
      expect(bridge3.fallbackCalls, 0);
      svc3.dispose();
    });

    test('cancel() during listening/transcribing cancels recording and ignores late completion', () async {
      final transcribeGate = Completer<String>();
      final proxy = _FakeVoiceProxyClient()..onTranscribe = (_, _) => transcribeGate.future;
      final bridge = _FakeVoicePlatformBridge();
      final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(service.dispose);

      // Cancel during listening
      final f1 = service.captureSpeech();
      await service.cancel();
      final r1 = await f1;
      expect(r1.cancelled, isTrue);
      expect(bridge.cancelCalls, 1);
      expect(service.state, VoiceInputState.idle);

      // Late completion must be ignored
      bridge.onRecordingComplete?.call(_sampleWav());

      // Cancel during transcribing
      final f2 = service.captureSpeech();
      bridge.onRecordingComplete?.call(_sampleWav());
      await Future<void>.delayed(Duration.zero);
      expect(service.state, VoiceInputState.transcribing);

      await service.cancel();
      final r2 = await f2;
      expect(r2.cancelled, isTrue);
      expect(service.state, VoiceInputState.idle);

      transcribeGate.complete('stale text');
      await Future<void>.delayed(Duration.zero);
      expect(service.state, VoiceInputState.idle);
    });
  });

  group('SearchScreen voice integration', () {
    testWidgets('phone narrow 360x800 layout removes submit button and auto-searches after voice input',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final searchedQueries = <String>[];
      final proxy = _FakeVoiceProxyClient()
        ..onSearch = (q) async {
          searchedQueries.add(q);
          return const [];
        }
        ..onTranscribe = (_, _) async => 'lo-fi beats';
      final bridge = _FakeVoicePlatformBridge();
      final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(voiceService.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (_) {},
            voiceInputService: voiceService,
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('search_query_field')), findsOneWidget);
      expect(find.byKey(const Key('search_voice_button')), findsOneWidget);
      expect(find.byKey(const Key('search_submit_button')), findsNothing);

      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pump();
      expect(find.byKey(const Key('voice_listening_banner')), findsOneWidget);

      // Second tap stops recording
      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pump();
      expect(bridge.stopCalls, 1);

      bridge.onRecordingComplete?.call(_sampleWav());
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
      expect(field.controller?.text, 'lo-fi beats');
      expect(searchedQueries, ['lo-fi beats']);
    });

    testWidgets('TV mode auto-searches after voice transcription and keeps focus on search bar',
        (tester) async {
      final searchedQueries = <String>[];
      final proxy = _FakeVoiceProxyClient();
      proxy.onTranscribe = (_, _) async => 'space documentary';
      proxy.onSearch = (q) async {
        searchedQueries.add(q);
        return const [
          RecommendedVideo(
            id: 'vid_space_1',
            title: 'Deep Space',
            channel: 'Astro',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
          ),
        ];
      };
      final bridge = _FakeVoicePlatformBridge();
      final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(voiceService.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
            voiceInputService: voiceService,
          ),
        ),
      );

      expect(find.byKey(const Key('search_voice_button')), findsNothing);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pump();
      bridge.onRecordingComplete?.call(_sampleWav());
      await tester.pumpAndSettle();

      expect(searchedQueries, ['space documentary']);
      expect(find.text('space documentary'), findsOneWidget);
      expect(find.text('Deep Space'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');
    });

    testWidgets('empty transcription preserves existing text and shows SnackBar; errors show SnackBar',
        (tester) async {
      final proxy = _FakeVoiceProxyClient()..onTranscribe = (_, _) async => '   ';
      final bridge = _FakeVoicePlatformBridge();
      final voiceService = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(voiceService.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (_) {},
            voiceInputService: voiceService,
          ),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'keep me');
      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pump();
      bridge.onRecordingComplete?.call(_sampleWav());
      await tester.pumpAndSettle();

      final field = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
      expect(field.controller?.text, 'keep me');
      expect(find.textContaining("Didn't catch that"), findsOneWidget);

      // Permission denied error shows SnackBar
      bridge.onStart = () async => throw PlatformException(code: 'PERMISSION_DENIED', message: 'Microphone permission denied');
      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pumpAndSettle();
      expect(find.textContaining('Microphone permission denied'), findsOneWidget);
    });
  });
}
