import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/services/voice_input_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('myou/voice');
  const codec = StandardMethodCodec();

  Future<void> simulateNativeCall(String method, [Object? arguments]) async {
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final data = codec.encodeMethodCall(MethodCall(method, arguments));
    await messenger.handlePlatformMessage('myou/voice', data, (_) {});
  }

  group('MethodChannelVoicePlatformBridge stack handling', () {
    late List<MethodCall> outgoingCalls;

    setUp(() {
      outgoingCalls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          outgoingCalls.add(call);
          return null;
        },
      );
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });

    test('stacked bridges route events to top bridge and restore lower bridge on dispose', () async {
      final levels1 = <double>[];
      final levels2 = <double>[];
      var keyHits1 = 0;
      var keyHits2 = 0;

      final bridge1 = MethodChannelVoicePlatformBridge()
        ..onLevel = levels1.add
        ..onVoiceKeyPressed = () => keyHits1++;
      addTearDown(bridge1.dispose);
      await bridge1.setVoiceKeyEnabled(true);

      final bridge2 = MethodChannelVoicePlatformBridge()
        ..onLevel = levels2.add
        ..onVoiceKeyPressed = () => keyHits2++;
      addTearDown(bridge2.dispose);
      await bridge2.setVoiceKeyEnabled(true);

      await simulateNativeCall('onVoiceLevel', 0.4);
      await simulateNativeCall('onVoiceKeyPressed', 84);
      expect(levels1, isEmpty);
      expect(levels2, [0.4]);
      expect(keyHits1, 0);
      expect(keyHits2, 1);

      // Disposing top bridge (SearchScreen #2) must restore callbacks AND keep voice key enabled for bridge1.
      outgoingCalls.clear();
      bridge2.dispose();
      await pumpEventQueue();
      expect(
        outgoingCalls.any(
          (c) => c.method == 'setVoiceKeyEnabled' && c.arguments['enabled'] == true,
        ),
        isTrue,
      );

      await simulateNativeCall('onVoiceLevel', 0.8);
      await simulateNativeCall('onVoiceKeyPressed', 84);
      expect(levels1, [0.8]);
      expect(levels2, [0.4]);
      expect(keyHits1, 1);
      expect(keyHits2, 1);

      // Disposing last bridge disables voice key forwarding.
      outgoingCalls.clear();
      bridge1.dispose();
      await pumpEventQueue();
      expect(
        outgoingCalls.any(
          (c) => c.method == 'setVoiceKeyEnabled' && c.arguments['enabled'] == false,
        ),
        isTrue,
      );
    });

    test('cancelRecording swallows MissingPluginException and PlatformException', () async {
      final bridge = MethodChannelVoicePlatformBridge();
      addTearDown(bridge.dispose);

      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          calls++;
          throw MissingPluginException('no handler');
        },
      );
      await expectLater(bridge.cancelRecording(), completes);
      expect(calls, 1);

      calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          calls++;
          throw PlatformException(code: 'ERR', message: 'failed');
        },
      );
      await expectLater(bridge.cancelRecording(), completes);
      expect(calls, 1);
    });
  });
}
