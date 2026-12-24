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
  final String source;
  final String versionName;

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
    this.source = AppUpdateService.sourceProxy,
    this.versionName = '',
  });
}

class AppUpdateService {
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');
  static const String compileGitCommit = String.fromEnvironment('GIT_COMMIT', defaultValue: '');
  static const String compileTimestamp = String.fromEnvironment('BUILD_TIMESTAMP', defaultValue: '');
  static const String defaultGithubLatestReleaseUrl =
      'https://api.github.com/repos/danilovsergei/myou/releases/latest';
  static const String sourceGithub = 'GitHub Releases';
  static const String sourceProxy = 'Stream Server';
  static const int _proxyNewerSkewSeconds = 300;
  static const int _sameVersionSkewSeconds = 3600;

  final http.Client? _injectedHttpClient;
  final String _githubLatestReleaseUrl;
  final Future<AppVersionDetails> Function()? _versionDetailsProvider;
  final Future<Map<String, dynamic>> Function()? _deviceTargetProvider;
  final Future<String> Function()? _filesDirProvider;
  final Future<String> Function(String filePath)? _apkInstaller;
  final Future<bool> Function()? _canInstallProvider;
  final Future<void> Function()? _openInstallSettingsFn;

  AppUpdateService({
    http.Client? httpClient,
    String? githubLatestReleaseUrl,
    Future<AppVersionDetails> Function()? versionDetailsProvider,
    Future<Map<String, dynamic>> Function()? deviceTargetProvider,
    Future<String> Function()? filesDirProvider,
    Future<String> Function(String filePath)? apkInstaller,
    Future<bool> Function()? canInstallProvider,
    Future<void> Function()? openInstallSettingsFn,
  })  : _injectedHttpClient = httpClient,
        _githubLatestReleaseUrl = githubLatestReleaseUrl ?? defaultGithubLatestReleaseUrl,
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
    } catch (e) {
      LogService.instance.log('[UPDATE] PackageInfo.fromPlatform failed: $e');
    }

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
    } catch (e) {
      LogService.instance.log('[UPDATE] getDeviceUpdateTarget failed: $e');
    }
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

    final client = _injectedHttpClient ?? http.Client();
    try {
      final githubFuture = _fetchGithubUpdate(
        client,
        currentDetails,
        isTv: isTv,
        abi: abi,
      );

      Object? proxyError;
      StackTrace? proxyStackTrace;
      final proxyFuture = _fetchProxyUpdate(
        client,
        baseUrl,
        currentDetails,
        isTv: isTv,
        abi: abi,
      ).then<AppUpdateInfo?>((info) => info).catchError((Object e, StackTrace st) {
        proxyError = e;
        proxyStackTrace = st;
        LogService.instance.log('[UPDATE] Proxy update check failed: $e');
        return null;
      });

      final results = await Future.wait<AppUpdateInfo?>([githubFuture, proxyFuture]);
      final githubInfo = results[0];
      final proxyInfo = results[1];

      final AppUpdateInfo selected;
      if (githubInfo != null && proxyInfo != null) {
        selected = selectPreferredUpdate(githubInfo, proxyInfo);
      } else if (githubInfo != null) {
        selected = githubInfo;
      } else if (proxyInfo != null) {
        selected = proxyInfo;
      } else {
        Error.throwWithStackTrace(proxyError!, proxyStackTrace!);
      }

      LogService.instance.log(
        '[UPDATE] checkForUpdates($baseUrl) -> source=${selected.source}, current=${currentDetails.buildNumber}, latest=${selected.latestBuildNumber}, hasUpdate=${selected.hasUpdate}',
      );
      return selected;
    } finally {
      if (_injectedHttpClient == null) {
        client.close();
      }
    }
  }

  Future<AppUpdateInfo?> _fetchGithubUpdate(
    http.Client client,
    AppVersionDetails currentDetails, {
    required bool isTv,
    required String abi,
  }) async {
    try {
      final uri = Uri.parse(_githubLatestReleaseUrl);
      final resp = await client.get(
        uri,
        headers: const {
          'User-Agent': 'myou-client',
          'Accept': 'application/vnd.github+json',
        },
      ).timeout(const Duration(seconds: 10));

      if (resp.statusCode != 200) {
        LogService.instance.log('[UPDATE] GitHub update check returned HTTP ${resp.statusCode}');
        return null;
      }

      final decoded = jsonDecode(resp.body);
      if (decoded is! Map<String, dynamic>) return null;
      return parseGithubReleaseResponse(decoded, currentDetails, isTv: isTv, abi: abi);
    } catch (e) {
      LogService.instance.log('[UPDATE] GitHub update check failed: $e');
      return null;
    }
  }

  Future<AppUpdateInfo> _fetchProxyUpdate(
    http.Client client,
    String baseUrl,
    AppVersionDetails currentDetails, {
    required bool isTv,
    required String abi,
  }) async {
    final normalizedBase = ProxyClient.normalizeBaseUrl(baseUrl);
    final uri = Uri.parse('$normalizedBase/api/updates/latest').replace(
      queryParameters: {
        'target': isTv ? 'tv' : 'phone',
        if (abi.isNotEmpty) 'abi': abi,
      },
    );

    final resp = await client.get(uri).timeout(const Duration(seconds: 10));
    if (resp.statusCode != 200) {
      String message = 'Update check failed';
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map && decoded['error'] != null) {
          message = decoded['error'].toString();
        }
      } catch (_) {
        // Non-JSON error body; keep generic fallback message alongside HTTP status code.
      }
      throw ProxyHttpException(resp.statusCode, message);
    }

    final data = jsonDecode(resp.body) as Map<String, dynamic>;
    return parseUpdateResponse(data, currentDetails);
  }

  static AppUpdateInfo selectPreferredUpdate(
    AppUpdateInfo githubInfo,
    AppUpdateInfo proxyInfo,
  ) {
    final ghBuild = int.tryParse(githubInfo.latestBuildNumber) ?? 0;
    final proxyBuild = int.tryParse(proxyInfo.latestBuildNumber) ?? 0;

    if (proxyInfo.hasUpdate &&
        (!githubInfo.hasUpdate || proxyBuild > ghBuild + _proxyNewerSkewSeconds)) {
      return proxyInfo;
    }
    if (githubInfo.hasUpdate) {
      return githubInfo;
    }
    return proxyBuild > ghBuild + _proxyNewerSkewSeconds ? proxyInfo : githubInfo;
  }

  AppUpdateInfo? parseGithubReleaseResponse(
    Map<String, dynamic> release,
    AppVersionDetails currentDetails, {
    required bool isTv,
    required String abi,
  }) {
    final rawAssets = release['assets'];
    if (rawAssets is! List) return null;

    final asset = _selectGithubAsset(rawAssets, isTv: isTv, abi: abi);
    if (asset == null) return null;

    final rawTag = (release['tag_name'] ?? '').toString().trim();
    final versionName = rawTag.replaceFirst(RegExp(r'^[vV]'), '');
    final assetUpdatedAt = (asset['updated_at'] ?? '').toString().trim();
    final publishedAt = (release['published_at'] ?? '').toString().trim();
    final parsedDate =
        DateTime.tryParse(assetUpdatedAt)?.toUtc() ?? DateTime.tryParse(publishedAt)?.toUtc();
    if (parsedDate == null) return null;
    final remoteBuildStr = (parsedDate.millisecondsSinceEpoch ~/ 1000).toString();

    final apkName = (asset['name'] ?? 'myou-update.apk').toString();
    final sizeBytes = (asset['size'] as num?)?.toInt() ?? 0;
    final downloadUrl = (asset['browser_download_url'] ?? '').toString().trim();
    final rawNotes = (release['body'] ?? '').toString().trim();
    final notes = rawNotes.isNotEmpty ? rawNotes : null;

    final hasUpdate = _isRemoteNewer(
      currentVersion: currentDetails.versionName,
      currentBuildStr: currentDetails.buildNumber,
      remoteVersion: versionName,
      remoteBuildStr: remoteBuildStr,
      applySameVersionSkewGuard: true,
    );

    final formattedRemote = formatTimestamp(remoteBuildStr);
    final displayVersion = versionName.isNotEmpty ? versionName : 'unknown';
    final latestDisplay = formattedRemote.isNotEmpty
        ? 'v$displayVersion (Built $formattedRemote)'
        : 'v$displayVersion';

    return AppUpdateInfo(
      currentDetails: currentDetails,
      latestVersionDisplay: latestDisplay,
      latestBuildNumber: remoteBuildStr,
      apkName: apkName,
      sizeBytes: sizeBytes,
      hasUpdate: hasUpdate,
      downloadUrl: downloadUrl,
      notes: notes,
      source: sourceGithub,
      versionName: versionName,
    );
  }

  static Map<String, dynamic>? _selectGithubAsset(
    List<dynamic> assets, {
    required bool isTv,
    required String abi,
  }) {
    final normalizedAbi = abi.trim().toLowerCase();
    final List<String> candidates;
    if (isTv) {
      candidates = const ['myou-tv.apk'];
    } else if (normalizedAbi == 'arm64-v8a') {
      candidates = const ['myou-arm64.apk', 'myou-universal.apk'];
    } else if (normalizedAbi.isEmpty) {
      candidates = const ['myou-universal.apk', 'myou-arm64.apk'];
    } else {
      candidates = const ['myou-universal.apk'];
    }

    for (final candidate in candidates) {
      for (final raw in assets) {
        if (raw is! Map) continue;
        final name = (raw['name'] ?? '').toString().trim().toLowerCase();
        if (name != candidate) continue;
        final url = (raw['browser_download_url'] ?? '').toString().trim();
        if (_isValidGithubApkUrl(url)) {
          return Map<String, dynamic>.from(raw);
        }
      }
    }
    return null;
  }

  static bool _isValidGithubApkUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https') return false;
    if (uri.hasPort || uri.userInfo.isNotEmpty) return false;
    final host = uri.host.toLowerCase();
    if (host != 'github.com' && host != 'objects.githubusercontent.com') {
      return false;
    }
    return uri.path.toLowerCase().endsWith('.apk');
  }

  static bool _isRemoteNewer({
    required String currentVersion,
    required String currentBuildStr,
    required String remoteVersion,
    required String remoteBuildStr,
    bool applySameVersionSkewGuard = false,
  }) {
    final remoteBuildNum = int.tryParse(remoteBuildStr);
    final currentBuildNum = int.tryParse(currentBuildStr);
    if (remoteBuildNum != null && currentBuildNum != null) {
      if (remoteBuildNum <= currentBuildNum) return false;
      if (applySameVersionSkewGuard &&
          remoteVersion.isNotEmpty &&
          remoteVersion == currentVersion &&
          (remoteBuildNum - currentBuildNum) <= _sameVersionSkewSeconds) {
        return false;
      }
      return true;
    }
    return remoteBuildStr.isNotEmpty && remoteBuildStr != currentBuildStr;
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

    final hasUpdate = _isRemoteNewer(
      currentVersion: currentDetails.versionName,
      currentBuildStr: currentDetails.buildNumber,
      remoteVersion: versionName,
      remoteBuildStr: remoteBuildStr,
    );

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
      source: sourceProxy,
      versionName: versionName,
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

    onProgress(0.0, 'Connecting to update server...');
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
        } catch (_) {
          // Best-effort cleanup of stale partial download before retry.
        }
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
          } catch (_) {
            // Best-effort sink close during error unwinding.
          }
        }
      }

      if (targetFile.existsSync()) {
        try {
          targetFile.deleteSync();
        } catch (_) {
          // Best-effort removal of previous APK before atomic rename.
        }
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
        } catch (_) {
          // Best-effort cleanup of incomplete download on error.
        }
      }
      rethrow;
    } finally {
      if (_injectedHttpClient == null) {
        client.close();
      }
    }
  }
}
