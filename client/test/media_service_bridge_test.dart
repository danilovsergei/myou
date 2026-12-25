import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_controller.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

class _StopGatedBackend extends FakePlayerBackend {
  final Completer<void> stopStarted = Completer<void>();
  final Completer<void> stopGate = Completer<void>();
  final Completer<void> disposedDone = Completer<void>();
  int disposeCalls = 0;

  @override
  Future<void> stop() async {
    stopCalls++;
    if (!stopStarted.isCompleted) stopStarted.complete();
    await stopGate.future;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    await super.dispose();
    if (!disposedDone.isCompleted) disposedDone.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('MediaServiceBridge', () {
    test('keeps newer handler active when older bridge disposes', () async {
      const channel = MethodChannel('myou/media_service');
      const codec = StandardMethodCodec();
      final oldBridge = MediaServiceBridge(enabled: true);
      final newBridge = MediaServiceBridge(enabled: true);
      addTearDown(newBridge.dispose);

      final received = <String>[];
      final sub = newBridge.commands.listen(received.add);
      addTearDown(sub.cancel);

      oldBridge.dispose();

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onMediaCommand', 'pause')),
        (_) {},
      );
      await pumpEventQueue();
      expect(received, ['pause']);
    });

    test('ignores setEnabled(true) after dispose without throwing StateError', () async {
      final bridge = MediaServiceBridge(enabled: false);
      bridge.dispose();
      bridge.setEnabled(true);
      expect(bridge.isEnabled, isFalse);
    });

    test('re-attaches handler on setEnabled(true) after another bridge disposes', () async {
      const channel = MethodChannel('myou/media_service');
      const codec = StandardMethodCodec();
      final bridgeA = MediaServiceBridge(enabled: true);
      addTearDown(bridgeA.dispose);
      bridgeA.setEnabled(false);

      final bridgeB = MediaServiceBridge(enabled: true);
      bridgeB.dispose();

      final received = <String>[];
      final sub = bridgeA.commands.listen(received.add);
      addTearDown(sub.cancel);

      bridgeA.setEnabled(true);
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onMediaCommand', 'play')),
        (_) {},
      );
      await pumpEventQueue();
      expect(received, ['play']);
    });

    test(
      'PlayerController dispose mid-exit still stops owned bridge and awaits backend.stop',
      () async {
        const channel = MethodChannel('myou/media_service');
        final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final methods = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          methods.add(call.method);
          return null;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

        final backend = _StopGatedBackend();
        addTearDown(() {
          if (!backend.stopGate.isCompleted) backend.stopGate.complete();
        });
        final proxy = FakeProxyClient(
          onResolve: (_, _) async => const ResolvedStreamData(
            youtubeId: 'v1',
            isLive: false,
            durationSeconds: 60,
            videoStreams: [VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136')],
            audioUrl: '',
          ),
        );
        addTearDown(proxy.dispose);

        final ctrl = PlayerController(
          video: const RecommendedVideo(
            id: 'v1',
            title: 'Test',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
          proxyClient: proxy,
          isTv: false,
          isAndroid: true,
          playerBackend: backend,
        );

        final exitFuture = ctrl.stopAndCleanupPlayback();
        await backend.stopStarted.future;
        expect(methods, contains('stop'));

        ctrl.dispose();
        await pumpEventQueue();
        expect(backend.disposeCalls, 0);

        backend.stopGate.complete();
        await exitFuture;
        await backend.disposedDone.future;
        expect(backend.disposeCalls, 1);
      },
    );
  });
}
