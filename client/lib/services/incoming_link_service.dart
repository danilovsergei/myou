import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

class IncomingLinkService {
  static const MethodChannel _channel = MethodChannel('myou/links');
  static Future<dynamic> Function(MethodCall)? _activeHandler;

  final String? _initialLinkOverride;
  final Stream<String>? _linkStreamOverride;
  final StreamController<String> _controller = StreamController<String>.broadcast();
  StreamSubscription<String>? _overrideSub;
  Future<dynamic> Function(MethodCall)? _handler;
  bool _disposed = false;

  IncomingLinkService({
    @visibleForTesting String? initialLinkOverride,
    @visibleForTesting Stream<String>? linkStreamOverride,
  })  : _initialLinkOverride = initialLinkOverride,
        _linkStreamOverride = linkStreamOverride {
    if (_linkStreamOverride != null) {
      _overrideSub = _linkStreamOverride.listen(_emitIfValid);
    } else if (_initialLinkOverride == null) {
      _handler = _handleMethodCall;
      _activeHandler = _handler;
      _channel.setMethodCallHandler(_handler);
    }
  }

  Stream<String> get links => _controller.stream;

  void _emitIfValid(String? raw) {
    if (_disposed || raw == null) return;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return;
    _controller.add(trimmed);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onIncomingLink') {
      final arg = call.arguments;
      if (arg is String) {
        _emitIfValid(arg);
      }
    }
    return null;
  }

  Future<String?> consumeInitialLink() async {
    if (_linkStreamOverride != null || _initialLinkOverride != null) {
      final trimmed = _initialLinkOverride?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    }
    try {
      final raw = await _channel.invokeMethod<String>('consumeInitialLink');
      final trimmed = raw?.trim();
      return (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    } on MissingPluginException {
      return null;
    } on PlatformException catch (e) {
      LogService.instance.log('[LINKS] consumeInitialLink failed: ${e.code} ${e.message ?? ""}');
      return null;
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _overrideSub?.cancel();
    if (_handler != null && identical(_activeHandler, _handler)) {
      _channel.setMethodCallHandler(null);
      _activeHandler = null;
    }
    _controller.close();
  }
}
