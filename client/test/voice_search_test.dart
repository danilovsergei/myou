import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/voice_input_service.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/fake_voice_platform_bridge.dart';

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
        return http.Response(jsonEncode({'status': 'ok', 'voice_transcribe': voiceEnabled}), 200);
      });
      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
      addTearDown(client.dispose);

      expect(client.voiceTranscribeAvailable, isNull);
      expect(await client.checkHealth(), isTrue);
      expect(client.voiceTranscribeAvailable, isTrue);

      voiceEnabled = false;
      expect(await client.checkHealth(), isTrue);
      expect(client.voiceTranscribeAvailable, isFalse);

      await client.setBaseUrl('http://127.0.0.1:9090');
      expect(client.voiceTranscribeAvailable, isNull);
    });

    test(
      'transcribeAudio POSTs audio bytes, trims text, updates availability, and throws ProxyHttpException',
      () async {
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
            return http.Response(
              jsonEncode({'text': '  lo-fi beats  ', 'provider': 'gemini'}),
              200,
            );
          }
          return http.Response(jsonEncode({'error': 'not configured'}), status);
        });

        final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
        addTearDown(client.dispose);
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
      },
    );
  });

  group('VoiceInputService', () {
    test('records audio, emits levels, transcribes via Gemini, and returns to idle', () async {
      final proxy = FakeProxyClient(
        onTranscribe: (bytes, mime) async {
          expect(mime, 'audio/wav');
          expect(bytes.length, 76);
          return 'flutter tutorials';
        },
      );
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge();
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
      expect(result.cancelled, isFalse);
      expect(service.state, VoiceInputState.idle);
      expect(
        states,
        containsAllInOrder([
          VoiceInputState.listening,
          VoiceInputState.transcribing,
          VoiceInputState.idle,
        ]),
      );
    });

    test('throws GEMINI_NOT_CONFIGURED on HTTP 503 and 404 without fallback', () async {
      for (final err in [
        const ProxyHttpException(503, 'unconfigured'),
        const ProxyHttpException(404, 'not found'),
      ]) {
        final proxy = FakeProxyClient()..onTranscribe = (_, _) async => throw err;
        final bridge = FakeVoicePlatformBridge();
        final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
        try {
          final future = service.captureSpeech();
          bridge.onRecordingComplete?.call(_sampleWav());
          await expectLater(
            future,
            throwsA(
              isA<VoiceInputException>()
                  .having((e) => e.code, 'code', VoiceInputService.geminiNotConfiguredCode)
                  .having(
                    (e) => e.message,
                    'message',
                    VoiceInputService.geminiNotConfiguredMessage,
                  ),
            ),
          );
          expect(service.state, VoiceInputState.idle);
        } finally {
          service.dispose();
          proxy.dispose();
        }
      }
    });

    test('throws TRANSCRIBE_FAILED on HTTP 429 and network errors without fallback', () async {
      for (final err in [
        const ProxyHttpException(429, 'rate limited'),
        Exception('socket closed'),
      ]) {
        final proxy = FakeProxyClient()..onTranscribe = (_, _) async => throw err;
        final bridge = FakeVoicePlatformBridge();
        final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
        try {
          final future = service.captureSpeech();
          bridge.onRecordingComplete?.call(_sampleWav());
          await expectLater(
            future,
            throwsA(
              isA<VoiceInputException>()
                  .having((e) => e.code, 'code', 'TRANSCRIBE_FAILED')
                  .having(
                    (e) => e.message,
                    'message',
                    contains(
                      err is ProxyHttpException ? 'HTTP 429: rate limited' : 'socket closed',
                    ),
                  ),
            ),
          );
          expect(service.state, VoiceInputState.idle);
        } finally {
          service.dispose();
          proxy.dispose();
        }
      }
    });

    test(
      'skips recording and throws GEMINI_NOT_CONFIGURED immediately when voiceTranscribeAvailable is false',
      () async {
        final proxy = FakeProxyClient(
          httpClient: MockClient(
            (_) async => http.Response('{"status":"ok","voice_transcribe":false}', 200),
          ),
        );
        addTearDown(proxy.dispose);
        await proxy.checkHealth();
        final bridge = FakeVoicePlatformBridge();
        final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
        addTearDown(service.dispose);

        await expectLater(
          () => service.captureSpeech(),
          throwsA(
            isA<VoiceInputException>()
                .having((e) => e.code, 'code', VoiceInputService.geminiNotConfiguredCode)
                .having((e) => e.message, 'message', VoiceInputService.geminiNotConfiguredMessage),
          ),
        );
        expect(bridge.startCalls, 0);
        expect(service.state, VoiceInputState.idle);
      },
    );

    test('throws VoiceInputException on AUDIO_RECORD_FAILED', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge()
        ..onStart = () async =>
            throw PlatformException(code: 'AUDIO_RECORD_FAILED', message: 'busy');
      final svc = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(svc.dispose);
      await expectLater(
        () => svc.captureSpeech(),
        throwsA(
          isA<VoiceInputException>()
              .having((e) => e.code, 'code', 'AUDIO_RECORD_FAILED')
              .having((e) => e.message, 'message', 'busy'),
        ),
      );
      expect(svc.state, VoiceInputState.idle);
    });

    test('maps MissingPluginException to VOICE_UNAVAILABLE', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge()
        ..onStart = () async => throw MissingPluginException('no impl');
      final svc = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(svc.dispose);
      await expectLater(
        () => svc.captureSpeech(),
        throwsA(isA<VoiceInputException>().having((e) => e.code, 'code', 'VOICE_UNAVAILABLE')),
      );
      expect(svc.state, VoiceInputState.idle);
    });

    test('surfaces onRecordingError callback as VoiceInputException', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge();
      final svc = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(svc.dispose);
      final errFuture = svc.captureSpeech();
      bridge.onRecordingError?.call('AUDIO_RECORD_FAILED', 'mic disconnected');
      await expectLater(
        errFuture,
        throwsA(
          isA<VoiceInputException>()
              .having((e) => e.code, 'code', 'AUDIO_RECORD_FAILED')
              .having((e) => e.message, 'message', 'mic disconnected'),
        ),
      );
      expect(svc.state, VoiceInputState.idle);
    });

    test('throws VoiceInputException on PERMISSION_DENIED', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge()
        ..onStart = () async =>
            throw PlatformException(code: 'PERMISSION_DENIED', message: 'Microphone denied');
      final svc = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(svc.dispose);
      await expectLater(
        () => svc.captureSpeech(),
        throwsA(isA<VoiceInputException>().having((e) => e.code, 'code', 'PERMISSION_DENIED')),
      );
      expect(svc.state, VoiceInputState.idle);
    });

    test(
      'cancel() during listening/transcribing cancels recording and ignores late completion',
      () async {
        final transcribeGate = Completer<String>();
        addTearDown(() {
          if (!transcribeGate.isCompleted) transcribeGate.complete('');
        });
        final proxy = FakeProxyClient()..onTranscribe = (_, _) => transcribeGate.future;
        addTearDown(proxy.dispose);
        final bridge = FakeVoicePlatformBridge();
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
        await pumpEventQueue();
        expect(service.state, VoiceInputState.transcribing);

        await service.cancel();
        final r2 = await f2;
        expect(r2.cancelled, isTrue);
        expect(service.state, VoiceInputState.idle);

        transcribeGate.complete('stale text');
        await pumpEventQueue();
        expect(service.state, VoiceInputState.idle);
      },
    );
  });

  group('SearchScreen voice integration', () {
    testWidgets(
      'phone narrow 360x800 layout removes submit button and auto-searches after voice input',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final searchedQueries = <String>[];
        final proxy = FakeProxyClient(
          onSearch: (q, _, _) async {
            searchedQueries.add(q);
            return const SearchResults();
          },
          onTranscribe: (_, _) async => 'lo-fi beats',
        );
        addTearDown(proxy.dispose);
        final bridge = FakeVoicePlatformBridge();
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
      },
    );

    testWidgets('TV mode auto-searches after voice transcription and keeps focus on search bar', (
      tester,
    ) async {
      final searchedQueries = <String>[];
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      proxy.onTranscribe = (_, _) async => 'space documentary';
      proxy.onSearch = (q, _, _) async {
        searchedQueries.add(q);
        return const SearchResults(
          videos: [
            RecommendedVideo(
              id: 'vid_space_1',
              title: 'Deep Space',
              channel: 'Astro',
              thumbnailUrl: '',
              durationSeconds: 300,
              durationText: '5:00',
            ),
          ],
        );
      };
      final bridge = FakeVoicePlatformBridge();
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

    testWidgets(
      'empty transcription preserves existing text and shows SnackBar; errors show SnackBar',
      (tester) async {
        final proxy = FakeProxyClient()..onTranscribe = (_, _) async => '   ';
        addTearDown(proxy.dispose);
        final bridge = FakeVoicePlatformBridge();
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
        bridge.onStart = () async => throw PlatformException(
          code: 'PERMISSION_DENIED',
          message: 'Microphone permission denied',
        );
        await tester.tap(find.byKey(const Key('search_voice_button')));
        await tester.pumpAndSettle();
        expect(find.textContaining('Microphone permission denied'), findsOneWidget);
      },
    );

    testWidgets('shows server GEMINI_API_KEY notice SnackBar without recording when unconfigured', (
      tester,
    ) async {
      final proxy = FakeProxyClient(
        httpClient: MockClient(
          (_) async => http.Response('{"status":"ok","voice_transcribe":false}', 200),
        ),
      );
      addTearDown(proxy.dispose);
      await proxy.checkHealth();
      final bridge = FakeVoicePlatformBridge();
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

      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pumpAndSettle();

      expect(bridge.startCalls, 0);
      expect(
        find.text('Voice search requires GEMINI_API_KEY to be configured on the proxy server.'),
        findsOneWidget,
      );
    });
  });

  group('VoiceInputService', () {
    test('stopListening error completes active session cleanly', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = _ThrowingStopVoiceBridge();
      final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(service.dispose);

      final sessionFuture = service.captureSpeech();
      await pumpEventQueue();
      expect(service.state, VoiceInputState.listening);

      await service.stopListening();
      await expectLater(
        sessionFuture,
        throwsA(isA<VoiceInputException>().having((e) => e.code, 'code', 'AUDIO_STOP_FAILED')),
      );
      expect(service.state, VoiceInputState.idle);
    });

    test('treats CANCELLED recording error as cancelled result without throwing', () async {
      final proxy = FakeProxyClient();
      addTearDown(proxy.dispose);
      final bridge = FakeVoicePlatformBridge();
      final service = VoiceInputService(proxyClient: proxy, bridge: bridge);
      addTearDown(service.dispose);

      final sessionFuture = service.captureSpeech();
      expect(service.state, VoiceInputState.listening);
      bridge.onRecordingError?.call('CANCELLED', 'Recording cancelled in background');
      final result = await sessionFuture;
      expect(result.cancelled, isTrue);
      expect(result.text, isEmpty);
      expect(service.state, VoiceInputState.idle);
    });

    testWidgets('SearchScreen cancels active listening on AppLifecycleState.paused', (
      tester,
    ) async {
      final proxy = FakeProxyClient(
        httpClient: MockClient(
          (_) async => http.Response('{"status":"ok","voice_transcribe":true}', 200),
        ),
      );
      addTearDown(proxy.dispose);
      await proxy.checkHealth();
      final bridge = FakeVoicePlatformBridge();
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

      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pump();
      expect(voiceService.state, VoiceInputState.listening);

      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(voiceService.state, VoiceInputState.idle);
      expect(bridge.cancelCalls, greaterThanOrEqualTo(1));
    });

    testWidgets('SearchScreen does not cancel during pending startRecording prompt', (
      tester,
    ) async {
      final startGate = Completer<void>();
      addTearDown(() {
        if (!startGate.isCompleted) startGate.complete();
      });
      final proxy = FakeProxyClient(
        httpClient: MockClient(
          (_) async => http.Response('{"status":"ok","voice_transcribe":true}', 200),
        ),
      );
      addTearDown(proxy.dispose);
      await proxy.checkHealth();
      final bridge = FakeVoicePlatformBridge()..onStart = () => startGate.future;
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

      await tester.tap(find.byKey(const Key('search_voice_button')));
      await tester.pump();
      expect(voiceService.isAwaitingStart, isTrue);

      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(bridge.cancelCalls, 0);

      startGate.complete();
      await tester.pump();
      expect(voiceService.isAwaitingStart, isFalse);
    });
  });
}

class _ThrowingStopVoiceBridge extends FakeVoicePlatformBridge {
  @override
  Future<void> stopRecording() async {
    throw PlatformException(code: 'STOP_FAIL', message: 'recorder crashed');
  }
}
