import 'dart:typed_data';

import 'package:myou_client/services/voice_input_service.dart';

/// Shared configurable [VoicePlatformBridge] and [VoiceKeyPlatformBridge] fake for voice tests.
class FakeVoicePlatformBridge implements VoicePlatformBridge, VoiceKeyPlatformBridge {
  @override
  void Function(double level)? onLevel;

  @override
  void Function(Uint8List wavBytes)? onRecordingComplete;

  @override
  void Function(String code, String message)? onRecordingError;

  @override
  void Function()? onVoiceKeyPressed;

  final List<bool> voiceKeyEnabledCalls = [];
  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;

  Future<void> Function()? onStart;

  @override
  Future<void> setVoiceKeyEnabled(bool enabled) async {
    voiceKeyEnabledCalls.add(enabled);
  }

  @override
  Future<void> startRecording() async {
    startCalls++;
    if (onStart != null) await onStart!();
  }

  @override
  Future<void> stopRecording() async {
    stopCalls++;
  }

  @override
  Future<void> cancelRecording() async {
    cancelCalls++;
  }

  @override
  void dispose() {
    onLevel = null;
    onRecordingComplete = null;
    onRecordingError = null;
    onVoiceKeyPressed = null;
  }
}
