import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

class MediaServiceBridge {
  static const MethodChannel _channel = MethodChannel('myou/media_service');
  static Future<dynamic> Function(MethodCall)? _activeHandler;

  final StreamController<String> _commandsController = StreamController<String>.broadcast();
  final bool _enabled;
  Future<dynamic> Function(MethodCall)? _handler;

  MediaServiceBridge({bool? enabledOverride})
      : _enabled = enabledOverride ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _handler = (call) async {
        if (call.method == 'onMediaCommand' && call.arguments is String) {
          _commandsController.add(call.arguments as String);
        }
      };
      _activeHandler = _handler;
      _channel.setMethodCallHandler(_handler);
    }
  }

  Stream<String> get commands => _commandsController.stream;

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

  Future<void> stop() async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod('stop');
    } catch (e) {
      LogService.instance.log('[MEDIA_SERVICE] stop failed: $e');
    }
  }

  void emitCommandForTest(String command) {
    _commandsController.add(command);
  }

  void dispose() {
    if (_enabled && _handler != null && identical(_activeHandler, _handler)) {
      _channel.setMethodCallHandler(null);
      _activeHandler = null;
    }
    _commandsController.close();
  }
}
