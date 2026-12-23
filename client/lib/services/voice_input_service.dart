import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';
import 'proxy_client.dart';

enum VoiceInputState { idle, listening, transcribing }

class VoiceInputResult {
  final String text;
  final bool usedFallback;
  final bool cancelled;

  const VoiceInputResult({
    required this.text,
    this.usedFallback = false,
    this.cancelled = false,
  });
}

class VoiceInputException implements Exception {
  final String code;
  final String message;

  const VoiceInputException(this.code, this.message);

  @override
  String toString() => message;
}

abstract class VoicePlatformBridge {
  void Function(double level)? onLevel;
  void Function(Uint8List wavBytes)? onRecordingComplete;
  void Function(String code, String message)? onRecordingError;

  Future<void> startRecording();
  Future<void> stopRecording();
  Future<void> cancelRecording();
  Future<String> recognizeSpeechFallback();
  void dispose();
}

/// Optional capability interface for bridges that can forward hardware
/// search/voice key presses (`KEYCODE_SEARCH`, `KEYCODE_VOICE_ASSIST`, `KEYCODE_ASSIST`).
abstract interface class VoiceKeyPlatformBridge {
  set onVoiceKeyPressed(void Function()? callback);
  Future<void> setVoiceKeyEnabled(bool enabled);
}

class MethodChannelVoicePlatformBridge implements VoicePlatformBridge, VoiceKeyPlatformBridge {
  static const MethodChannel _channel = MethodChannel('myou/voice');
  static final List<MethodChannelVoicePlatformBridge> _activeStack = [];
  static bool _handlerInstalled = false;

  static Future<dynamic> _dispatchMethodCall(MethodCall call) async {
    if (_activeStack.isEmpty) return null;
    return _activeStack.last._handleMethodCall(call);
  }

  static void _ensureHandlerInstalled() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_dispatchMethodCall);
  }

  static Future<void> _sendVoiceKeyEnabled(bool enabled) async {
    try {
      await _channel.invokeMethod<void>('setVoiceKeyEnabled', {'enabled': enabled});
    } on MissingPluginException {
      // Ignored on non-Android platforms or tests without a native handler.
    } on PlatformException {
      // Best-effort key forwarding toggle.
    }
  }

  bool _wantsVoiceKey = false;
  bool _disposed = false;

  @override
  void Function(double level)? onLevel;

  @override
  void Function(Uint8List wavBytes)? onRecordingComplete;

  @override
  void Function(String code, String message)? onRecordingError;

  @override
  void Function()? onVoiceKeyPressed;

  MethodChannelVoicePlatformBridge() {
    _ensureHandlerInstalled();
    _activeStack.add(this);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    switch (call.method) {
      case 'onVoiceLevel':
        final level = (call.arguments as num?)?.toDouble() ?? 0.0;
        onLevel?.call(level.clamp(0.0, 1.0));
        break;
      case 'onRecordingComplete':
        final raw = call.arguments;
        if (raw is Uint8List) {
          onRecordingComplete?.call(raw);
        } else {
          onRecordingComplete?.call(Uint8List(0));
        }
        break;
      case 'onRecordingError':
        final map = call.arguments as Map<dynamic, dynamic>?;
        final code = map?['code']?.toString() ?? 'AUDIO_RECORD_FAILED';
        final message = map?['message']?.toString() ?? 'Recording error';
        onRecordingError?.call(code, message);
        break;
      case 'onVoiceKeyPressed':
        onVoiceKeyPressed?.call();
        break;
    }
  }

  @override
  Future<void> setVoiceKeyEnabled(bool enabled) {
    if (_disposed) return Future.value();
    _wantsVoiceKey = enabled;
    final effectiveEnabled = _activeStack.isNotEmpty && _activeStack.last._wantsVoiceKey;
    return _sendVoiceKeyEnabled(effectiveEnabled);
  }

  @override
  Future<void> startRecording() => _channel.invokeMethod<void>('startRecording');

  @override
  Future<void> stopRecording() => _channel.invokeMethod<void>('stopRecording');

  @override
  Future<void> cancelRecording() async {
    try {
      await _channel.invokeMethod<void>('cancelRecording');
    } on MissingPluginException {
      // Ignored on non-Android platforms or tests without a native handler.
    } on PlatformException {
      // Best-effort cancellation.
    }
  }

  @override
  Future<String> recognizeSpeechFallback() async {
    final text = await _channel.invokeMethod<String>('recognizeSpeechFallback');
    return text?.trim() ?? '';
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _wantsVoiceKey = false;
    onLevel = null;
    onRecordingComplete = null;
    onRecordingError = null;
    onVoiceKeyPressed = null;
    _activeStack.remove(this);
    if (_activeStack.isEmpty) {
      _handlerInstalled = false;
      _channel.setMethodCallHandler(null);
      unawaited(_sendVoiceKeyEnabled(false));
    } else {
      unawaited(_sendVoiceKeyEnabled(_activeStack.last._wantsVoiceKey));
    }
  }
}

/// Captures voice search queries via the proxy's Gemini transcription endpoint,
/// automatically falling back to Android's built-in speech recognizer when
/// Gemini is unconfigured, rate-limited, or unavailable.
class VoiceInputService extends ChangeNotifier {
  static const int _wavHeaderBytes = 44;

  final ProxyClient proxyClient;
  final VoicePlatformBridge _bridge;

  VoiceInputState _state = VoiceInputState.idle;
  double _level = 0.0;
  int _sessionId = 0;
  bool _disposed = false;
  Completer<VoiceInputResult>? _activeCompleter;

  VoiceInputService({
    required this.proxyClient,
    VoicePlatformBridge? bridge,
  }) : _bridge = bridge ?? MethodChannelVoicePlatformBridge() {
    _bridge.onLevel = _handleLevel;
    _bridge.onRecordingComplete = _handleRecordingComplete;
    _bridge.onRecordingError = _handleRecordingError;
  }

  VoiceInputState get state => _state;
  double get level => _level;

  void setVoiceKeyCallback(VoidCallback? callback) {
    final bridge = _bridge;
    if (bridge is VoiceKeyPlatformBridge) {
      final keyBridge = bridge as VoiceKeyPlatformBridge;
      keyBridge.onVoiceKeyPressed = callback;
      unawaited(keyBridge.setVoiceKeyEnabled(callback != null));
    }
  }

  void _setState(VoiceInputState next, {double? level}) {
    if (_disposed) return;
    final nextLevel = level ?? (next == VoiceInputState.idle ? 0.0 : _level);
    if (_state == next && _level == nextLevel) return;
    _state = next;
    _level = nextLevel;
    notifyListeners();
  }

  void _handleLevel(double value) {
    if (_disposed || _state != VoiceInputState.listening) return;
    _level = value.clamp(0.0, 1.0);
    notifyListeners();
  }

  Future<VoiceInputResult> captureSpeech() async {
    if (_disposed) {
      return const VoiceInputResult(text: '', cancelled: true);
    }
    if (_activeCompleter != null && !_activeCompleter!.isCompleted) {
      return const VoiceInputResult(text: '', cancelled: true);
    }

    final sessionId = ++_sessionId;
    final completer = Completer<VoiceInputResult>();
    _activeCompleter = completer;

    // Skip recording when the server already told us Gemini transcription is disabled.
    if (proxyClient.voiceTranscribeAvailable == false) {
      LogService.instance.log('[VOICE] Gemini unavailable; using Android RecognizerIntent directly');
      unawaited(_finishWithFallback(sessionId));
      return completer.future;
    }

    _setState(VoiceInputState.listening, level: 0.0);
    try {
      await _bridge.startRecording();
    } on MissingPluginException catch (e) {
      LogService.instance.log('[VOICE] Missing voice plugin ($e); falling back to Android speech');
      if (sessionId != _sessionId) return completer.future;
      unawaited(_finishWithFallback(sessionId));
    } on PlatformException catch (e) {
      if (sessionId != _sessionId) return completer.future;
      if (e.code == 'PERMISSION_DENIED') {
        _completeError(
          sessionId,
          VoiceInputException(e.code, e.message ?? 'Microphone permission denied.'),
        );
      } else {
        LogService.instance.log(
          '[VOICE] Native recording failed (${e.code}: ${e.message}); falling back to Android speech',
        );
        unawaited(_finishWithFallback(sessionId));
      }
    } catch (e) {
      if (sessionId != _sessionId) return completer.future;
      LogService.instance.log('[VOICE] Failed to start recording ($e); falling back to Android speech');
      unawaited(_finishWithFallback(sessionId));
    }

    return completer.future;
  }

  Future<void> stopListening() async {
    if (_disposed || _state != VoiceInputState.listening) return;
    try {
      await _bridge.stopRecording();
    } catch (e) {
      LogService.instance.log('[VOICE] stopRecording error: $e');
    }
  }

  Future<void> cancel() async {
    final sessionId = ++_sessionId;
    final pending = _activeCompleter;
    _activeCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(const VoiceInputResult(text: '', cancelled: true));
    }
    _setState(VoiceInputState.idle, level: 0.0);
    try {
      await _bridge.cancelRecording();
    } catch (e) {
      LogService.instance.log('[VOICE] cancelRecording error (session=$sessionId): $e');
    }
  }

  void _handleRecordingComplete(Uint8List wavBytes) {
    final sessionId = _sessionId;
    if (_disposed || _activeCompleter == null || _activeCompleter!.isCompleted) return;
    if (_state != VoiceInputState.listening) return;

    if (wavBytes.length <= _wavHeaderBytes) {
      _completeResult(sessionId, const VoiceInputResult(text: ''));
      return;
    }

    unawaited(_transcribeWithGemini(sessionId, wavBytes));
  }

  void _handleRecordingError(String code, String message) {
    final sessionId = _sessionId;
    if (_disposed || _activeCompleter == null || _activeCompleter!.isCompleted) return;
    if (_state != VoiceInputState.listening) return;

    if (code == 'PERMISSION_DENIED') {
      _completeError(sessionId, VoiceInputException(code, message));
      return;
    }

    LogService.instance.log('[VOICE] Recording error ($code: $message); falling back to Android speech');
    unawaited(_finishWithFallback(sessionId));
  }

  Future<void> _transcribeWithGemini(int sessionId, Uint8List wavBytes) async {
    _setState(VoiceInputState.transcribing, level: 0.0);
    try {
      final text = await proxyClient.transcribeAudio(wavBytes);
      if (_disposed || sessionId != _sessionId) return;
      _completeResult(sessionId, VoiceInputResult(text: text.trim(), usedFallback: false));
    } catch (e) {
      if (_disposed || sessionId != _sessionId) return;
      LogService.instance.log('[VOICE] Gemini transcription failed ($e); falling back to Android speech');
      await _finishWithFallback(sessionId);
    }
  }

  Future<void> _finishWithFallback(int sessionId) async {
    if (_disposed || sessionId != _sessionId) return;
    _setState(VoiceInputState.listening, level: 0.0);
    try {
      final text = await _bridge.recognizeSpeechFallback();
      if (_disposed || sessionId != _sessionId) return;
      _completeResult(sessionId, VoiceInputResult(text: text.trim(), usedFallback: true));
    } on PlatformException catch (e) {
      if (_disposed || sessionId != _sessionId) return;
      _completeError(
        sessionId,
        VoiceInputException(e.code, e.message ?? 'Voice search is unavailable on this device.'),
      );
    } on MissingPluginException {
      if (_disposed || sessionId != _sessionId) return;
      _completeError(
        sessionId,
        const VoiceInputException(
          'SPEECH_UNAVAILABLE',
          'Voice search is unavailable on this device.',
        ),
      );
    } catch (e) {
      if (_disposed || sessionId != _sessionId) return;
      _completeError(sessionId, VoiceInputException('SPEECH_FAILED', e.toString()));
    }
  }

  void _completeResult(int sessionId, VoiceInputResult result) {
    if (sessionId != _sessionId) return;
    final pending = _activeCompleter;
    _activeCompleter = null;
    _setState(VoiceInputState.idle, level: 0.0);
    if (pending != null && !pending.isCompleted) {
      pending.complete(result);
    }
  }

  void _completeError(int sessionId, Object error) {
    if (sessionId != _sessionId) return;
    final pending = _activeCompleter;
    _activeCompleter = null;
    _setState(VoiceInputState.idle, level: 0.0);
    if (pending != null && !pending.isCompleted) {
      pending.completeError(error);
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_sessionId;
    final pending = _activeCompleter;
    _activeCompleter = null;
    if (pending != null && !pending.isCompleted) {
      pending.complete(const VoiceInputResult(text: '', cancelled: true));
    }
    try {
      unawaited(_bridge.cancelRecording());
    } catch (_) {}
    final bridge = _bridge;
    if (bridge is VoiceKeyPlatformBridge) {
      final keyBridge = bridge as VoiceKeyPlatformBridge;
      keyBridge.onVoiceKeyPressed = null;
      unawaited(keyBridge.setVoiceKeyEnabled(false));
    }
    _bridge.dispose();
    super.dispose();
  }
}
