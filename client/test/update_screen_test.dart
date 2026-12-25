import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:myou_client/ui/update_screen.dart';

import 'test_helpers/fake_app_update_service.dart';

const _ghBaseUrl = 'https://github.com/danilovsergei/myou/releases/download';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('UpdateScreen', () {
    const currentDetails = AppVersionDetails(
      versionName: '1.0.0',
      buildNumber: '1797574000',
      gitCommit: '27f0ca8',
      formattedBuildTime: 'Dec 17, 22:45',
    );

    const availableInfo = AppUpdateInfo(
      currentDetails: currentDetails,
      latestVersionDisplay: 'v1.0.0 (Built Dec 17, 23:05 • #abc9999)',
      latestBuildNumber: '1797575200',
      latestCommit: 'abc9999',
      apkName: 'myou-arm64.apk',
      sizeBytes: 51 * 1024 * 1024,
      hasUpdate: true,
      downloadUrl: 'http://127.0.0.1:8090/download/myou-arm64.apk',
      notes: 'Stream server build',
    );

    const upToDateInfo = AppUpdateInfo(
      currentDetails: currentDetails,
      latestVersionDisplay: 'v1.0.0 (Built Dec 17, 22:45 • #27f0ca8)',
      latestBuildNumber: '1797574000',
      latestCommit: '27f0ca8',
      apkName: 'myou-arm64.apk',
      sizeBytes: 51 * 1024 * 1024,
      hasUpdate: false,
      downloadUrl: 'http://127.0.0.1:8090/download/myou-arm64.apk',
    );

    testWidgets('displays update source label for GitHub Releases and Stream Server', (
      tester,
    ) async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      final service = AppUpdateService(
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );

      for (final source in ['GitHub Releases', 'Stream Server']) {
        final info = AppUpdateInfo(
          currentDetails: currentDetails,
          latestVersionDisplay: 'v1.1.0 (Built Dec 23, 07:00)',
          latestBuildNumber: '1798009248',
          apkName: 'myou-arm64.apk',
          sizeBytes: 51 * 1024 * 1024,
          hasUpdate: true,
          downloadUrl: '$_ghBaseUrl/v1.1.0/myou-arm64.apk',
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
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      final gate = Completer<AppUpdateInfo>();
      final service = FakeAppUpdateService.noop(
        platformBridge: FakeUpdatePlatformBridge(),
        onCheckForUpdates: (_) => gate.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(proxyClient: proxy, updateService: service, isTv: false),
        ),
      );
      await tester.pump();
      expect(find.text('Checking GitHub Releases and http://127.0.0.1:8090...'), findsOneWidget);

      gate.complete(upToDateInfo);
      await tester.pumpAndSettle();
      expect(find.text('Up to date'), findsOneWidget);
    });

    testWidgets('displays current + updated version and installs on click', (tester) async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      String? lastDownloadedUrl;
      final service = FakeAppUpdateService.noop(
        onCheckForUpdates: (_) async => availableInfo,
        onDownloadAndInstall: (downloadUrl, _, onProgress) async {
          lastDownloadedUrl = downloadUrl;
          onProgress(0.5, 'Downloading update: 25.0 / 50.0 MB (50%)');
          onProgress(1.0, 'Opening Android update prompt...');
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(
            proxyClient: proxy,
            updateService: service,
            initialUpdateInfo: availableInfo,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('v1.0.0 (Built Dec 17, 22:45 • #27f0ca8)'), findsOneWidget);
      expect(find.text('v1.0.0 (Built Dec 17, 23:05 • #abc9999)'), findsOneWidget);
      expect(find.byKey(const Key('update_install_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('update_install_button')));
      await tester.pumpAndSettle();

      expect(lastDownloadedUrl, 'http://127.0.0.1:8090/download/myou-arm64.apk');
      expect(find.textContaining('Opening Android update prompt'), findsOneWidget);
    });

    testWidgets('displays Up to date when no update is available', (tester) async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      final service = FakeAppUpdateService.noop(onCheckForUpdates: (_) async => upToDateInfo);

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(
            proxyClient: proxy,
            updateService: service,
            initialUpdateInfo: upToDateInfo,
            isTv: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Up to date'), findsOneWidget);
      expect(find.byKey(const Key('update_install_button')), findsNothing);
      expect(find.byType(TvFocusable), findsAtLeastNWidgets(1));
    });

    testWidgets('clears stale download status when install fails', (tester) async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      final service = FakeAppUpdateService.noop(
        onCheckForUpdates: (_) async => availableInfo,
        onDownloadAndInstall: (_, _, onProgress) async {
          onProgress(0.5, 'Downloading update: 25.0 / 50.0 MB (50%)');
          throw Exception('Network reset');
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(
            proxyClient: proxy,
            updateService: service,
            initialUpdateInfo: availableInfo,
            isTv: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('update_install_button')));
      await tester.pumpAndSettle();

      expect(find.textContaining('Update failed:'), findsOneWidget);
      expect(find.textContaining('Downloading update:'), findsNothing);
    });

    testWidgets('TV keeps update_install_button mounted with allowFocusWhenDisabled while busy', (
      tester,
    ) async {
      final installGate = Completer<void>();
      addTearDown(() {
        if (!installGate.isCompleted) installGate.complete();
      });
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);
      final service = FakeAppUpdateService.noop(
        onDownloadAndInstall: (_, _, _) => installGate.future,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: UpdateScreen(
            proxyClient: proxy,
            updateService: service,
            initialUpdateInfo: availableInfo,
            isTv: true,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('update_install_button')));
      await tester.pump();

      final btn = tester.widget<TvFocusable>(find.byKey(const Key('update_install_button')));
      expect(btn.allowFocusWhenDisabled, isTrue);
      expect(btn.onTap, isNull);
      installGate.complete();
      await tester.pumpAndSettle();
    });
  });
}
