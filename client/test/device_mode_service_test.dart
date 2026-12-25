import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/services/device_mode_service.dart';

import 'test_helpers/device_channel_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'detectIsTv handles Android true, false, null, PlatformException, and non-Android',
    () async {
      Object? response;
      var isTvCalls = 0;
      mockDeviceChannel((call) async {
        if (call.method == 'isTv') {
          isTvCalls++;
          if (response is PlatformException) throw response;
          return response;
        }
        return null;
      });

      response = true;
      expect(await detectIsTv(isAndroid: true), isTrue);
      response = false;
      expect(await detectIsTv(isAndroid: true), isFalse);
      response = null;
      expect(await detectIsTv(isAndroid: true), isFalse);
      response = PlatformException(code: 'ERR');
      expect(await detectIsTv(isAndroid: true), isFalse);
      response = true;
      final callsBeforeNonAndroid = isTvCalls;
      expect(await detectIsTv(isAndroid: false), isFalse);
      expect(isTvCalls, callsBeforeNonAndroid);
    },
  );
}
