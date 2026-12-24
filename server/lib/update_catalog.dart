import 'dart:convert';
import 'dart:io';

class ApkCandidate {
  final String name;
  final String filePath;
  final String downloadUrl;
  final int sizeBytes;
  final DateTime mtime;
  final String versionName;
  final int buildNumber;
  final String gitCommit;

  const ApkCandidate({
    required this.name,
    required this.filePath,
    required this.downloadUrl,
    required this.sizeBytes,
    required this.mtime,
    required this.versionName,
    required this.buildNumber,
    required this.gitCommit,
  });

  Map<String, dynamic> toUpdateJson() {
    final formatted = UpdateCatalog.formatTimestamp(buildNumber);
    final notesDate = formatted.isNotEmpty ? '$formatted • ' : '';
    final commitPart = gitCommit.isNotEmpty ? ' • #$gitCommit' : '';
    return {
      'version': '$versionName+$buildNumber',
      'version_name': versionName,
      'build_number': '$buildNumber',
      'git_commit': gitCommit,
      'apk_name': name,
      'size_bytes': sizeBytes,
      'download_url': downloadUrl,
      'notes': 'Stream server build ($notesDate$buildNumber$commitPart)',
      'created_at': mtime.toUtc().toIso8601String(),
    };
  }
}

class UpdateCatalog {
  static List<String> resolveDefaultBinDirs() {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final candidates = [
      'bin',
      '../bin',
      '$exeDir/../../bin',
      '/home/geonix/Build/myou/bin',
    ];
    final seen = <String>{};
    return candidates.where((p) => seen.add(p)).toList();
  }

  static final List<String> defaultBinDirs = resolveDefaultBinDirs();

  static final RegExp _safeApkNameRegex = RegExp(r'^[A-Za-z0-9._-]+\.apk$');

  final List<String> binDirs;

  UpdateCatalog({List<String>? binDirs}) : binDirs = binDirs ?? defaultBinDirs;

  static String formatTimestamp(int epochSeconds) {
    if (epochSeconds <= 1000000000) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000).toLocal();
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

  bool hasAnyApk() {
    for (final dir in binDirs) {
      try {
        final d = Directory(dir);
        if (!d.existsSync()) continue;
        for (final entity in d.listSync()) {
          if (entity is File && entity.path.endsWith('.apk')) {
            return true;
          }
        }
      } catch (e) {
        stderr.writeln('[UPDATE_CATALOG] Failed to scan $dir for APKs: $e');
      }
    }
    return false;
  }

  ApkCandidate? selectLatest({
    required String baseUrl,
    String target = '',
    String abi = '',
  }) {
    final seenNames = <String>{};
    ApkCandidate? arm64Candidate;
    ApkCandidate? x64Candidate;
    ApkCandidate? tvCandidate;
    ApkCandidate? universalCandidate;
    ApkCandidate? fallbackCandidate;

    for (final dir in binDirs) {
      final List<FileSystemEntity> entities;
      try {
        final d = Directory(dir);
        if (!d.existsSync()) continue;
        entities = d.listSync();
      } catch (_) {
        continue;
      }

      for (final entity in entities) {
        if (entity is! File || !entity.path.endsWith('.apk')) continue;
        final name = entity.uri.pathSegments.last;
        if (!seenNames.add(name)) continue;

        final candidate = _readCandidate(entity, dir, name, baseUrl);
        if (candidate == null) continue;

        if (name.contains('tv')) {
          tvCandidate = _pickFresher(tvCandidate, candidate);
        } else if (name.contains('arm64') || name.contains('pixel9')) {
          arm64Candidate = _pickFresher(arm64Candidate, candidate);
        } else if (name.contains('x64') || name.contains('x86_64')) {
          x64Candidate = _pickFresher(x64Candidate, candidate);
        } else if (name.contains('universal') || name.contains('release')) {
          universalCandidate = _pickFresher(universalCandidate, candidate);
        } else {
          fallbackCandidate = _pickFresher(fallbackCandidate, candidate);
        }
      }
    }

    final normTarget = target.trim().toLowerCase();
    final normAbi = abi.trim().toLowerCase();
    final isTv = normTarget == 'tv';
    final isX64 = normAbi == 'x86_64';
    final is32Bit = normAbi == 'armeabi-v7a' || normAbi == 'armeabi' || normAbi == 'x86';
    final wantsArm64 = !isTv && !is32Bit && !isX64 && (normTarget == 'phone' || normAbi == 'arm64-v8a');

    if (isTv) {
      return _pickNewest(tvCandidate, universalCandidate) ?? fallbackCandidate;
    }
    if (isX64) {
      return _pickNewest(x64Candidate, universalCandidate) ?? fallbackCandidate;
    }
    if (is32Bit) {
      // Never serve an IS_TV=true APK or arm64-only APK to a 32-bit phone.
      return universalCandidate ?? fallbackCandidate;
    }
    if (wantsArm64) {
      return _pickNewest(arm64Candidate, universalCandidate) ?? fallbackCandidate;
    }
    return _pickNewest(universalCandidate, arm64Candidate) ?? fallbackCandidate;
  }

  File? resolveDownloadFile(String rawFilename) {
    final filename = rawFilename.trim();
    if (!_safeApkNameRegex.hasMatch(filename)) return null;
    for (final dir in binDirs) {
      final candidate = File('$dir/$filename');
      if (candidate.existsSync()) return candidate;
    }
    return null;
  }

  ApkCandidate? _readCandidate(File file, String dir, String name, String baseUrl) {
    try {
      final stat = file.statSync();
      final mtime = stat.modified;
      final mtimeEpoch = (mtime.millisecondsSinceEpoch / 1000).round();

      String versionName = '1.0.0';
      int buildNumber = mtimeEpoch;
      String gitCommit = '';

      final sidecar = File('$dir/.$name.version.json');
      if (sidecar.existsSync()) {
        try {
          final stamp = jsonDecode(sidecar.readAsStringSync()) as Map<String, dynamic>;
          final parsedBuild = int.tryParse(stamp['build_number']?.toString() ?? '');
          if (parsedBuild != null && parsedBuild > 0) buildNumber = parsedBuild;
          final parsedVer = stamp['version_name']?.toString().trim();
          if (parsedVer != null && parsedVer.isNotEmpty) versionName = parsedVer;
          gitCommit = (stamp['git_commit'] ?? '').toString().trim();
        } catch (e) {
          stderr.writeln('[UPDATE_CATALOG] Corrupt version sidecar for $name in $dir: $e');
        }
      }

      return ApkCandidate(
        name: name,
        filePath: file.path,
        downloadUrl: '$baseUrl/download/$name',
        sizeBytes: stat.size,
        mtime: mtime,
        versionName: versionName,
        buildNumber: buildNumber,
        gitCommit: gitCommit,
      );
    } catch (_) {
      return null;
    }
  }

  static ApkCandidate _pickFresher(ApkCandidate? current, ApkCandidate next) {
    if (current == null) return next;
    return next.buildNumber > current.buildNumber ? next : current;
  }

  static ApkCandidate? _pickNewest(ApkCandidate? primary, ApkCandidate? secondary) {
    if (primary == null) return secondary;
    if (secondary == null) return primary;
    if (secondary.buildNumber > primary.buildNumber + 5) return secondary;
    return primary;
  }
}
