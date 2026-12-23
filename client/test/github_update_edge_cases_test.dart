import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';

int _epoch(String isoUtc) =>
    DateTime.parse(isoUtc).toUtc().millisecondsSinceEpoch ~/ 1000;

Map<String, dynamic> _release({
  required String publishedAt,
  required String updatedAt,
  required String downloadUrl,
}) {
  return {
    'tag_name': 'v1.1.0',
    'published_at': publishedAt,
    'body': 'Notes',
    'assets': [
      {
        'name': 'myou-arm64.apk',
        'size': 51611856,
        'updated_at': updatedAt,
        'browser_download_url': downloadUrl,
      },
    ],
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ghEpoch = _epoch('2026-12-23T07:00:52Z');

  test('falls back to published_at when asset updated_at is malformed and trims downloadUrl', () async {
    final mockHttp = MockClient((req) async {
      if (req.url.host == 'api.github.com') {
        return http.Response(
          jsonEncode(_release(
            publishedAt: '2026-12-23T07:00:52Z',
            updatedAt: 'not-a-date',
            downloadUrl:
                '  https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk  ',
          )),
          200,
        );
      }
      return http.Response('offline', 503);
    });

    final service = AppUpdateService(
      httpClient: mockHttp,
      versionDetailsProvider: () async => AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: (ghEpoch - 7200).toString(),
        formattedBuildTime: '',
      ),
      deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
    );

    final info = await service.checkForUpdates('http://192.168.31.49:8090');
    expect(info.source, 'GitHub Releases');
    expect(info.latestBuildNumber, ghEpoch.toString());
    expect(
      info.downloadUrl,
      'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
    );
  });

  test('rejects GitHub APK URLs with custom port or userinfo', () async {
    final invalidUrls = [
      'https://github.com:8443/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
      'https://user:pass@github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
    ];

    for (final badUrl in invalidUrls) {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode(_release(
              publishedAt: '2026-12-23T07:00:52Z',
              updatedAt: '2026-12-23T07:00:48Z',
              downloadUrl: badUrl,
            )),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'version': '1.1.0+${ghEpoch + 1000}',
            'version_name': '1.1.0',
            'build_number': '${ghEpoch + 1000}',
            'apk_name': 'myou-arm64.apk',
            'size_bytes': 51000000,
            'download_url': 'http://192.168.31.49:8090/download/myou-arm64.apk',
          }),
          200,
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: (ghEpoch - 1000).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'Stream Server', reason: 'badUrl=$badUrl');
    }
  });
}
