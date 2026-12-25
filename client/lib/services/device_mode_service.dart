import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

enum NetworkTransport { wifi, cellular }

const MethodChannel _deviceChannel = MethodChannel('myou/device');

Future<bool> detectIsTv({bool? isAndroid}) async {
  const compileTimeTv = bool.fromEnvironment('IS_TV');
  if (compileTimeTv) return true;
  final onAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (!onAndroid) return false;

  try {
    final res = await _deviceChannel.invokeMethod<bool>('isTv');
    return res ?? false;
  } catch (e) {
    LogService.instance.log('[DEVICE] detectIsTv channel call failed: $e');
    return false;
  }
}

/// Returns `NetworkTransport.cellular` when the device's active or underlying
/// VPN transport is mobile data, otherwise `NetworkTransport.wifi`.
Future<NetworkTransport> detectNetworkTransport({bool? isAndroid}) async {
  final onAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);
  if (!onAndroid) return NetworkTransport.wifi;

  try {
    final raw = await _deviceChannel.invokeMethod<String>('getNetworkType');
    return raw == 'cellular' ? NetworkTransport.cellular : NetworkTransport.wifi;
  } catch (e) {
    LogService.instance.log('[DEVICE] detectNetworkTransport channel call failed: $e');
    return NetworkTransport.wifi;
  }
}
