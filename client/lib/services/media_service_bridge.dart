import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class MediaServiceBridge {
  static const MethodChannel _channel = MethodChannel('myou/media_service');

  final StreamController<String> _commandsController = StreamController<String>.broadcast();
  final bool _enabled;

  MediaServiceBridge({bool? enabledOverride})
      : _enabled = enabledOverride ?? (!kIsWeb && Platform.isAndroid) {
    if (_enabled) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onMediaCommand' && call.arguments is String) {
          _commandsController.add(call.arguments as String);
        }
      });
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
    } catch (_) {}
  }

  Future<void> stop() async {
    if (!_enabled) return;
    try {
      await _channel.invokeMethod('stop');
    } catch (_) {}
  }

  void emitCommandForTest(String command) {
    _commandsController.add(command);
  }

  void dispose() {
    if (_enabled) {
      _channel.setMethodCallHandler(null);
    }
    _commandsController.close();
  }
}
