import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const MethodChannel kDeviceMethodChannel = MethodChannel('myou/device');

/// Installs a mock handler on `myou/device` and clears it automatically on teardown.
void mockDeviceChannel(Future<Object?>? Function(MethodCall call) handler) {
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(kDeviceMethodChannel, handler);
  addTearDown(() => messenger.setMockMethodCallHandler(kDeviceMethodChannel, null));
}
