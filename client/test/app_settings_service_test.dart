import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/device_mode_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/device_channel_mock.dart';
import 'test_helpers/fake_shared_preferences_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'defaults wifiMaxVideoHeight to 720 and cellularMaxVideoHeight to 480 and persists both independently',
    () async {
      final service = AppSettingsService();
      addTearDown(service.dispose);
      await service.load();
      expect(service.wifiMaxVideoHeight, 720);
      expect(service.cellularMaxVideoHeight, 480);

      await service.setWifiMaxVideoHeight(1080);
      await service.setCellularMaxVideoHeight(360);
      expect(service.wifiMaxVideoHeight, 1080);
      expect(service.cellularMaxVideoHeight, 360);

      final reloaded = AppSettingsService();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.wifiMaxVideoHeight, 1080);
      expect(reloaded.cellularMaxVideoHeight, 360);

      await reloaded.setWifiMaxVideoHeight(null);
      expect(reloaded.wifiMaxVideoHeight, isNull);
      expect(reloaded.cellularMaxVideoHeight, 360);

      final reloadedBest = AppSettingsService();
      addTearDown(reloadedBest.dispose);
      await reloadedBest.load();
      expect(reloadedBest.wifiMaxVideoHeight, isNull);
      expect(reloadedBest.cellularMaxVideoHeight, 360);
    },
  );

  test('maxVideoHeightFor returns Wi-Fi or Cellular cap matching NetworkTransport', () async {
    final service = AppSettingsService(
      initialMaxVideoHeight: 720,
      initialCellularMaxVideoHeight: 480,
    );
    addTearDown(service.dispose);
    expect(service.maxVideoHeightFor(NetworkTransport.wifi), 720);
    expect(service.maxVideoHeightFor(NetworkTransport.cellular), 480);

    await service.setCellularMaxVideoHeight(1080);
    expect(service.maxVideoHeightFor(NetworkTransport.wifi), 720);
    expect(service.maxVideoHeightFor(NetworkTransport.cellular), 1080);
  });

  test(
    'pickDefaultStream respects maxHeight cap, handles gaps, unsorted lists, lowest fallback, and best available',
    () {
      const descending = [
        VideoStreamOption(height: 2160, formatId: '313', url: 'http://p/2160'),
        VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
        VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
        VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
        VideoStreamOption(height: 360, formatId: '18', url: 'http://p/360'),
      ];

      expect(AppSettingsService.pickDefaultStream(descending, maxHeight: 720).formatId, '136');

      const gapped = [
        VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
        VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
        VideoStreamOption(height: 360, formatId: '18', url: 'http://p/360'),
      ];
      expect(AppSettingsService.pickDefaultStream(gapped, maxHeight: 720).formatId, '135');

      const unsorted = [
        VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
        VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
        VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
      ];
      expect(AppSettingsService.pickDefaultStream(unsorted, maxHeight: 720).formatId, '136');

      const onlyHigh = [
        VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
        VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
      ];
      expect(AppSettingsService.pickDefaultStream(onlyHigh, maxHeight: 360).formatId, '136');

      expect(AppSettingsService.pickDefaultStream(descending, maxHeight: null).formatId, '313');

      const withZeroHeight = [
        VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
        VideoStreamOption(height: 0, formatId: '0', url: 'http://p/0'),
      ];
      expect(AppSettingsService.pickDefaultStream(withZeroHeight, maxHeight: 720).formatId, '137');
    },
  );

  test(
    'detectNetworkTransport decodes cellular, wifi, null, exceptions, and non-Android',
    () async {
      String? mockReturn;
      bool throwError = false;

      mockDeviceChannel((call) async {
        if (call.method == 'getNetworkType') {
          if (throwError) throw PlatformException(code: 'ERR');
          return mockReturn;
        }
        return null;
      });

      mockReturn = 'cellular';
      expect(await detectNetworkTransport(isAndroid: true), NetworkTransport.cellular);

      mockReturn = 'wifi';
      expect(await detectNetworkTransport(isAndroid: true), NetworkTransport.wifi);

      mockReturn = null;
      expect(await detectNetworkTransport(isAndroid: true), NetworkTransport.wifi);

      throwError = true;
      expect(await detectNetworkTransport(isAndroid: true), NetworkTransport.wifi);

      expect(await detectNetworkTransport(isAndroid: false), NetworkTransport.wifi);
    },
  );

  test('disposing AppSettingsService before async load/set completes does not throw', () async {
    SharedPreferences.setMockInitialValues({'myou_max_video_height': 1080});
    final service = AppSettingsService();
    final loadFut = service.load();
    final setFut = service.setCellularMaxVideoHeight(360);
    service.dispose();
    await expectLater(Future.wait([loadFut, setFut]), completes);
  });

  test(
    'load absorbs SharedPreferences failure and setters persist latest value in order',
    () async {
      final brokenStore = FakeSharedPreferencesStore(throwOnGetAll: true);
      installFakeSharedPreferencesStore(brokenStore);

      final broken = AppSettingsService();
      addTearDown(broken.dispose);
      await expectLater(broken.load(), completes);
      expect(brokenStore.getAllCalled, isTrue);
      expect(broken.wifiMaxVideoHeight, AppSettingsService.defaultWifiMaxVideoHeight);

      final okStore = FakeSharedPreferencesStore();
      installFakeSharedPreferencesStore(okStore);
      final ok = AppSettingsService();
      addTearDown(ok.dispose);
      await Future.wait([ok.setWifiMaxVideoHeight(480), ok.setWifiMaxVideoHeight(1080)]);
      final reloaded = AppSettingsService();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.wifiMaxVideoHeight, 1080);
    },
  );

  test('load does not clobber concurrent setWifiMaxVideoHeight write', () async {
    final getAllStarted = Completer<void>();
    final getAllGate = Completer<void>();
    addTearDown(() {
      if (!getAllGate.isCompleted) getAllGate.complete();
    });
    final store = FakeSharedPreferencesStore(
      initialValues: {'flutter.myou_max_video_height': 480},
      getAllStarted: getAllStarted,
      getAllGate: getAllGate,
    );
    installFakeSharedPreferencesStore(store);

    final service = AppSettingsService();
    addTearDown(service.dispose);
    final loadFut = service.load();
    await getAllStarted.future;
    final setFut = service.setWifiMaxVideoHeight(1080);
    getAllGate.complete();
    await Future.wait([loadFut, setFut]);
    expect(store.getAllCalled, isTrue);
    expect(service.wifiMaxVideoHeight, 1080);

    // Also verify a write issued synchronously in the same turn as load() is never clobbered.
    final sameTurnStore = FakeSharedPreferencesStore(
      initialValues: {'flutter.myou_max_video_height': 360},
    );
    installFakeSharedPreferencesStore(sameTurnStore);
    final sameTurn = AppSettingsService();
    addTearDown(sameTurn.dispose);
    final sameTurnLoad = sameTurn.load();
    final sameTurnSet = sameTurn.setWifiMaxVideoHeight(720);
    await Future.wait([sameTurnLoad, sameTurnSet]);
    expect(sameTurn.wifiMaxVideoHeight, 720);
  });

  test(
    'setWifiMaxVideoHeight and setShowPlayerDiagnostics roll back when prefs returns false',
    () async {
      installFakeSharedPreferencesStore(FakeSharedPreferencesStore(returnFalseOnSet: true));

      final service = AppSettingsService(
        initialMaxVideoHeight: 720,
        initialShowPlayerDiagnostics: false,
      );
      addTearDown(service.dispose);

      await service.setWifiMaxVideoHeight(1080);
      expect(service.wifiMaxVideoHeight, 720);

      await service.setShowPlayerDiagnostics(true);
      expect(service.showPlayerDiagnostics, isFalse);
    },
  );

  test(
    'showPlayerDiagnostics defaults to false, persists, reloads, and notifies listeners',
    () async {
      SharedPreferences.setMockInitialValues({});
      final service = AppSettingsService();
      addTearDown(service.dispose);
      expect(service.showPlayerDiagnostics, isFalse);

      var notified = 0;
      service.addListener(() => notified++);

      await service.setShowPlayerDiagnostics(true);
      expect(service.showPlayerDiagnostics, isTrue);
      expect(notified, 1);

      final reloaded = AppSettingsService();
      addTearDown(reloaded.dispose);
      await reloaded.load();
      expect(reloaded.showPlayerDiagnostics, isTrue);

      await service.setShowPlayerDiagnostics(false);
      expect(service.showPlayerDiagnostics, isFalse);
      expect(notified, 2);

      final reloadedFalse = AppSettingsService(initialShowPlayerDiagnostics: true);
      addTearDown(reloadedFalse.dispose);
      await reloadedFalse.load();
      expect(reloadedFalse.showPlayerDiagnostics, isFalse);
    },
  );
}
