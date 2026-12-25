import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

class MediaServiceBridge {
  static const MethodChannel _channel = MethodChannel('myou/media_service');
  static Future<dynamic> Function(MethodCall)? _activeHandler;

  StreamController<String>? _commandsController;
  bool _enabled;
  bool _disposed = false;
  Future<dynamic> Function(MethodCall)? _handler;

  StreamController<String> _ensureCommandsController() =>
      _commandsController ??= StreamController<String>.broadcast();

  MediaServiceBridge({bool? enabled}) : _enabled = enabled ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _attachHandler();
    }
  }

  bool get isEnabled => _enabled;

  void _attachHandler() {
    if (_handler != null && identical(_activeHandler, _handler)) return;
    _handler ??= (call) async {
      if (_disposed || !_enabled) return;
      if (call.method == 'onMediaCommand' && call.arguments is String) {
        _commandsController?.add(call.arguments as String);
      }
    };
    _activeHandler = _handler;
    _channel.setMethodCallHandler(_handler);
  }

  void _detachHandler() {
    if (_handler != null && identical(_activeHandler, _handler)) {
      _channel.setMethodCallHandler(null);
      _activeHandler = null;
    }
    _handler = null;
  }

  void setEnabled(bool enabled) {
    if (_disposed || _enabled == enabled) return;
    if (enabled) {
      _enabled = true;
      _attachHandler();
    } else {
      _enabled = false;
      unawaited(
        _invokeStop().whenComplete(() {
          if (!_enabled) _detachHandler();
        }),
      );
    }
  }

  Stream<String> get commands => _ensureCommandsController().stream;

  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod('startOrUpdate', {
        'title': title,
        'channel': channel,
        'isPlaying': isPlaying,
      });
    } catch (e) {
      LogService.instance.log('[MEDIA_SERVICE] startOrUpdate failed: $e');
    }
  }

  Future<void> _invokeStop() async {
    try {
      await _channel.invokeMethod('stop');
    } catch (e) {
      LogService.instance.log('[MEDIA_SERVICE] stop failed: $e');
    }
  }

  Future<void> stop() async {
    if (!_enabled) return;
    await _invokeStop();
  }

  @visibleForTesting
  void emitCommandForTest(String command) {
    _ensureCommandsController().add(command);
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _enabled = false;
    _detachHandler();
    _commandsController?.close();
  }
}
