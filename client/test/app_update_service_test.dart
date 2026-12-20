import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppUpdateService', () {
    test('checkForUpdates passes target and abi and sets hasUpdate when remote build is newer', () async {
      Uri? requestedUri;
      final mockHttp = MockClient((req) async {
        requestedUri = req.url;
        return http.Response(
          jsonEncode({
            'version': '1.0.0+1797575000',
            'version_name': '1.0.0',
            'build_number': '1797575000',
            'git_commit': 'abc9999',
            'apk_name': 'myou-arm64.apk',
            'size_bytes': 51000000,
            'download_url': 'http://192.168.31.49:8090/download/myou-arm64.apk',
            'notes': 'Stream server build',
          }),
          200,
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1797574000',
          gitCommit: '27f0ca8',
          formattedBuildTime: 'Dec 17, 22:45',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');

      expect(requestedUri?.path, '/api/updates/latest');
      expect(requestedUri?.queryParameters['target'], 'phone');
      expect(requestedUri?.queryParameters['abi'], 'arm64-v8a');
      expect(info.hasUpdate, isTrue);
      expect(info.latestBuildNumber, '1797575000');
      expect(info.latestCommit, 'abc9999');
      expect(info.downloadUrl, 'http://192.168.31.49:8090/download/myou-arm64.apk');
    });

    test('checkForUpdates passes target=tv and sets hasUpdate=false when build is same or older', () async {
      Uri? requestedUri;
      final mockHttp = MockClient((req) async {
        requestedUri = req.url;
        return http.Response(
          jsonEncode({
            'version': '1.0.0+1797575000',
            'version_name': '1.0.0',
            'build_number': '1797575000',
            'download_url': 'http://192.168.31.49:8090/download/myou-tv.apk',
          }),
          200,
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1797575000',
          formattedBuildTime: 'Dec 17, 22:50',
        ),
        deviceTargetProvider: () async => const {'isTv': true, 'abi': 'armeabi-v7a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');

      expect(requestedUri?.queryParameters['target'], 'tv');
      expect(requestedUri?.queryParameters['abi'], 'armeabi-v7a');
      expect(info.hasUpdate, isFalse);
    });

    test('checkForUpdates throws ProxyHttpException on non-200 error response', () async {
      final mockHttp = MockClient(
        (_) async => http.Response(jsonEncode({'error': 'No APK builds found'}), 404),
      );
      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1',
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      expect(
        () => service.checkForUpdates('http://192.168.31.49:8090'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
    });

    test('downloadAndInstallUpdate writes APK file, emits progress, and surfaces NEEDS_PERMISSION', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_apk_dl_');
      addTearDown(() => tempDir.delete(recursive: true));

      final payload = List<int>.generate(1024, (i) => i % 256);
      final mockHttp = MockClient.streaming((req, bodyStream) async {
        return http.StreamedResponse(
          Stream.fromIterable([payload.sublist(0, 512), payload.sublist(512)]),
          200,
          contentLength: payload.length,
        );
      });

      String? installedPath;
      String installResult = 'INSTALLING';
      final service = AppUpdateService(
        httpClient: mockHttp,
        filesDirProvider: () async => tempDir.path,
        apkInstaller: (path) async {
          installedPath = path;
          return installResult;
        },
      );

      final statuses = <String>[];
      await service.downloadAndInstallUpdate(
        'http://192.168.31.49:8090/download/myou-arm64.apk',
        onProgress: (_, status) => statuses.add(status),
      );

      expect(installedPath, isNotNull);
      expect(await File(installedPath!).readAsBytes(), payload);
      expect(statuses.last, contains('Opening Android update prompt'));

      installResult = 'NEEDS_PERMISSION';
      statuses.clear();
      await service.downloadAndInstallUpdate(
        'http://192.168.31.49:8090/download/myou-arm64.apk',
        onProgress: (_, status) => statuses.add(status),
      );
      expect(statuses.last, contains('Allow from this source'));
    });

    test('downloadAndInstallUpdate checks install permission upfront and cleans up .part file on error', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_apk_err_');
      addTearDown(() => tempDir.delete(recursive: true));

      bool httpCalled = false;
      bool settingsOpened = false;
      final permService = AppUpdateService(
        httpClient: MockClient((_) async {
          httpCalled = true;
          return http.Response('', 200);
        }),
        canInstallProvider: () async => false,
        openInstallSettingsFn: () async => settingsOpened = true,
      );

      final statuses = <String>[];
      await permService.downloadAndInstallUpdate(
        'http://192.168.31.49:8090/download/myou-arm64.apk',
        onProgress: (_, s) => statuses.add(s),
      );
      expect(settingsOpened, isTrue);
      expect(httpCalled, isFalse);
      expect(statuses.last, contains('Allow from this source'));

      // Streaming failure leaves no .part file behind
      final failingService = AppUpdateService(
        httpClient: MockClient.streaming((_, _) async {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([
              [1, 2, 3],
            ]).asyncMap((chunk) async {
              throw const HttpException('Dropped mid-stream');
            }),
            200,
            contentLength: 100,
          );
        }),
        filesDirProvider: () async => tempDir.path,
        canInstallProvider: () async => true,
      );

      await expectLater(
        () => failingService.downloadAndInstallUpdate(
          'http://192.168.31.49:8090/download/myou-arm64.apk',
          onProgress: (_, _) {},
        ),
        throwsA(isA<HttpException>()),
      );
      expect(tempDir.listSync(), isEmpty);
    });
  });
}
