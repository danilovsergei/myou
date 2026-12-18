import 'dart:convert';
import 'dart:io';
import 'format_selector.dart';
import 'models.dart';

typedef ProcessRunnerFn = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Abstraction over yt-dlp execution so tests can inject deterministic responses.
abstract class YtDlpRunner {
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit});
  Future<Map<String, dynamic>> extractVideoManifest(String videoId);
}

class ProcessYtDlpRunner implements YtDlpRunner {
  final String browser;
  final String? ytdlpOverride;
  final String? denoOverride;
  final ProcessRunnerFn? processRunnerOverride;

  ProcessYtDlpRunner({
    this.browser = 'chrome',
    this.ytdlpOverride,
    this.denoOverride,
    this.processRunnerOverride,
  });

  static String? resolveExistingBinary(List<String> candidates) {
    for (final path in candidates) {
      if (path.isNotEmpty && File(path).existsSync()) {
        return path;
      }
    }
    return null;
  }

  String _ytdlpBinary() {
    if (ytdlpOverride != null && ytdlpOverride!.isNotEmpty) {
      return ytdlpOverride!;
    }
    final home = Platform.environment['HOME'] ?? '';
    return resolveExistingBinary([
          '$home/bin/yt-dlp',
          '$home/.local/bin/yt-dlp',
          '/usr/local/bin/yt-dlp',
          '/usr/bin/yt-dlp',
        ]) ??
        'yt-dlp';
  }

  String? _denoBinary() {
    if (denoOverride != null && denoOverride!.isNotEmpty) {
      return denoOverride!;
    }
    final home = Platform.environment['HOME'] ?? '';
    return resolveExistingBinary([
      '$home/bin/deno',
      '$home/.local/bin/deno',
      '/usr/local/bin/deno',
      '/usr/bin/deno',
    ]);
  }

  static List<String> buildRecommendationArgs({
    required int limit,
    required String browser,
    String? denoPath,
  }) {
    return [
      '--cookies-from-browser',
      browser,
      '--flat-playlist',
      '--lazy-playlist',
      '--playlist-end',
      '$limit',
      '--skip-download',
      '--dump-json',
      '--no-warnings',
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      'https://www.youtube.com',
    ];
  }

  /// Omits cookies by default because cookieless extraction yields fuller format sets;
  /// passes browser cookies only when [browserForCookies] is supplied as a fallback.
  static List<String> buildManifestArgs(
    String videoId, {
    String? denoPath,
    String? browserForCookies,
  }) {
    return [
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      if (browserForCookies != null && browserForCookies.isNotEmpty) ...[
        '--cookies-from-browser',
        browserForCookies,
      ],
      '-j',
      '--no-warnings',
      'https://www.youtube.com/watch?v=$videoId',
    ];
  }

  Future<ProcessResult> _runYtDlp(List<String> args) {
    final exe = _ytdlpBinary();
    if (processRunnerOverride != null) {
      return processRunnerOverride!(exe, args);
    }
    return Process.run(
      exe,
      args,
      stdoutEncoding: utf8,
      stderrEncoding: utf8,
    );
  }

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    final result = await _runYtDlp(
      buildRecommendationArgs(
        limit: limit,
        browser: browser,
        denoPath: _denoBinary(),
      ),
    );

    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String? ?? '').trim();
      throw ProcessException(
        'yt-dlp',
        ['recommendations'],
        'exitCode=${result.exitCode}: ${_truncate(stderrText)}',
        result.exitCode,
      );
    }

    final stdoutText = result.stdout as String? ?? '';
    return FormatSelector.parseRecommendationsNdjson(stdoutText);
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    final denoPath = _denoBinary();

    // 1. Prefer cookieless extraction for fuller formats.
    final cookielessResult = await _runYtDlp(
      buildManifestArgs(videoId, denoPath: denoPath),
    );
    final (cookielessManifest, cookielessError) = _parseManifestResult(cookielessResult);
    if (cookielessManifest != null) {
      return cookielessManifest;
    }

    // 2. Fall back to browser cookies when cookieless fails (e.g. bot check / sign-in).
    print('[MYOU_SERVER] Cookieless extraction failed for $videoId ($cookielessError); retrying with $browser cookies...');
    final cookieResult = await _runYtDlp(
      buildManifestArgs(videoId, denoPath: denoPath, browserForCookies: browser),
    );
    final (cookieManifest, cookieError) = _parseManifestResult(cookieResult);
    if (cookieManifest != null) {
      return cookieManifest;
    }

    throw ProcessException(
      'yt-dlp',
      ['manifest', videoId],
      'cookieless=($cookielessError); cookie_fallback=($cookieError)',
      cookieResult.exitCode != 0 ? cookieResult.exitCode : cookielessResult.exitCode,
    );
  }

  static (Map<String, dynamic>?, String?) _parseManifestResult(ProcessResult result) {
    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String? ?? '').trim();
      return (null, 'exitCode=${result.exitCode}: ${_truncate(stderrText)}');
    }
    try {
      final decoded = jsonDecode((result.stdout as String? ?? '').trim());
      if (decoded is! Map<String, dynamic>) {
        return (null, 'non-object manifest JSON');
      }
      final formats = decoded['formats'];
      if (formats is! List || formats.isEmpty) {
        return (null, 'empty formats list');
      }
      return (decoded, null);
    } catch (e) {
      return (null, 'invalid manifest JSON ($e)');
    }
  }

  static String _truncate(String value, {int max = 400}) {
    if (value.length <= max) return value;
    return '${value.substring(0, max)}...';
  }
}
