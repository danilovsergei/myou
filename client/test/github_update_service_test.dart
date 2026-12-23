import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/update_screen.dart';

Map<String, dynamic> _githubReleasePayload({
  String tagName = 'v1.1.0',
  String publishedAt = '2026-12-23T07:00:52Z',
  String body = 'Release notes for 1.1.0',
  List<Map<String, dynamic>>? assets,
}) {
  return {
    'tag_name': tagName,
    'published_at': publishedAt,
    'body': body,
    'assets': assets ??
        [
          {
            'name': 'myou-arm64.apk',
            'size': 51611856,
            'updated_at': '2026-12-23T07:00:48Z',
            'browser_download_url':
                'https://github.com/danilovsergei/myou/releases/download/$tagName/myou-arm64.apk',
          },
          {
            'name': 'myou-tv.apk',
            'size': 135162595,
            'updated_at': '2026-12-23T07:00:51Z',
            'browser_download_url':
                'https://github.com/danilovsergei/myou/releases/download/$tagName/myou-tv.apk',
          },
        ],
  };
}

Map<String, dynamic> _proxyPayload({
  String versionName = '1.1.0',
  required int buildNumber,
  String apkName = 'myou-arm64.apk',
  String? downloadUrl,
  String? gitCommit,
}) {
  return {
    'version': '$versionName+$buildNumber',
    'version_name': versionName,
    'build_number': buildNumber.toString(),
    'git_commit': ?gitCommit,
    'apk_name': apkName,
    'size_bytes': 51000000,
    'download_url': downloadUrl ?? 'http://192.168.31.49:8090/download/$apkName',
    'notes': 'Stream server build',
  };
}

int _epoch(String isoUtc) =>
    DateTime.parse(isoUtc).toUtc().millisecondsSinceEpoch ~/ 1000;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final ghEpoch = _epoch('2026-12-23T07:00:48Z');

  group('GitHub asset selection', () {
    test('selects myou-arm64.apk for arm64-v8a phone and sends GitHub headers', () async {
      final requests = <http.Request>[];
      final mockHttp = MockClient((req) async {
        requests.add(req);
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response('offline', 503);
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: (ghEpoch - 7200).toString(),
          formattedBuildTime: 'Dec 23, 05:00',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');

      expect(requests.first.url.toString(), AppUpdateService.defaultGithubLatestReleaseUrl);
      expect(requests.first.headers['User-Agent'], 'myou-client');
      expect(requests.first.headers['Accept'], 'application/vnd.github+json');
      expect(info.source, 'GitHub Releases');
      expect(info.versionName, '1.1.0');
      expect(info.apkName, 'myou-arm64.apk');
      expect(info.hasUpdate, isTrue);
      expect(
        info.downloadUrl,
        'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
      );
      expect(info.notes, 'Release notes for 1.1.0');
    });

    test('selects myou-tv.apk when isTv is true', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response('offline', 503);
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: (ghEpoch - 7200).toString(),
          formattedBuildTime: 'Dec 23, 05:00',
        ),
        deviceTargetProvider: () async => const {'isTv': true, 'abi': 'armeabi-v7a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.apkName, 'myou-tv.apk');
      expect(info.hasUpdate, isTrue);
    });

    test('falls back to myou-universal.apk for armeabi-v7a phone', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode(_githubReleasePayload(
              assets: [
                {
                  'name': 'myou-arm64.apk',
                  'size': 51611856,
                  'updated_at': '2026-12-23T07:00:48Z',
                  'browser_download_url':
                      'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
                },
                {
                  'name': 'myou-universal.apk',
                  'size': 90000000,
                  'updated_at': '2026-12-23T07:00:50Z',
                  'browser_download_url':
                      'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-universal.apk',
                },
              ],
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
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'armeabi-v7a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.apkName, 'myou-universal.apk');
      expect(info.hasUpdate, isTrue);
    });

    test('skips incompatible myou-arm64.apk for x86_64 and falls back to proxy', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response(
          jsonEncode(_proxyPayload(buildNumber: ghEpoch + 1000, apkName: 'myou-x64.apk')),
          200,
        );
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: (ghEpoch - 7200).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'x86_64'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'Stream Server');
      expect(info.apkName, 'myou-x64.apk');
      expect(info.hasUpdate, isTrue);
    });
  });

  group('Source precedence and skew handling', () {
    test('returns GitHub Releases when GitHub is newer than current and proxy is older', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response(
          jsonEncode(_proxyPayload(versionName: '1.0.0', buildNumber: ghEpoch - 3600)),
          200,
        );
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
      expect(info.hasUpdate, isTrue);
    });

    test('returns Stream Server when proxy build is more than 300s newer than GitHub', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response(
          jsonEncode(_proxyPayload(
            versionName: '1.1.0',
            buildNumber: ghEpoch + 600,
            gitCommit: 'abc1234',
          )),
          200,
        );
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
      expect(info.source, 'Stream Server');
      expect(info.hasUpdate, isTrue);
      expect(info.latestCommit, 'abc1234');
    });

    test('prefers GitHub Releases on tie or within 300s skew window', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response(
          jsonEncode(_proxyPayload(versionName: '1.1.0', buildNumber: ghEpoch + 250)),
          200,
        );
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
      expect(info.hasUpdate, isTrue);
    });

    test('reports hasUpdate=false for same semver within 3600s skew window', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response('offline', 503);
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.1.0',
          buildNumber: (ghEpoch - 90).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isFalse);
    });

    test('3600s boundary: exact 3600s skew is up to date, 3601s is an update', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response('offline', 503);
      });

      final atBoundary = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.1.0',
          buildNumber: (ghEpoch - 3600).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );
      expect((await atBoundary.checkForUpdates('http://192.168.31.49:8090')).hasUpdate, isFalse);

      final pastBoundary = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.1.0',
          buildNumber: (ghEpoch - 3601).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );
      expect((await pastBoundary.checkForUpdates('http://192.168.31.49:8090')).hasUpdate, isTrue);
    });

    test('runs GitHub and proxy checks concurrently without serial stall', () async {
      var proxyStartedBeforeGithubFinished = false;
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          await Future<void>.delayed(const Duration(milliseconds: 120));
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        proxyStartedBeforeGithubFinished = true;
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
      expect(proxyStartedBeforeGithubFinished, isTrue);
      expect(info.source, 'GitHub Releases');
    });

    test('does not downgrade newer local dev build to older GitHub release', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        return http.Response('offline', 503);
      });

      final service = AppUpdateService(
        httpClient: mockHttp,
        versionDetailsProvider: () async => AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: (ghEpoch + 86400).toString(),
          formattedBuildTime: '',
        ),
        deviceTargetProvider: () async => const {'isTv': false, 'abi': 'arm64-v8a'},
      );

      final info = await service.checkForUpdates('http://192.168.31.49:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isFalse);
    });
  });

  group('Fallbacks and URL validation', () {
    test('falls back to local proxy when GitHub returns 403, 500, or SocketException', () async {
      for (final mode in ['403', '500', 'socket']) {
        final mockHttp = MockClient((req) async {
          if (req.url.host == 'api.github.com') {
            if (mode == '403') return http.Response('rate limited', 403);
            if (mode == '500') return http.Response('server error', 500);
            throw const SocketException('No route to host');
          }
          return http.Response(
            jsonEncode(_proxyPayload(buildNumber: ghEpoch + 1000)),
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
        expect(info.source, 'Stream Server', reason: 'mode=$mode');
        expect(info.hasUpdate, isTrue, reason: 'mode=$mode');
      }
    });

    test('returns GitHub update when local proxy throws SocketException', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(jsonEncode(_githubReleasePayload()), 200);
        }
        throw const SocketException('Connection refused');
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
      expect(info.hasUpdate, isTrue);
    });

    test('rejects non-GitHub or non-APK download URLs from GitHub payload', () async {
      final invalidUrls = [
        'https://evil.example.com/myou-arm64.apk',
        'http://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
        'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.exe',
      ];

      for (final badUrl in invalidUrls) {
        final mockHttp = MockClient((req) async {
          if (req.url.host == 'api.github.com') {
            return http.Response(
              jsonEncode(_githubReleasePayload(
                assets: [
                  {
                    'name': 'myou-arm64.apk',
                    'size': 51611856,
                    'updated_at': '2026-12-23T07:00:48Z',
                    'browser_download_url': badUrl,
                  },
                ],
              )),
              200,
            );
          }
          return http.Response(
            jsonEncode(_proxyPayload(buildNumber: ghEpoch + 1000)),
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

    test('accepts objects.githubusercontent.com HTTPS APK URL', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode(_githubReleasePayload(
              assets: [
                {
                  'name': 'myou-arm64.apk',
                  'size': 51611856,
                  'updated_at': '2026-12-23T07:00:48Z',
                  'browser_download_url':
                      'https://objects.githubusercontent.com/github-production-release-asset/myou-arm64.apk',
                },
              ],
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
      expect(info.hasUpdate, isTrue);
    });

    test('returns null on unparseable GitHub timestamp and throws proxy error when both fail', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode(_githubReleasePayload(
              publishedAt: '',
              assets: [
                {
                  'name': 'myou-arm64.apk',
                  'size': 51611856,
                  'updated_at': '',
                  'browser_download_url':
                      'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
                },
              ],
            )),
            200,
          );
        }
        return http.Response(jsonEncode({'error': 'No APK builds found'}), 404);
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

      expect(
        () => service.checkForUpdates('http://192.168.31.49:8090'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
    });

    test('falls back to published_at when asset updated_at is empty', () async {
      final mockHttp = MockClient((req) async {
        if (req.url.host == 'api.github.com') {
          return http.Response(
            jsonEncode(_githubReleasePayload(
              publishedAt: '2026-12-23T07:00:52Z',
              assets: [
                {
                  'name': 'myou-arm64.apk',
                  'size': 51611856,
                  'updated_at': '',
                  'browser_download_url':
                      'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
                },
              ],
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
      expect(info.latestBuildNumber, _epoch('2026-12-23T07:00:52Z').toString());
    });
  });

  group('UpdateScreen source display', () {
    testWidgets('displays update source label for GitHub Releases and Stream Server', (tester) async {
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      const current = AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: '1797574000',
        formattedBuildTime: 'Dec 17, 22:45',
      );
      final service = AppUpdateService(
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      for (final source in ['GitHub Releases', 'Stream Server']) {
        final info = AppUpdateInfo(
          currentDetails: current,
          latestVersionDisplay: 'v1.1.0 (Built Dec 23, 07:00)',
          latestBuildNumber: '1798009248',
          apkName: 'myou-arm64.apk',
          sizeBytes: 51 * 1024 * 1024,
          hasUpdate: true,
          downloadUrl: 'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
          source: source,
          versionName: '1.1.0',
        );

        await tester.pumpWidget(
          MaterialApp(
            home: UpdateScreen(
              key: ValueKey(source),
              proxyClient: proxy,
              updateService: service,
              initialUpdateInfo: info,
              isTv: false,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Latest Version ($source)'), findsOneWidget);
      }
    });

    testWidgets('shows both sources while checking', (tester) async {
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      final service = _DelayedUpdateService();

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(
            proxyClient: proxy,
            updateService: service,
            isTv: false,
          ),
        ),
      );
      await tester.pump();

      expect(
        find.text('Checking GitHub Releases and http://192.168.31.49:8090...'),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 50));
    });
  });
}

class _DelayedUpdateService extends AppUpdateService {
  _DelayedUpdateService() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<AppUpdateInfo> checkForUpdates(String baseUrl) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return const AppUpdateInfo(
      currentDetails: AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: '1797574000',
        formattedBuildTime: 'Dec 17, 22:45',
      ),
      latestVersionDisplay: 'v1.1.0',
      latestBuildNumber: '1798009248',
      apkName: 'myou-arm64.apk',
      sizeBytes: 51 * 1024 * 1024,
      hasUpdate: false,
      downloadUrl: 'https://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
      source: AppUpdateService.sourceGithub,
      versionName: '1.1.0',
    );
  }
}
