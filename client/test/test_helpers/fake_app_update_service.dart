import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/app_update_service.dart';

/// Shared configurable [UpdatePlatformBridge] fake for update tests.
class FakeUpdatePlatformBridge implements UpdatePlatformBridge {
  final AppVersionDetails versionDetails;
  final Map<String, dynamic> deviceTarget;
  final String filesDir;
  final bool canInstall;
  final Future<String> Function(String filePath)? onInstallApk;
  final VoidCallback? onOpenInstallSettings;

  FakeUpdatePlatformBridge({
    this.versionDetails = const AppVersionDetails(
      versionName: '1.0.0',
      buildNumber: '1',
      formattedBuildTime: '',
    ),
    this.deviceTarget = const {'isTv': false, 'abi': 'arm64-v8a'},
    this.filesDir = '',
    this.canInstall = true,
    this.onInstallApk,
    this.onOpenInstallSettings,
  });

  @override
  Future<AppVersionDetails> getVersionDetails() async => versionDetails;

  @override
  Future<Map<String, dynamic>> getDeviceTarget() async => deviceTarget;

  @override
  Future<String> getFilesDir() async => filesDir;

  @override
  Future<bool> canInstallPackages() async => canInstall;

  @override
  Future<void> openInstallSettings() async => onOpenInstallSettings?.call();

  @override
  Future<String> installApk(String filePath) async =>
      onInstallApk != null ? onInstallApk!(filePath) : 'INSTALLING';
}

/// Shared configurable [AppUpdateService] fake for client widget and unit tests.
class FakeAppUpdateService extends AppUpdateService {
  Future<AppUpdateInfo> Function(String proxyBaseUrl)? onCheckForUpdates;
  Future<void> Function(
    String downloadUrl,
    String targetApkName,
    void Function(double progress, String status) onProgress,
  )?
  onDownloadAndInstall;

  FakeAppUpdateService({
    super.httpClient,
    super.platformBridge,
    this.onCheckForUpdates,
    this.onDownloadAndInstall,
  });

  factory FakeAppUpdateService.noop({
    UpdatePlatformBridge? platformBridge,
    Future<AppUpdateInfo> Function(String proxyBaseUrl)? onCheckForUpdates,
    Future<void> Function(
      String downloadUrl,
      String targetApkName,
      void Function(double progress, String status) onProgress,
    )?
    onDownloadAndInstall,
  }) => FakeAppUpdateService(
    httpClient: MockClient((_) async => http.Response('{}', 200)),
    platformBridge: platformBridge,
    onCheckForUpdates: onCheckForUpdates,
    onDownloadAndInstall: onDownloadAndInstall,
  );

  static const AppUpdateInfo noUpdateInfo = AppUpdateInfo(
    currentDetails: AppVersionDetails(
      versionName: '1.0.0',
      buildNumber: '1',
      formattedBuildTime: '',
    ),
    latestVersionDisplay: '1.0.0',
    latestBuildNumber: '1',
    apkName: 'myou-arm64.apk',
    sizeBytes: 0,
    hasUpdate: false,
    downloadUrl: '',
  );

  @override
  Future<AppUpdateInfo> checkForUpdates(String proxyBaseUrl) async {
    if (onCheckForUpdates != null) return onCheckForUpdates!(proxyBaseUrl);
    return noUpdateInfo;
  }

  @override
  Future<void> downloadAndInstallUpdate(
    String downloadUrl, {
    String? proxyBaseUrl,
    String targetApkName = 'myou-update.apk',
    required void Function(double progress, String status) onProgress,
  }) async {
    if (onDownloadAndInstall != null) {
      return onDownloadAndInstall!(downloadUrl, targetApkName, onProgress);
    }
    return super.downloadAndInstallUpdate(
      downloadUrl,
      proxyBaseUrl: proxyBaseUrl,
      targetApkName: targetApkName,
      onProgress: onProgress,
    );
  }
}
