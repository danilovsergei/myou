import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

import 'log_service.dart';
import 'proxy_client.dart';

class AppVersionDetails {
  final String versionName;
  final String buildNumber;
  final String? gitCommit;
  final String formattedBuildTime;

  const AppVersionDetails({
    required this.versionName,
    required this.buildNumber,
    this.gitCommit,
    required this.formattedBuildTime,
  });

  String get displayString {
    final commitPart = (gitCommit != null && gitCommit!.isNotEmpty) ? ' • #$gitCommit' : '';
    if (formattedBuildTime.isNotEmpty) {
      return 'v$versionName (Built $formattedBuildTime$commitPart)';
    }
    return 'v$versionName+$buildNumber$commitPart';
  }
}

class AppUpdateInfo {
  final AppVersionDetails currentDetails;
  final String latestVersionDisplay;
  final String latestBuildNumber;
  final String? latestCommit;
  final String apkName;
  final int sizeBytes;
  final bool hasUpdate;
  final String downloadUrl;
  final String? notes;

  const AppUpdateInfo({
    required this.currentDetails,
    required this.latestVersionDisplay,
    required this.latestBuildNumber,
    this.latestCommit,
    required this.apkName,
    required this.sizeBytes,
    required this.hasUpdate,
    required this.downloadUrl,
    this.notes,
  });
}

class AppUpdateService {
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');
  static const String compileGitCommit = String.fromEnvironment('GIT_COMMIT', defaultValue: '');
  static const String compileTimestamp = String.fromEnvironment('BUILD_TIMESTAMP', defaultValue: '');

  final http.Client? _injectedHttpClient;
  final Future<AppVersionDetails> Function()? _versionDetailsProvider;
  final Future<Map<String, dynamic>> Function()? _deviceTargetProvider;
  final Future<String> Function()? _filesDirProvider;
  final Future<String> Function(String filePath)? _apkInstaller;
  final Future<bool> Function()? _canInstallProvider;
  final Future<void> Function()? _openInstallSettingsFn;

  AppUpdateService({
    http.Client? httpClient,
    Future<AppVersionDetails> Function()? versionDetailsProvider,
    Future<Map<String, dynamic>> Function()? deviceTargetProvider,
    Future<String> Function()? filesDirProvider,
    Future<String> Function(String filePath)? apkInstaller,
    Future<bool> Function()? canInstallProvider,
    Future<void> Function()? openInstallSettingsFn,
  })  : _injectedHttpClient = httpClient,
        _versionDetailsProvider = versionDetailsProvider,
        _deviceTargetProvider = deviceTargetProvider,
        _filesDirProvider = filesDirProvider,
        _apkInstaller = apkInstaller,
        _canInstallProvider = canInstallProvider,
        _openInstallSettingsFn = openInstallSettingsFn;

  static String formatTimestamp(String timestampStr) {
    final epoch = int.tryParse(timestampStr);
    if (epoch != null && epoch > 1000000000) {
      final dt = DateTime.fromMillisecondsSinceEpoch(epoch * 1000).toLocal();
      const monthNames = [
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
        'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
      ];
      final month = monthNames[dt.month - 1];
      final day = dt.day;
      final hour = dt.hour.toString().padLeft(2, '0');
      final minute = dt.minute.toString().padLeft(2, '0');
      return '$month $day, $hour:$minute';
    }
    return '';
  }

  Future<AppVersionDetails> getVersionDetails() async {
    if (_versionDetailsProvider != null) {
      return _versionDetailsProvider();
    }
    String versionName = '1.0.0';
    String buildNumber = compileTimestamp.isNotEmpty ? compileTimestamp : '1';
    try {
      final info = await PackageInfo.fromPlatform();
      if (info.version.isNotEmpty) versionName = info.version;
      if (info.buildNumber.isNotEmpty && info.buildNumber != '1') {
        buildNumber = info.buildNumber;
      }
    } catch (_) {}

    return AppVersionDetails(
      versionName: versionName,
      buildNumber: buildNumber,
      gitCommit: compileGitCommit.isNotEmpty ? compileGitCommit : null,
      formattedBuildTime: formatTimestamp(buildNumber),
    );
  }

  Future<Map<String, dynamic>> _getDeviceTarget() async {
    if (_deviceTargetProvider != null) {
      return _deviceTargetProvider();
    }
    if (kIsWeb || !Platform.isAndroid) {
      return const {'isTv': false, 'abi': ''};
    }
    try {
      final res = await _deviceChannel.invokeMethod<dynamic>('getDeviceUpdateTarget');
      if (res is Map) {
        return Map<String, dynamic>.from(res);
      }
    } catch (_) {}
    return const {'isTv': false, 'abi': ''};
  }

  Future<String> _getFilesDir() async {
    if (_filesDirProvider != null) {
      return _filesDirProvider();
    }
    if (!kIsWeb && Platform.isAndroid) {
      final path = await _deviceChannel.invokeMethod<String>('getFilesDir');
      if (path != null && path.isNotEmpty) return path;
    }
    return Directory.systemTemp.path;
  }

  Future<bool> _canRequestPackageInstalls() async {
    if (_canInstallProvider != null) {
      return _canInstallProvider();
    }
    if (kIsWeb || !Platform.isAndroid) return true;
    try {
      final allowed = await _deviceChannel.invokeMethod<bool>('canRequestPackageInstalls');
      return allowed ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> _openInstallSettings() async {
    if (_openInstallSettingsFn != null) {
      await _openInstallSettingsFn();
      return;
    }
    if (kIsWeb || !Platform.isAndroid) return;
    await _deviceChannel.invokeMethod('openInstallSettings');
  }

  Future<String> _installApk(String filePath) async {
    if (_apkInstaller != null) {
      return _apkInstaller(filePath);
    }
    if (kIsWeb || !Platform.isAndroid) {
      return 'UNSUPPORTED';
    }
    final res = await _deviceChannel.invokeMethod<String>(
      'installApk',
      {'filePath': filePath},
    );
    return res ?? 'INSTALLING';
  }

  Future<AppUpdateInfo> checkForUpdates(String baseUrl) async {
    final currentDetails = await getVersionDetails();
    final deviceTarget = await _getDeviceTarget();
    final isTv = deviceTarget['isTv'] == true;
    final abi = (deviceTarget['abi'] ?? '').toString().trim();

    final normalizedBase = ProxyClient.normalizeBaseUrl(baseUrl);
    final uri = Uri.parse('$normalizedBase/api/updates/latest').replace(
      queryParameters: {
        'target': isTv ? 'tv' : 'phone',
        if (abi.isNotEmpty) 'abi': abi,
      },
    );

    final client = _injectedHttpClient ?? http.Client();
    try {
      final resp = await client.get(uri).timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) {
        String message = 'Update check failed';
        try {
          final decoded = jsonDecode(resp.body);
          if (decoded is Map && decoded['error'] != null) {
            message = decoded['error'].toString();
          }
        } catch (_) {}
        throw ProxyHttpException(resp.statusCode, message);
      }

      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final info = parseUpdateResponse(data, currentDetails);
      LogService.instance.log(
        '[UPDATE] checkForUpdates($uri) -> current=${currentDetails.buildNumber}, latest=${info.latestBuildNumber}, hasUpdate=${info.hasUpdate}',
      );
      return info;
    } finally {
      if (_injectedHttpClient == null) {
        client.close();
      }
    }
  }

  AppUpdateInfo parseUpdateResponse(
    Map<String, dynamic> data,
    AppVersionDetails currentDetails,
  ) {
    final versionName = (data['version_name'] ?? '1.0.0').toString();
    final remoteBuildStr = (data['build_number'] ?? '').toString();
    final remoteCommit = (data['git_commit'] ?? '').toString().trim();
    final apkName = (data['apk_name'] ?? 'myou-update.apk').toString();
    final sizeBytes = (data['size_bytes'] as num?)?.toInt() ?? 0;
    final downloadUrl = (data['download_url'] ?? '').toString();
    final notes = data['notes']?.toString();

    final remoteBuildNum = int.tryParse(remoteBuildStr);
    final currentBuildNum = int.tryParse(currentDetails.buildNumber);
    final bool hasUpdate;
    if (remoteBuildNum != null && currentBuildNum != null) {
      hasUpdate = remoteBuildNum > currentBuildNum;
    } else {
      hasUpdate = remoteBuildStr.isNotEmpty && remoteBuildStr != currentDetails.buildNumber;
    }

    final formattedRemote = formatTimestamp(remoteBuildStr);
    final commitPart = remoteCommit.isNotEmpty ? ' • #$remoteCommit' : '';
    final latestDisplay = formattedRemote.isNotEmpty
        ? 'v$versionName (Built $formattedRemote$commitPart)'
        : 'v$versionName+$remoteBuildStr$commitPart';

    return AppUpdateInfo(
      currentDetails: currentDetails,
      latestVersionDisplay: latestDisplay,
      latestBuildNumber: remoteBuildStr,
      latestCommit: remoteCommit.isNotEmpty ? remoteCommit : null,
      apkName: apkName,
      sizeBytes: sizeBytes,
      hasUpdate: hasUpdate,
      downloadUrl: downloadUrl,
      notes: notes,
    );
  }

  Future<void> downloadAndInstallUpdate(
    String downloadUrl, {
    String targetApkName = 'myou-update.apk',
    required void Function(double progress, String status) onProgress,
  }) async {
    if (downloadUrl.trim().isEmpty) {
      throw ArgumentError('downloadUrl must not be empty');
    }

    if (!await _canRequestPackageInstalls()) {
      await _openInstallSettings();
      onProgress(
        1.0,
        'Enable "Allow from this source" in Settings, then return and tap Update again.',
      );
      return;
    }

    onProgress(0.0, 'Connecting to stream server...');
    final client = _injectedHttpClient ?? http.Client();
    File? partFile;
    try {
      final req = http.Request('GET', Uri.parse(downloadUrl));
      final streamedResp = await client.send(req).timeout(const Duration(seconds: 30));

      if (streamedResp.statusCode != 200) {
        throw ProxyHttpException(streamedResp.statusCode, 'Failed to download APK');
      }

      final totalBytes = streamedResp.contentLength ?? 0;
      final filesDir = await _getFilesDir();
      final dir = Directory(filesDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      final safeName = targetApkName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
      final targetFile = File('${dir.path}/$safeName');
      partFile = File('${dir.path}/$safeName.part');
      if (partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }

      int receivedBytes = 0;
      final sink = partFile.openWrite();
      bool closedCleanly = false;
      try {
        await for (final chunk in streamedResp.stream) {
          sink.add(chunk);
          receivedBytes += chunk.length;
          if (totalBytes > 0) {
            final progress = (receivedBytes / totalBytes).clamp(0.0, 1.0);
            final mbRx = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
            final mbTotal = (totalBytes / (1024 * 1024)).toStringAsFixed(1);
            onProgress(progress, 'Downloading update: $mbRx / $mbTotal MB (${(progress * 100).toInt()}%)');
          } else {
            final mbRx = (receivedBytes / (1024 * 1024)).toStringAsFixed(1);
            onProgress(0.5, 'Downloading update: $mbRx MB');
          }
        }
        await sink.flush();
        await sink.close();
        closedCleanly = true;
      } finally {
        if (!closedCleanly) {
          try {
            await sink.close();
          } catch (_) {}
        }
      }

      if (targetFile.existsSync()) {
        try {
          targetFile.deleteSync();
        } catch (_) {}
      }
      await partFile.rename(targetFile.path);
      partFile = null;

      onProgress(1.0, 'Starting Android package installer...');
      final result = await _installApk(targetFile.path);
      LogService.instance.log('[UPDATE] installApk(${targetFile.path}) -> $result');
      if (result == 'NEEDS_PERMISSION') {
        onProgress(
          1.0,
          'Enable "Allow from this source" in Settings, then return and tap Update again.',
        );
      } else if (result == 'INSTALLING') {
        onProgress(1.0, 'Opening Android update prompt...');
      } else {
        onProgress(1.0, 'Downloaded update to ${targetFile.path}');
      }
    } catch (_) {
      if (partFile != null && partFile.existsSync()) {
        try {
          partFile.deleteSync();
        } catch (_) {}
      }
      rethrow;
    } finally {
      if (_injectedHttpClient == null) {
        client.close();
      }
    }
  }
}
