import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';

import 'test_helpers/fake_app_update_service.dart';

void main() {
  group('AppUpdateService security validation', () {
    test(
      'downloadAndInstallUpdate rejects percent-encoded traversal and origin mismatch',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_ota_sec_');
        addTearDown(() => tempDir.delete(recursive: true));
        final bridge = FakeUpdatePlatformBridge(filesDir: tempDir.path);
        var requests = 0;
        final client = MockClient.streaming((_, _) async {
          requests++;
          return http.StreamedResponse(Stream.value([1]), 200, contentLength: 1);
        });
        addTearDown(client.close);
        final service = AppUpdateService(httpClient: client, platformBridge: bridge);

        await expectLater(
          () => service.downloadAndInstallUpdate(
            'http://127.0.0.1:8090/download/%2e%2e/app.apk',
            proxyBaseUrl: 'http://127.0.0.1:8090',
            onProgress: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
        await expectLater(
          () => service.downloadAndInstallUpdate(
            'http://evil.example:8090/download/app.apk',
            proxyBaseUrl: 'http://127.0.0.1:8090',
            onProgress: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
        expect(requests, 0);
      },
    );

    test(
      'downloadAndInstallUpdate rejects invalid or null-proxy URL before opening install settings',
      () async {
        var settingsOpened = false;
        final bridge = FakeUpdatePlatformBridge(
          canInstall: false,
          onOpenInstallSettings: () => settingsOpened = true,
        );
        final client = MockClient.streaming(
          (_, _) async => http.StreamedResponse(Stream.value([1]), 200, contentLength: 1),
        );
        addTearDown(client.close);
        final service = AppUpdateService(httpClient: client, platformBridge: bridge);

        await expectLater(
          () => service.downloadAndInstallUpdate(
            'http://evil.example/download/app.apk',
            onProgress: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
        expect(settingsOpened, isFalse);
      },
    );

    test('downloadAndInstallUpdate rejects nested proxy download paths', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_ota_sec_nest_');
      addTearDown(() => tempDir.delete(recursive: true));
      final bridge = FakeUpdatePlatformBridge(filesDir: tempDir.path);
      var requests = 0;
      final client = MockClient.streaming((_, _) async {
        requests++;
        return http.StreamedResponse(Stream.value([1]), 200, contentLength: 1);
      });
      addTearDown(client.close);
      final service = AppUpdateService(httpClient: client, platformBridge: bridge);

      await expectLater(
        () => service.downloadAndInstallUpdate(
          'http://127.0.0.1:8090/download/a/b.apk',
          proxyBaseUrl: 'http://127.0.0.1:8090',
          onProgress: (_, _) {},
        ),
        throwsA(isA<FormatException>()),
      );
      expect(requests, 0);
    });

    test('checkForUpdates accepts release-assets.githubusercontent.com:443 APK URL', () async {
      final client = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            '{"tag_name":"v2.0.0","published_at":"2026-12-24T00:00:00Z","assets":[{"name":"myou-arm64.apk","size":10,"browser_download_url":"https://release-assets.githubusercontent.com:443/gh/myou-arm64.apk"}]}',
            200,
          );
        }
        return http.Response('{"error":"unavailable"}', 503);
      });
      addTearDown(client.close);
      final service = AppUpdateService(
        httpClient: client,
        platformBridge: FakeUpdatePlatformBridge(),
      );

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(
        info.downloadUrl,
        'https://release-assets.githubusercontent.com:443/gh/myou-arm64.apk',
      );
    });

    test('downloadAndInstallUpdate rejects APK exceeding 250 MB Content-Length', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_ota_sec_size_');
      addTearDown(() => tempDir.delete(recursive: true));
      final bridge = FakeUpdatePlatformBridge(filesDir: tempDir.path);
      final client = MockClient.streaming(
        (_, _) async =>
            http.StreamedResponse(Stream.value([1]), 200, contentLength: 251 * 1024 * 1024),
      );
      addTearDown(client.close);
      final service = AppUpdateService(httpClient: client, platformBridge: bridge);

      await expectLater(
        () => service.downloadAndInstallUpdate(
          'http://127.0.0.1:8090/download/big.apk',
          proxyBaseUrl: 'http://127.0.0.1:8090',
          onProgress: (_, _) {},
        ),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('250 MB'))),
      );
      expect(Directory('${tempDir.path}/updates').existsSync(), isFalse);
    });
  });
}
