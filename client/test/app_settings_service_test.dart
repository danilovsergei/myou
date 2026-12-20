import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/device_mode_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('defaults wifiMaxVideoHeight to 720 and cellularMaxVideoHeight to 480 and persists both independently', () async {
    final service = AppSettingsService();
    await service.load();
    expect(service.wifiMaxVideoHeight, 720);
    expect(service.maxVideoHeight, 720);
    expect(service.cellularMaxVideoHeight, 480);

    await service.setWifiMaxVideoHeight(1080);
    await service.setCellularMaxVideoHeight(360);
    expect(service.wifiMaxVideoHeight, 1080);
    expect(service.cellularMaxVideoHeight, 360);

    final reloaded = AppSettingsService();
    await reloaded.load();
    expect(reloaded.wifiMaxVideoHeight, 1080);
    expect(reloaded.cellularMaxVideoHeight, 360);

    await reloaded.setMaxVideoHeight(null);
    expect(reloaded.wifiMaxVideoHeight, isNull);
    expect(reloaded.cellularMaxVideoHeight, 360);

    final reloadedBest = AppSettingsService();
    await reloadedBest.load();
    expect(reloadedBest.wifiMaxVideoHeight, isNull);
    expect(reloadedBest.cellularMaxVideoHeight, 360);
  });

  test('maxVideoHeightFor returns Wi-Fi or Cellular cap matching NetworkTransport', () async {
    final service = AppSettingsService(
      initialMaxVideoHeight: 720,
      initialCellularMaxVideoHeight: 480,
    );
    expect(service.maxVideoHeightFor(NetworkTransport.wifi), 720);
    expect(service.maxVideoHeightFor(NetworkTransport.cellular), 480);

    await service.setCellularMaxVideoHeight(1080);
    expect(service.maxVideoHeightFor(NetworkTransport.wifi), 720);
    expect(service.maxVideoHeightFor(NetworkTransport.cellular), 1080);
  });

  test('pickDefaultStream respects maxHeight cap, handles gaps, unsorted lists, lowest fallback, and best available', () {
    const descending = [
      VideoStreamOption(height: 2160, formatId: '313', url: 'http://p/2160'),
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
      VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
      VideoStreamOption(height: 360, formatId: '18', url: 'http://p/360'),
    ];

    expect(
      AppSettingsService.pickDefaultStream(descending, maxHeight: 720).formatId,
      '136',
    );

    const gapped = [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
      VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
      VideoStreamOption(height: 360, formatId: '18', url: 'http://p/360'),
    ];
    expect(
      AppSettingsService.pickDefaultStream(gapped, maxHeight: 720).formatId,
      '135',
    );

    const unsorted = [
      VideoStreamOption(height: 480, formatId: '135', url: 'http://p/480'),
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
    ];
    expect(
      AppSettingsService.pickDefaultStream(unsorted, maxHeight: 720).formatId,
      '136',
    );

    const onlyHigh = [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://p/720'),
    ];
    expect(
      AppSettingsService.pickDefaultStream(onlyHigh, maxHeight: 360).formatId,
      '136',
    );

    expect(
      AppSettingsService.pickDefaultStream(descending, maxHeight: null).formatId,
      '313',
    );

    const withZeroHeight = [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/1080'),
      VideoStreamOption(height: 0, formatId: '0', url: 'http://p/0'),
    ];
    expect(
      AppSettingsService.pickDefaultStream(withZeroHeight, maxHeight: 720).formatId,
      '137',
    );
  });

  test('DeviceModeService.detectNetworkTransport decodes cellular, wifi, null, exceptions, and non-Android', () async {
    const channel = MethodChannel('myou/device');
    String? mockReturn;
    bool throwError = false;

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async {
        if (call.method == 'getNetworkType') {
          if (throwError) throw PlatformException(code: 'ERR');
          return mockReturn;
        }
        return null;
      },
    );
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    mockReturn = 'cellular';
    expect(await DeviceModeService.detectNetworkTransport(isAndroidOverride: true), NetworkTransport.cellular);

    mockReturn = 'wifi';
    expect(await DeviceModeService.detectNetworkTransport(isAndroidOverride: true), NetworkTransport.wifi);

    mockReturn = null;
    expect(await DeviceModeService.detectNetworkTransport(isAndroidOverride: true), NetworkTransport.wifi);

    throwError = true;
    expect(await DeviceModeService.detectNetworkTransport(isAndroidOverride: true), NetworkTransport.wifi);

    expect(await DeviceModeService.detectNetworkTransport(isAndroidOverride: false), NetworkTransport.wifi);
  });
}
