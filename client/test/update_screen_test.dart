import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:myou_client/ui/update_screen.dart';

class _FakeUpdateService extends AppUpdateService {
  AppUpdateInfo? nextInfo;
  Object? checkError;
  Object? installError;
  String? lastDownloadedUrl;

  _FakeUpdateService() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<AppUpdateInfo> checkForUpdates(String baseUrl) async {
    if (checkError != null) throw checkError!;
    return nextInfo!;
  }

  @override
  Future<void> downloadAndInstallUpdate(
    String downloadUrl, {
    String targetApkName = 'myou-update.apk',
    required void Function(double progress, String status) onProgress,
  }) async {
    lastDownloadedUrl = downloadUrl;
    onProgress(0.5, 'Downloading update: 25.0 / 50.0 MB (50%)');
    if (installError != null) throw installError!;
    onProgress(1.0, 'Opening Android update prompt...');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const currentDetails = AppVersionDetails(
    versionName: '1.0.0',
    buildNumber: '1797574000',
    gitCommit: '27f0ca8',
    formattedBuildTime: 'Dec 17, 22:45',
  );

  final availableInfo = AppUpdateInfo(
    currentDetails: currentDetails,
    latestVersionDisplay: 'v1.0.0 (Built Dec 17, 23:05 • #abc9999)',
    latestBuildNumber: '1797575200',
    latestCommit: 'abc9999',
    apkName: 'myou-arm64.apk',
    sizeBytes: 51 * 1024 * 1024,
    hasUpdate: true,
    downloadUrl: 'http://192.168.31.49:8090/download/myou-arm64.apk',
    notes: 'Stream server build',
  );

  final upToDateInfo = AppUpdateInfo(
    currentDetails: currentDetails,
    latestVersionDisplay: 'v1.0.0 (Built Dec 17, 22:45 • #27f0ca8)',
    latestBuildNumber: '1797574000',
    latestCommit: '27f0ca8',
    apkName: 'myou-arm64.apk',
    sizeBytes: 51 * 1024 * 1024,
    hasUpdate: false,
    downloadUrl: 'http://192.168.31.49:8090/download/myou-arm64.apk',
  );

  testWidgets('UpdateScreen displays current + updated version and installs on click', (tester) async {
    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    final service = _FakeUpdateService()..nextInfo = availableInfo;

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

    expect(service.lastDownloadedUrl, 'http://192.168.31.49:8090/download/myou-arm64.apk');
    expect(find.textContaining('Opening Android update prompt'), findsOneWidget);
  });

  testWidgets('UpdateScreen displays Up to date when no update is available', (tester) async {
    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    final service = _FakeUpdateService()..nextInfo = upToDateInfo;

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

  testWidgets('UpdateScreen clears stale download status when install fails', (tester) async {
    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    );
    final service = _FakeUpdateService()
      ..nextInfo = availableInfo
      ..installError = Exception('Network reset');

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
}
