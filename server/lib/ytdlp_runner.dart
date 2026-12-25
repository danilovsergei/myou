import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import 'format_selector.dart';
import 'python_process.dart';

typedef ProcessRunnerFn = PythonProcessRunner;

/// Abstraction over yt-dlp execution so tests can inject deterministic responses.
abstract class YtDlpRunner {
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit});
  Future<Map<String, dynamic>> extractVideoManifest(String videoId);
}

/// Optional interface for runners that can fetch a channel's newest-to-oldest video list.
abstract interface class ChannelVideosRunner {
  Future<ChannelVideosData> fetchChannelVideos(String channelId, {int limit = 30});
}

/// Optional interface for runners that can search YouTube videos by query.
abstract interface class SearchVideosRunner {
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30});
}

/// Optional interface for runners returning both channels and videos for search queries.
abstract interface class RichSearchRunner implements SearchVideosRunner {
  Future<SearchResults> searchAll(String query, {int limit = 30});
}

class ProcessYtDlpRunner implements YtDlpRunner, ChannelVideosRunner, RichSearchRunner {
  final String browser;
  final String? ytdlpPath;
  final String? denoPath;
  final ProcessRunnerFn? processRunner;
  final Duration processTimeout;
  final void Function(String)? logger;

  String? _cachedYtDlpBinary;
  bool _denoResolved = false;
  String? _cachedDenoBinary;

  ProcessYtDlpRunner({
    this.browser = 'chrome',
    this.ytdlpPath,
    this.denoPath,
    this.processRunner,
    this.processTimeout = const Duration(seconds: 45),
    this.logger,
  });

  static String? resolveExistingBinary(List<String> candidates) {
    for (final path in candidates) {
      if (path.isNotEmpty && File(path).existsSync()) {
        return path;
      }
    }
    return null;
  }

  /// Resolves yt-dlp preferring the project-local `server/bin/yt-dlp` binary
  /// before falling back to user/system locations.
  static String? resolveDefaultYtDlpPath({
    String? customPath,
    String? resolvedExecutablePath,
    String? currentDirPath,
    String? homeDir,
  }) {
    if (customPath != null && customPath.isNotEmpty) {
      return customPath;
    }
    final execPath = resolvedExecutablePath ?? Platform.resolvedExecutable;
    final execDir = File(execPath).parent.path;
    final cwd = currentDirPath ?? Directory.current.path;
    final home = homeDir ?? (Platform.environment['HOME'] ?? '');
    return resolveExistingBinary([
      '$execDir/yt-dlp',
      '$cwd/bin/yt-dlp',
      '$cwd/server/bin/yt-dlp',
      if (home.isNotEmpty) '$home/bin/yt-dlp',
      if (home.isNotEmpty) '$home/.local/bin/yt-dlp',
      '/usr/local/bin/yt-dlp',
      '/usr/bin/yt-dlp',
    ]);
  }

  String _ytdlpBinary() =>
      _cachedYtDlpBinary ??= resolveDefaultYtDlpPath(customPath: ytdlpPath) ?? 'yt-dlp';

  String? _denoBinary() {
    if (_denoResolved) return _cachedDenoBinary;
    _denoResolved = true;
    if (denoPath != null && denoPath!.isNotEmpty) {
      return _cachedDenoBinary = denoPath!;
    }
    final home = Platform.environment['HOME'] ?? '';
    return _cachedDenoBinary = resolveExistingBinary([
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
      '--extractor-args',
      'youtubetab:approximate_date',
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      'https://www.youtube.com',
    ];
  }

  static const String cookielessPlayerClient = 'visionos';

  /// Uses `player_client=visionos` when cookieless to avoid YouTube's pre-roll ad
  /// 403 gate on `tv_samsung`/`tv_downgraded`; falls back to default clients when
  /// [browserForCookies] is supplied (e.g. age-restricted/members-only videos).
  static List<String> buildManifestArgs(
    String videoId, {
    String? denoPath,
    String? browserForCookies,
    String? playerClient,
  }) {
    final hasCookies = browserForCookies != null && browserForCookies.isNotEmpty;
    final effectiveClient = playerClient ?? (hasCookies ? '' : cookielessPlayerClient);
    return [
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      if (hasCookies) ...[
        '--cookies-from-browser',
        browserForCookies,
      ],
      if (effectiveClient.isNotEmpty) ...[
        '--extractor-args',
        'youtube:player_client=$effectiveClient',
      ],
      '-j',
      '--no-warnings',
      'https://www.youtube.com/watch?v=$videoId',
    ];
  }

  static List<String> buildChannelVideosArgs({
    required String channelId,
    required int limit,
    String? denoPath,
    String? browserForCookies,
  }) {
    final normalized = channelId.trim();
    final String targetUrl;
    if (normalized.startsWith('@')) {
      targetUrl = 'https://www.youtube.com/$normalized/videos';
    } else if (normalized.startsWith('c:')) {
      targetUrl = 'https://www.youtube.com/c/${normalized.substring(2)}/videos';
    } else if (normalized.startsWith('user:')) {
      targetUrl = 'https://www.youtube.com/user/${normalized.substring(5)}/videos';
    } else {
      targetUrl = 'https://www.youtube.com/channel/$normalized/videos';
    }
    return [
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      if (browserForCookies != null && browserForCookies.isNotEmpty) ...[
        '--cookies-from-browser',
        browserForCookies,
      ],
      '--flat-playlist',
      '--lazy-playlist',
      '--playlist-end',
      '$limit',
      '--skip-download',
      '--dump-single-json',
      '--no-warnings',
      '--extractor-args',
      'youtubetab:approximate_date',
      targetUrl,
    ];
  }

  static List<String> buildSearchArgs({
    required String query,
    required int limit,
    String? denoPath,
    String? browserForCookies,
  }) {
    final trimmed = query.trim();
    final safeLimit = limit < 1 ? 1 : (limit > 100 ? 100 : limit);
    return [
      if (denoPath != null && denoPath.isNotEmpty) ...['--js-runtimes', 'deno:$denoPath'],
      if (browserForCookies != null && browserForCookies.isNotEmpty) ...[
        '--cookies-from-browser',
        browserForCookies,
      ],
      '--flat-playlist',
      '--lazy-playlist',
      '--skip-download',
      '--dump-json',
      '--no-warnings',
      '--extractor-args',
      'youtubetab:approximate_date',
      'ytsearch$safeLimit:$trimmed',
    ];
  }

  Future<ProcessResult> _runYtDlp(List<String> args) => runProcessWithTimeout(
        _ytdlpBinary(),
        args,
        timeout: processTimeout,
        override: processRunner,
      );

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
        'exitCode=${result.exitCode}: ${_truncate(_sanitizeStderr(stderrText))}',
        result.exitCode,
      );
    }

    final stdoutText = result.stdout as String? ?? '';
    return FormatSelector.parseRecommendationsNdjson(stdoutText);
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) {
    final denoPath = _denoBinary();
    return _runWithCookieFallback<Map<String, dynamic>>(
      commandTag: ['manifest', videoId],
      label: 'extraction for $videoId',
      cookielessArgs: buildManifestArgs(videoId, denoPath: denoPath),
      cookieArgs: buildManifestArgs(videoId, denoPath: denoPath, browserForCookies: browser),
      parser: _parseManifestResult,
    );
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(String channelId, {int limit = 30}) {
    final denoPath = _denoBinary();
    return _runWithCookieFallback<ChannelVideosData>(
      commandTag: ['channel', channelId],
      label: 'channel fetch for $channelId',
      cookielessArgs: buildChannelVideosArgs(
        channelId: channelId,
        limit: limit,
        denoPath: denoPath,
      ),
      cookieArgs: buildChannelVideosArgs(
        channelId: channelId,
        limit: limit,
        denoPath: denoPath,
        browserForCookies: browser,
      ),
      parser: (res) => _parseChannelResult(res, channelId),
    );
  }

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async {
    final results = await searchAll(query, limit: limit);
    return results.videos;
  }

  @override
  Future<SearchResults> searchAll(String query, {int limit = 30}) {
    final denoPath = _denoBinary();
    final trimmed = query.trim();
    return _runWithCookieFallback<SearchResults>(
      commandTag: ['search', 'queryLen=${trimmed.length}'],
      label: 'search (queryLen=${trimmed.length})',
      cookielessArgs: buildSearchArgs(
        query: trimmed,
        limit: limit,
        denoPath: denoPath,
      ),
      cookieArgs: buildSearchArgs(
        query: trimmed,
        limit: limit,
        denoPath: denoPath,
        browserForCookies: browser,
      ),
      parser: _parseRichSearchResult,
    );
  }

  Future<T> _runWithCookieFallback<T>({
    required List<String> commandTag,
    required String label,
    required List<String> cookielessArgs,
    required List<String> cookieArgs,
    required (T?, String?) Function(ProcessResult) parser,
  }) async {
    final cookielessResult = await _runYtDlp(cookielessArgs);
    final (cookielessValue, cookielessError) = parser(cookielessResult);
    if (cookielessValue != null) {
      return cookielessValue;
    }
    if (cookielessResult.exitCode == -1) {
      throw ProcessException(
        'yt-dlp',
        commandTag,
        'cookieless=($cookielessError)',
        -1,
      );
    }

    // Fall back to browser cookies when cookieless fails (e.g. bot check / sign-in).
    final msg =
        '[MYOU_SERVER] Cookieless $label failed ($cookielessError); retrying with $browser cookies...';
    if (logger != null) {
      logger!(msg);
    } else {
      stdout.writeln(msg);
    }
    final cookieResult = await _runYtDlp(cookieArgs);
    final (cookieValue, cookieError) = parser(cookieResult);
    if (cookieValue != null) {
      return cookieValue;
    }

    throw ProcessException(
      'yt-dlp',
      commandTag,
      'cookieless=($cookielessError); cookie_fallback=($cookieError)',
      cookieResult.exitCode != 0 ? cookieResult.exitCode : cookielessResult.exitCode,
    );
  }

  static (Map<String, dynamic>?, String?) _parseManifestResult(ProcessResult result) {
    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String? ?? '').trim();
      return (null, 'exitCode=${result.exitCode}: ${_truncate(_sanitizeStderr(stderrText))}');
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
      final hasPlayable = formats.any((f) {
        if (f is! Map) return false;
        final url = (f['url'] ?? '').toString();
        if (url.isEmpty) return false;
        final ext = (f['ext'] ?? '').toString().toLowerCase();
        final proto = (f['protocol'] ?? '').toString().toLowerCase();
        return ext != 'mhtml' && proto != 'mhtml';
      });
      if (!hasPlayable) {
        return (null, 'no playable formats (storyboard only)');
      }
      return (decoded, null);
    } catch (e) {
      return (null, 'invalid manifest JSON (${e.runtimeType})');
    }
  }

  static (ChannelVideosData?, String?) _parseChannelResult(
    ProcessResult result,
    String channelId,
  ) {
    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String? ?? '').trim();
      return (null, 'exitCode=${result.exitCode}: ${_truncate(_sanitizeStderr(stderrText))}');
    }
    try {
      final stdoutText = result.stdout as String? ?? '';
      return (
        FormatSelector.parseChannelVideosJson(stdoutText, fallbackChannelId: channelId),
        null
      );
    } catch (e) {
      return (null, 'invalid channel JSON (${e.runtimeType})');
    }
  }

  static (SearchResults?, String?) _parseRichSearchResult(ProcessResult result) {
    if (result.exitCode != 0) {
      final stderrText = (result.stderr as String? ?? '').trim();
      return (null, 'exitCode=${result.exitCode}: ${_truncate(_sanitizeStderr(stderrText))}');
    }
    return (FormatSelector.parseSearchNdjson(result.stdout as String? ?? ''), null);
  }

  static final RegExp _urlQueryRegex = RegExp(r'(https?://[^\s?#]+)[?#][^\s]*');

  static String _sanitizeStderr(String value) =>
      value.replaceAllMapped(_urlQueryRegex, (m) => '${m.group(1)}?[redacted]');

  static String _truncate(String value, {int max = 400}) {
    if (value.length <= max) return value;
    return '${value.substring(0, max)}...';
  }
}
