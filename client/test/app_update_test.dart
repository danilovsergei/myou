import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';

import 'test_helpers/fake_app_update_service.dart';

const _ghBaseUrl = 'https://github.com/danilovsergei/myou/releases/download';
final _ghEpoch = _epoch('2026-12-23T07:00:48Z');

int _epoch(String isoUtc) => DateTime.parse(isoUtc).toUtc().millisecondsSinceEpoch ~/ 1000;

Map<String, dynamic> _asset(
  String name, {
  int size = 51611856,
  String updatedAt = '2026-12-23T07:00:48Z',
  String? url,
}) => {
  'name': name,
  'size': size,
  'updated_at': updatedAt,
  'browser_download_url': url ?? '$_ghBaseUrl/v1.1.0/$name',
};

Map<String, dynamic> _githubReleasePayload({
  String tagName = 'v1.1.0',
  String publishedAt = '2026-12-23T07:00:52Z',
  String body = 'Release notes for 1.1.0',
  List<Map<String, dynamic>>? assets,
}) => {
  'tag_name': tagName,
  'published_at': publishedAt,
  'body': body,
  'assets':
      assets ??
      [
        _asset('myou-arm64.apk', url: '$_ghBaseUrl/$tagName/myou-arm64.apk'),
        _asset(
          'myou-tv.apk',
          size: 135162595,
          updatedAt: '2026-12-23T07:00:51Z',
          url: '$_ghBaseUrl/$tagName/myou-tv.apk',
        ),
      ],
};

Map<String, dynamic> _proxyPayload({
  String versionName = '1.1.0',
  required int buildNumber,
  String apkName = 'myou-arm64.apk',
  String? gitCommit,
}) => {
  'version': '$versionName+$buildNumber',
  'version_name': versionName,
  'build_number': buildNumber.toString(),
  'git_commit': ?gitCommit,
  'apk_name': apkName,
  'size_bytes': 51000000,
  'download_url': 'http://127.0.0.1:8090/download/$apkName',
  'notes': 'Stream server build',
};

AppUpdateService _makeService(
  http.Client client, {
  String versionName = '1.0.0',
  int? buildNumber,
  String? gitCommit,
  String formattedBuildTime = '',
  bool isTv = false,
  String abi = 'arm64-v8a',
}) => AppUpdateService(
  httpClient: client,
  platformBridge: FakeUpdatePlatformBridge(
    versionDetails: AppVersionDetails(
      versionName: versionName,
      buildNumber: (buildNumber ?? (_ghEpoch - 7200)).toString(),
      gitCommit: gitCommit,
      formattedBuildTime: formattedBuildTime,
    ),
    deviceTarget: {'isTv': isTv, 'abi': abi},
  ),
);

MockClient _githubAndProxy({
  Map<String, dynamic>? githubPayload,
  int githubStatus = 200,
  Exception? githubError,
  Map<String, dynamic>? proxyPayload,
  int proxyStatus = 503,
  Exception? proxyError,
  void Function(http.Request req)? onRequest,
}) => MockClient((req) async {
  onRequest?.call(req);
  if (req.url.host == 'api.github.com') {
    if (githubError != null) throw githubError;
    if (githubStatus != 200) return http.Response('github error', githubStatus);
    return http.Response(jsonEncode(githubPayload ?? _githubReleasePayload()), 200);
  }
  if (proxyError != null) throw proxyError;
  if (proxyPayload != null) return http.Response(jsonEncode(proxyPayload), 200);
  return http.Response('offline', proxyStatus);
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppUpdateService', () {
    test('checkForUpdates passes target and abi and marks newer build as update', () async {
      Uri? requestedUri;
      final service = _makeService(
        MockClient((req) async {
          requestedUri = req.url;
          return http.Response(
            jsonEncode(
              _proxyPayload(versionName: '1.0.0', buildNumber: 1797575000, gitCommit: 'abc9999'),
            ),
            200,
          );
        }),
        buildNumber: 1797574000,
        gitCommit: '27f0ca8',
        formattedBuildTime: 'Dec 17, 22:45',
      );

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(requestedUri?.path, '/api/updates/latest');
      expect(requestedUri?.queryParameters['target'], 'phone');
      expect(requestedUri?.queryParameters['abi'], 'arm64-v8a');
      expect(info.hasUpdate, isTrue);
      expect(info.latestBuildNumber, '1797575000');
      expect(info.latestCommit, 'abc9999');
      expect(info.downloadUrl, 'http://127.0.0.1:8090/download/myou-arm64.apk');
    });

    test('checkForUpdates passes target=tv and sets hasUpdate=false when same build', () async {
      Uri? requestedUri;
      final service = _makeService(
        MockClient((req) async {
          requestedUri = req.url;
          return http.Response(
            jsonEncode(
              _proxyPayload(versionName: '1.0.0', buildNumber: 1797575000, apkName: 'myou-tv.apk'),
            ),
            200,
          );
        }),
        buildNumber: 1797575000,
        isTv: true,
        abi: 'armeabi-v7a',
      );

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(requestedUri?.queryParameters['target'], 'tv');
      expect(requestedUri?.queryParameters['abi'], 'armeabi-v7a');
      expect(info.hasUpdate, isFalse);
    });

    test('checkForUpdates throws ProxyHttpException on non-200 error response', () async {
      final service = _makeService(
        MockClient((_) async => http.Response(jsonEncode({'error': 'No APK builds found'}), 404)),
        buildNumber: 1,
      );

      await expectLater(
        () => service.checkForUpdates('http://127.0.0.1:8090'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
    });

    test(
      'downloadAndInstallUpdate writes APK file, emits progress, and surfaces NEEDS_PERMISSION',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_apk_dl_');
        addTearDown(() => tempDir.delete(recursive: true));

        final payload = List<int>.generate(1024, (i) => i % 256);
        final mockHttp = MockClient.streaming((_, _) async {
          return http.StreamedResponse(
            Stream.fromIterable([payload.sublist(0, 512), payload.sublist(512)]),
            200,
            contentLength: payload.length,
          );
        });

        String? installedPath;
        var installResult = 'INSTALLING';
        final service = AppUpdateService(
          httpClient: mockHttp,
          platformBridge: FakeUpdatePlatformBridge(
            filesDir: tempDir.path,
            onInstallApk: (path) async {
              installedPath = path;
              return installResult;
            },
          ),
        );

        final statuses = <String>[];
        await service.downloadAndInstallUpdate(
          'http://127.0.0.1:8090/download/myou-arm64.apk',
          proxyBaseUrl: 'http://127.0.0.1:8090',
          onProgress: (_, status) => statuses.add(status),
        );

        expect(installedPath, isNotNull);
        expect(await File(installedPath!).readAsBytes(), payload);
        expect(statuses.last, contains('Opening Android update prompt'));

        installResult = 'NEEDS_PERMISSION';
        statuses.clear();
        await service.downloadAndInstallUpdate(
          'http://127.0.0.1:8090/download/myou-arm64.apk',
          proxyBaseUrl: 'http://127.0.0.1:8090',
          onProgress: (_, status) => statuses.add(status),
        );
        expect(statuses.last, contains('Allow from this source'));
      },
    );

    test('downloadAndInstallUpdate checks install permission upfront', () async {
      var httpCalled = false;
      var settingsOpened = false;
      final service = AppUpdateService(
        httpClient: MockClient((_) async {
          httpCalled = true;
          return http.Response('', 200);
        }),
        platformBridge: FakeUpdatePlatformBridge(
          canInstall: false,
          onOpenInstallSettings: () => settingsOpened = true,
        ),
      );

      final statuses = <String>[];
      await service.downloadAndInstallUpdate(
        'http://127.0.0.1:8090/download/myou-arm64.apk',
        proxyBaseUrl: 'http://127.0.0.1:8090',
        onProgress: (_, s) => statuses.add(s),
      );
      expect(settingsOpened, isTrue);
      expect(httpCalled, isFalse);
      expect(statuses.last, contains('Allow from this source'));
    });

    test('downloadAndInstallUpdate cleans up .part file on stream failure', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_apk_err_');
      addTearDown(() => tempDir.delete(recursive: true));

      final service = AppUpdateService(
        httpClient: MockClient.streaming((_, _) async {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable([
              [1, 2, 3],
            ]).asyncMap((_) async => throw const HttpException('Dropped mid-stream')),
            200,
            contentLength: 100,
          );
        }),
        platformBridge: FakeUpdatePlatformBridge(filesDir: tempDir.path),
      );

      await expectLater(
        () => service.downloadAndInstallUpdate(
          'http://127.0.0.1:8090/download/myou-arm64.apk',
          proxyBaseUrl: 'http://127.0.0.1:8090',
          onProgress: (_, _) {},
        ),
        throwsA(isA<HttpException>()),
      );
      final updatesDir = Directory('${tempDir.path}/updates');
      expect(updatesDir.listSync(), isEmpty);
    });
  });

  group('GitHub release updates', () {
    test('selects myou-arm64.apk for arm64-v8a phone and sends GitHub headers', () async {
      final requests = <http.Request>[];
      final service = _makeService(_githubAndProxy(onRequest: requests.add));

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(requests.first.url.toString(), AppUpdateService.defaultGithubLatestReleaseUrl);
      expect(requests.first.headers['User-Agent'], 'myou-client');
      expect(requests.first.headers['Accept'], 'application/vnd.github+json');
      expect(info.source, 'GitHub Releases');
      expect(info.versionName, '1.1.0');
      expect(info.apkName, 'myou-arm64.apk');
      expect(info.hasUpdate, isTrue);
      expect(info.downloadUrl, '$_ghBaseUrl/v1.1.0/myou-arm64.apk');
      expect(info.notes, 'Release notes for 1.1.0');
    });

    test('selects myou-tv.apk when isTv is true', () async {
      final service = _makeService(_githubAndProxy(), isTv: true, abi: 'armeabi-v7a');
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.apkName, 'myou-tv.apk');
      expect(info.hasUpdate, isTrue);
    });

    test('falls back to myou-universal.apk for armeabi-v7a phone', () async {
      final service = _makeService(
        _githubAndProxy(
          githubPayload: _githubReleasePayload(
            assets: [
              _asset('myou-arm64.apk'),
              _asset('myou-universal.apk', size: 90000000, updatedAt: '2026-12-23T07:00:50Z'),
            ],
          ),
        ),
        abi: 'armeabi-v7a',
      );

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.apkName, 'myou-universal.apk');
      expect(info.hasUpdate, isTrue);
    });

    test('skips incompatible myou-arm64.apk for x86_64 and falls back to proxy', () async {
      final service = _makeService(
        _githubAndProxy(
          proxyPayload: _proxyPayload(buildNumber: _ghEpoch + 1000, apkName: 'myou-x64.apk'),
        ),
        abi: 'x86_64',
      );

      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'Stream Server');
      expect(info.apkName, 'myou-x64.apk');
      expect(info.hasUpdate, isTrue);
    });

    test('returns GitHub Releases when newer than current and proxy is older', () async {
      final service = _makeService(
        _githubAndProxy(
          proxyPayload: _proxyPayload(versionName: '1.0.0', buildNumber: _ghEpoch - 3600),
        ),
      );
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isTrue);
    });

    test('returns Stream Server when proxy build is >300s newer than GitHub', () async {
      final service = _makeService(
        _githubAndProxy(
          proxyPayload: _proxyPayload(buildNumber: _ghEpoch + 600, gitCommit: 'abc1234'),
        ),
      );
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'Stream Server');
      expect(info.hasUpdate, isTrue);
      expect(info.latestCommit, 'abc1234');
    });

    test('prefers GitHub Releases on tie or within 300s skew window', () async {
      final service = _makeService(
        _githubAndProxy(proxyPayload: _proxyPayload(buildNumber: _ghEpoch + 250)),
      );
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isTrue);
    });

    test('respects 3600s same-semver skew boundary', () async {
      final client = _githubAndProxy();
      final within = _makeService(client, versionName: '1.1.0', buildNumber: _ghEpoch - 90);
      expect((await within.checkForUpdates('http://127.0.0.1:8090')).hasUpdate, isFalse);

      final atBoundary = _makeService(client, versionName: '1.1.0', buildNumber: _ghEpoch - 3600);
      expect((await atBoundary.checkForUpdates('http://127.0.0.1:8090')).hasUpdate, isFalse);

      final pastBoundary = _makeService(client, versionName: '1.1.0', buildNumber: _ghEpoch - 3601);
      expect((await pastBoundary.checkForUpdates('http://127.0.0.1:8090')).hasUpdate, isTrue);
    });

    test('runs GitHub and proxy checks concurrently without serial stall', () async {
      final githubGate = Completer<http.Response>();
      final proxyStarted = Completer<void>();
      addTearDown(() {
        if (!githubGate.isCompleted) githubGate.complete(http.Response('{}', 503));
      });
      final client = MockClient((req) async {
        if (req.url.host == 'api.github.com') return githubGate.future;
        if (!proxyStarted.isCompleted) proxyStarted.complete();
        return http.Response('offline', 503);
      });
      addTearDown(client.close);

      final pending = _makeService(client).checkForUpdates('http://127.0.0.1:8090');
      await proxyStarted.future;
      githubGate.complete(http.Response(jsonEncode(_githubReleasePayload()), 200));

      final info = await pending;
      expect(info.source, 'GitHub Releases');
    });

    test('does not downgrade newer local dev build to older GitHub release', () async {
      final service = _makeService(_githubAndProxy(), buildNumber: _ghEpoch + 86400);
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isFalse);
    });

    test('falls back to proxy when GitHub fails with 403, 500, or SocketException', () async {
      for (final mode in ['403', '500', 'socket']) {
        final service = _makeService(
          _githubAndProxy(
            githubStatus: mode == '403' ? 403 : (mode == '500' ? 500 : 200),
            githubError: mode == 'socket' ? const SocketException('No route to host') : null,
            proxyPayload: _proxyPayload(buildNumber: _ghEpoch + 1000),
          ),
          buildNumber: _ghEpoch - 1000,
        );

        final info = await service.checkForUpdates('http://127.0.0.1:8090');
        expect(info.source, 'Stream Server', reason: 'mode=$mode');
        expect(info.hasUpdate, isTrue, reason: 'mode=$mode');
      }
    });

    test('returns GitHub update when local proxy throws SocketException', () async {
      final service = _makeService(
        _githubAndProxy(proxyError: const SocketException('Connection refused')),
      );
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isTrue);
    });

    test('rejects untrusted, non-HTTPS, non-APK, custom-port, or userinfo GitHub URLs', () async {
      final invalidUrls = [
        'https://evil.example.com/myou-arm64.apk',
        'http://github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
        '$_ghBaseUrl/v1.1.0/myou-arm64.exe',
        'https://github.com:8443/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
        'https://user:pass@github.com/danilovsergei/myou/releases/download/v1.1.0/myou-arm64.apk',
      ];
      for (final badUrl in invalidUrls) {
        final service = _makeService(
          _githubAndProxy(
            githubPayload: _githubReleasePayload(assets: [_asset('myou-arm64.apk', url: badUrl)]),
            proxyPayload: _proxyPayload(buildNumber: _ghEpoch + 1000),
          ),
          buildNumber: _ghEpoch - 1000,
        );
        final info = await service.checkForUpdates('http://127.0.0.1:8090');
        expect(info.source, 'Stream Server', reason: 'badUrl=$badUrl');
      }
    });

    test('accepts objects.githubusercontent.com HTTPS APK URL', () async {
      final service = _makeService(
        _githubAndProxy(
          githubPayload: _githubReleasePayload(
            assets: [
              _asset(
                'myou-arm64.apk',
                url:
                    'https://objects.githubusercontent.com/github-production-release-asset/myou-arm64.apk',
              ),
            ],
          ),
        ),
      );
      final info = await service.checkForUpdates('http://127.0.0.1:8090');
      expect(info.source, 'GitHub Releases');
      expect(info.hasUpdate, isTrue);
    });

    test(
      'falls back to published_at when asset updated_at is empty or malformed and trims URL',
      () async {
        final publishedEpoch = _epoch('2026-12-23T07:00:52Z');
        for (final badUpdatedAt in ['', 'not-a-date']) {
          final service = _makeService(
            _githubAndProxy(
              githubPayload: _githubReleasePayload(
                publishedAt: '2026-12-23T07:00:52Z',
                assets: [
                  _asset(
                    'myou-arm64.apk',
                    updatedAt: badUpdatedAt,
                    url: '  $_ghBaseUrl/v1.1.0/myou-arm64.apk  ',
                  ),
                ],
              ),
            ),
            buildNumber: publishedEpoch - 7200,
          );
          final info = await service.checkForUpdates('http://127.0.0.1:8090');
          expect(info.source, 'GitHub Releases');
          expect(info.latestBuildNumber, publishedEpoch.toString());
          expect(info.downloadUrl, '$_ghBaseUrl/v1.1.0/myou-arm64.apk');
        }
      },
    );

    test('returns proxy error when GitHub timestamp is unparseable and proxy fails', () async {
      final service = _makeService(
        MockClient((req) async {
          if (req.url.host == 'api.github.com') {
            return http.Response(
              jsonEncode(
                _githubReleasePayload(
                  publishedAt: '',
                  assets: [_asset('myou-arm64.apk', updatedAt: '')],
                ),
              ),
              200,
            );
          }
          return http.Response(jsonEncode({'error': 'No APK builds found'}), 404);
        }),
      );

      await expectLater(
        () => service.checkForUpdates('http://127.0.0.1:8090'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
    });

    test(
      'downloadAndInstallUpdate times out stalled body, cancels stream, and deletes .part file',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_apk_stall_');
        addTearDown(() => tempDir.delete(recursive: true));

        var streamCancelled = false;
        final stalledStream = StreamController<List<int>>(
          onCancel: () {
            streamCancelled = true;
          },
        );
        addTearDown(stalledStream.close);

        final client = MockClient.streaming((req, body) async {
          stalledStream.add([1, 2, 3, 4]);
          return http.StreamedResponse(stalledStream.stream, 200, contentLength: 1024);
        });
        addTearDown(client.close);

        final service = AppUpdateService(
          httpClient: client,
          platformBridge: FakeUpdatePlatformBridge(filesDir: tempDir.path),
          downloadReadTimeout: const Duration(milliseconds: 50),
        );

        await expectLater(
          service.downloadAndInstallUpdate(
            'http://127.0.0.1:8090/download/myou-arm64.apk',
            proxyBaseUrl: 'http://127.0.0.1:8090',
            targetApkName: 'myou-arm64.apk',
            onProgress: (_, _) {},
          ),
          throwsA(isA<TimeoutException>()),
        );

        expect(streamCancelled, isTrue);
        expect(File('${tempDir.path}/updates/myou-arm64.apk.part').existsSync(), isFalse);
      },
    );

    test('rejects cross-origin or invalid-path proxy download_url', () async {
      const current = AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: '1797574000',
        formattedBuildTime: '',
      );
      final service = AppUpdateService(
        httpClient: MockClient((_) async => http.Response('{}', 503)),
        platformBridge: FakeUpdatePlatformBridge(),
      );

      expect(
        () => service.parseUpdateResponse(
          {
            'version_name': '1.0.1',
            'build_number': '1797575000',
            'download_url': 'http://evil.example/download/myou-arm64.apk',
          },
          current,
          proxyBaseUrl: 'http://127.0.0.1:8090',
        ),
        throwsA(isA<FormatException>()),
      );
      expect(
        () => service.parseUpdateResponse(
          {
            'version_name': '1.0.1',
            'build_number': '1797575000',
            'download_url': 'http://127.0.0.1:8090/api/other.apk',
          },
          current,
          proxyBaseUrl: 'http://127.0.0.1:8090',
        ),
        throwsA(isA<FormatException>()),
      );
    });

    test(
      'downloadAndInstallUpdate rejects truncated APK body and leaves target untouched',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_apk_trunc_');
        addTearDown(() => tempDir.delete(recursive: true));
        var installCalled = false;
        final bridge = FakeUpdatePlatformBridge(
          filesDir: tempDir.path,
          onInstallApk: (_) async {
            installCalled = true;
            return 'INSTALLING';
          },
        );
        final client = MockClient.streaming((req, body) async {
          return http.StreamedResponse(Stream.value([1, 2, 3, 4]), 200, contentLength: 100);
        });
        addTearDown(client.close);

        final service = AppUpdateService(httpClient: client, platformBridge: bridge);
        await expectLater(
          service.downloadAndInstallUpdate(
            'http://127.0.0.1:8090/download/myou-arm64.apk',
            proxyBaseUrl: 'http://127.0.0.1:8090',
            targetApkName: 'myou-arm64.apk',
            onProgress: (_, _) {},
          ),
          throwsA(isA<HttpException>().having((e) => e.message, 'message', contains('Incomplete'))),
        );
        expect(installCalled, isFalse);
        expect(File('${tempDir.path}/updates/myou-arm64.apk.part').existsSync(), isFalse);
        expect(File('${tempDir.path}/updates/myou-arm64.apk').existsSync(), isFalse);
      },
    );

    test(
      'downloadAndInstallUpdate follows allowed GitHub redirect and blocks disallowed redirect',
      () async {
        final tempDir = await Directory.systemTemp.createTemp('myou_apk_redir_');
        addTearDown(() => tempDir.delete(recursive: true));
        var installed = '';
        final bridge = FakeUpdatePlatformBridge(
          filesDir: tempDir.path,
          onInstallApk: (path) async {
            installed = path;
            return 'INSTALLING';
          },
        );
        final okClient = MockClient.streaming((req, body) async {
          if (req.url.host == 'github.com') {
            return http.StreamedResponse(
              const Stream.empty(),
              302,
              headers: {'location': 'https://objects.githubusercontent.com/myou/myou-arm64.apk'},
            );
          }
          return http.StreamedResponse(Stream.value([1, 2, 3, 4]), 200, contentLength: 4);
        });
        addTearDown(okClient.close);
        final okService = AppUpdateService(httpClient: okClient, platformBridge: bridge);
        await okService.downloadAndInstallUpdate(
          'https://github.com/danilovsergei/myou/releases/download/v1.0.0/myou-arm64.apk',
          targetApkName: '..',
          onProgress: (_, _) {},
        );
        expect(installed, endsWith('/myou-update.apk'));

        final badClient = MockClient.streaming((req, body) async {
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {'location': 'http://evil.example/payload.apk'},
          );
        });
        addTearDown(badClient.close);
        final badService = AppUpdateService(httpClient: badClient, platformBridge: bridge);
        await expectLater(
          badService.downloadAndInstallUpdate(
            'https://github.com/danilovsergei/myou/releases/download/v1.0.0/myou-arm64.apk',
            targetApkName: 'myou-arm64.apk',
            onProgress: (_, _) {},
          ),
          throwsA(isA<FormatException>()),
        );
      },
    );
  });
}
