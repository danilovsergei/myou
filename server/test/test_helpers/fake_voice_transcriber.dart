import 'dart:typed_data';

import 'package:myou_server/voice_transcriber.dart';

/// Shared [VocabularyAwareVoiceTranscriber] fake for server unit tests.
class FakeVoiceTranscriber implements VocabularyAwareVoiceTranscriber {
  @override
  final bool isConfigured;

  @override
  final String providerName;

  Future<String> Function(Uint8List audioBytes, String mimeType)? onTranscribe;

  List<String>? lastVocabulary;
  int plainCallCount = 0;
  int vocabCallCount = 0;

  FakeVoiceTranscriber({
    this.isConfigured = true,
    this.providerName = 'gemini',
    this.onTranscribe,
  });

  @override
  Future<String> transcribe(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
  }) async {
    plainCallCount++;
    final handler = onTranscribe;
    if (handler != null) return handler(audioBytes, mimeType);
    return 'transcribed text';
  }

  @override
  Future<String> transcribeWithVocabulary(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    List<String> customVocabulary = const [],
  }) async {
    vocabCallCount++;
    lastVocabulary = List<String>.from(customVocabulary);
    return 'transcribed text';
  }

  @override
  void close() {}
}
