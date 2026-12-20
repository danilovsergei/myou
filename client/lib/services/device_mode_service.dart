import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum NetworkTransport { wifi, cellular }

class DeviceModeService {
  static const MethodChannel _channel = MethodChannel('myou/device');

  static Future<bool> detectIsTv({
    bool? isTvBuildFlagOverride,
    bool? isAndroidOverride,
  }) async {
    const compileTimeTv = bool.fromEnvironment('IS_TV');
    if (isTvBuildFlagOverride ?? compileTimeTv) return true;
    final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
    if (!isAndroid) return false;

    try {
      final res = await _channel.invokeMethod<bool>('isTv');
      return res ?? false;
    } catch (_) {
      return false;
    }
  }

  /// Returns `NetworkTransport.cellular` when the device's active or underlying
  /// VPN transport is mobile data, otherwise `NetworkTransport.wifi`.
  static Future<NetworkTransport> detectNetworkTransport({
    bool? isAndroidOverride,
  }) async {
    final isAndroid = isAndroidOverride ?? (!kIsWeb && Platform.isAndroid);
    if (!isAndroid) return NetworkTransport.wifi;

    try {
      final raw = await _channel.invokeMethod<String>('getNetworkType');
      return raw == 'cellular' ? NetworkTransport.cellular : NetworkTransport.wifi;
    } catch (_) {
      return NetworkTransport.wifi;
    }
  }
}
