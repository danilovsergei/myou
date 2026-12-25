import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import 'browse_cache.dart';
import 'http_client_utils.dart';
import 'innertube_auth.dart';
import 'myou_server_config.dart';

typedef UpstreamSubtitleTrack = ({String id, String ext, Uri uri});

/// Extracts subtitle track metadata from yt-dlp manifests and fetches/caches
/// parsed cues from YouTube timedtext endpoints.
class SubtitleService {
  static const Duration _cacheTtl = Duration(hours: 2);
  static const int _maxCacheEntries = 60;
  static const int maxSubtitleBytes = 4 * 1024 * 1024;
  static const Duration fetchTimeout = Duration(seconds: 12);

  static final RegExp _trackIdRegex = RegExp(r'^(manual|auto|translate):[A-Za-z0-9_-]{1,32}$');
  static final RegExp _vttTimingRegex = RegExp(
    r'^(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{3})\s*-->\s*(?:(\d+):)?(\d{1,2}):(\d{2})[.,](\d{3})',
  );
  static final RegExp _vttTagRegex = RegExp(r'<[^>]*>');
  static final RegExp _numericEntityRegex = RegExp(r'&#(x?[0-9a-fA-F]+);');

  final HttpClient _httpClient = HttpClient()
    ..idleTimeout = const Duration(seconds: 30)
    ..connectionTimeout = const Duration(seconds: 8);
  final EpochTtlCache<String, List<SubtitleCue>> _cueCache = EpochTtlCache(
    defaultTtl: _cacheTtl,
    maxEntries: _maxCacheEntries,
  );
  final YouTubeCookieProvider? cookieProvider;
  final void Function(String)? log;

  SubtitleService({this.cookieProvider, this.log});

  void close() {
    _httpClient.close(force: true);
  }

  void evictVideo(String videoId) {
    _cueCache.invalidateWhere((k) => k.startsWith('$videoId:'));
  }

  static bool isValidTrackId(String id) => _trackIdRegex.hasMatch(id);

  /// Restricts browser `Cookie` headers strictly to HTTPS YouTube origins (default port)
  /// or hosts explicitly configured in [extraAllowedHosts].
  static bool canSendCookiesToHost(Uri uri, Set<String> extraAllowedHosts) {
    final host = uri.host.toLowerCase();
    if (host.isEmpty) return false;
    if (extraAllowedHosts.any((h) => h.toLowerCase() == host)) {
      return uri.scheme == 'http' || uri.scheme == 'https';
    }
    if (host == 'youtube.com' || host.endsWith('.youtube.com')) {
      return uri.scheme == 'https' && (!uri.hasPort || uri.port == 443);
    }
    return false;
  }

  static bool _isSupportedSubtitleEntry(Map<String, dynamic> entry) {
    final url = (entry['url'] ?? '').toString().trim();
    if (url.isEmpty || url.contains('hls_timedtext_playlist')) return false;
    final ext = (entry['ext'] ?? '').toString().toLowerCase().trim();
    return ext == 'json3' || ext == 'vtt';
  }

  static ({String ext, Uri uri, String label})? _pickBestFormat(List<dynamic> rawEntries) {
    Map<String, dynamic>? json3;
    Map<String, dynamic>? vtt;
    for (final raw in rawEntries) {
      if (raw is! Map<String, dynamic> || !_isSupportedSubtitleEntry(raw)) continue;
      final ext = (raw['ext'] ?? '').toString().toLowerCase().trim();
      if (ext == 'json3' && json3 == null) {
        json3 = raw;
      } else if (ext == 'vtt' && vtt == null) {
        vtt = raw;
      }
    }
    final chosen = json3 ?? vtt;
    if (chosen == null) return null;
    final uri = Uri.tryParse((chosen['url'] ?? '').toString().trim());
    if (uri == null || uri.host.isEmpty) return null;
    final ext = (chosen['ext'] ?? '').toString().toLowerCase().trim();
    final label = (chosen['name'] ?? '').toString().trim();
    return (ext: ext, uri: uri, label: label);
  }

  static String _normalizeAutoLang(String rawKey) =>
      rawKey.endsWith('-orig') ? rawKey.substring(0, rawKey.length - 5) : rawKey;

  static String _stripOriginalSuffix(String label) =>
      label.replaceFirst(RegExp(r'\s*\(Original\)\s*$', caseSensitive: false), '').trim();

  static String _proxyUrl(String baseUrl, String videoId, String trackId) =>
      '$baseUrl/api/subtitles/$videoId?id=${Uri.encodeQueryComponent(trackId)}';

  static bool _isLiveManifest(Map<String, dynamic> manifest) =>
      manifest['is_live'] == true || manifest['live_status'] == 'is_live';

  static bool _isValidLangKey(String lang) =>
      lang.isNotEmpty && lang != 'live_chat' && RegExp(r'^[A-Za-z0-9_-]{1,32}$').hasMatch(lang);

  /// Extracts manual, original auto-generated, and auto-translated subtitle tracks
  /// in deterministic order matching the YouTube client menu.
  static List<SubtitleTrackOption> extractSubtitleTracks({
    required String videoId,
    required Map<String, dynamic> manifest,
    required String baseUrl,
  }) {
    if (_isLiveManifest(manifest)) return const [];

    final manual = <SubtitleTrackOption>[];
    final rawSubs = manifest['subtitles'];
    if (rawSubs is Map) {
      for (final entry in rawSubs.entries) {
        final lang = entry.key.toString().trim();
        if (!_isValidLangKey(lang) || entry.value is! List) continue;
        final best = _pickBestFormat(entry.value as List<dynamic>);
        if (best == null) continue;
        final id = 'manual:$lang';
        manual.add(
          SubtitleTrackOption(
            id: id,
            language: lang,
            label: best.label.isNotEmpty ? best.label : lang,
            url: _proxyUrl(baseUrl, videoId, id),
            kind: SubtitleTrackKind.manual,
          ),
        );
      }
    }
    manual.sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

    final autoOrig = <String, SubtitleTrackOption>{};
    final autoTranslated = <String, SubtitleTrackOption>{};
    final rawAuto = manifest['automatic_captions'];
    if (rawAuto is Map) {
      for (final entry in rawAuto.entries) {
        final rawKey = entry.key.toString().trim();
        if (!_isValidLangKey(rawKey) || entry.value is! List) continue;
        final best = _pickBestFormat(entry.value as List<dynamic>);
        if (best == null) continue;
        final isTranslated = best.uri.queryParameters.containsKey('tlang');
        if (isTranslated) {
          final id = 'translate:$rawKey';
          autoTranslated.putIfAbsent(
            rawKey,
            () => SubtitleTrackOption(
              id: id,
              language: rawKey,
              label: best.label.isNotEmpty ? best.label : rawKey,
              url: _proxyUrl(baseUrl, videoId, id),
              kind: SubtitleTrackKind.autoTranslated,
            ),
          );
        } else {
          final lang = _normalizeAutoLang(rawKey);
          final id = 'auto:$lang';
          final cleanedLabel = _stripOriginalSuffix(best.label);
          final existing = autoOrig[lang];
          final preferThis = existing == null || rawKey.endsWith('-orig');
          if (preferThis) {
            autoOrig[lang] = SubtitleTrackOption(
              id: id,
              language: lang,
              label: cleanedLabel.isNotEmpty ? cleanedLabel : (existing?.label ?? lang),
              url: _proxyUrl(baseUrl, videoId, id),
              kind: SubtitleTrackKind.autoGenerated,
            );
          }
        }
      }
    }

    final sortedAuto = autoOrig.values.toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    final sortedTranslated = autoTranslated.values.toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));

    return [...manual, ...sortedAuto, ...sortedTranslated];
  }

  /// Resolves the upstream subtitle URI and format for a validated [trackId] inside [manifest].
  static UpstreamSubtitleTrack? findUpstreamTrack(
    Map<String, dynamic> manifest,
    String trackId,
  ) {
    if (_isLiveManifest(manifest) || !isValidTrackId(trackId)) return null;
    final sep = trackId.indexOf(':');
    final kind = trackId.substring(0, sep);
    final lang = trackId.substring(sep + 1);
    if (lang == 'live_chat') return null;

    if (kind == 'manual') {
      final rawSubs = manifest['subtitles'];
      if (rawSubs is! Map || rawSubs[lang] is! List) return null;
      final best = _pickBestFormat(rawSubs[lang] as List<dynamic>);
      return best == null ? null : (id: trackId, ext: best.ext, uri: best.uri);
    }

    final rawAuto = manifest['automatic_captions'];
    if (rawAuto is! Map) return null;
    if (kind == 'auto') {
      final origEntries = rawAuto['$lang-orig'];
      if (origEntries is List) {
        final best = _pickBestFormat(origEntries);
        if (best != null && !best.uri.queryParameters.containsKey('tlang')) {
          return (id: trackId, ext: best.ext, uri: best.uri);
        }
      }
      final plainEntries = rawAuto[lang];
      if (plainEntries is List) {
        final best = _pickBestFormat(plainEntries);
        if (best != null && !best.uri.queryParameters.containsKey('tlang')) {
          return (id: trackId, ext: best.ext, uri: best.uri);
        }
      }
      return null;
    }

    // kind == 'translate'
    final translatedEntries = rawAuto[lang];
    if (translatedEntries is! List) return null;
    final best = _pickBestFormat(translatedEntries);
    if (best == null || !best.uri.queryParameters.containsKey('tlang')) return null;
    return (id: trackId, ext: best.ext, uri: best.uri);
  }

  Future<String?> _loadCookieHeader() async {
    final provider = cookieProvider;
    if (provider == null) return null;
    try {
      final snapshot = await provider.getCookies();
      final header = snapshot?.cookieHeader.trim() ?? '';
      return header.isNotEmpty ? header : null;
    } catch (e) {
      log?.call('[SUBS] Cookie extraction failed: ${e.runtimeType}: ${formatSafeUpstreamError(e)}');
      return null;
    }
  }

  Future<({int statusCode, String? body})> _fetchUpstreamBody({
    required UpstreamSubtitleTrack upstream,
    required Set<String> extraAllowedHosts,
    required DateTime deadline,
    required String? cookieHeader,
  }) async {
    final opened = await openValidatedUpstreamWithRedirects(
      initialUri: upstream.uri,
      extraAllowedHosts: extraAllowedHosts,
      open: (uri) => sendHttpRequestWithTimeout(
        _httpClient,
        'GET',
        uri,
        timeout: remainingUntil(deadline, message: 'subtitle request timed out'),
        timeoutMessage: 'subtitle request timed out',
        configure: (req) {
          req.followRedirects = false;
          req.headers.set(HttpHeaders.userAgentHeader, kDesktopUserAgent);
          req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          if (cookieHeader != null &&
              cookieHeader.isNotEmpty &&
              canSendCookiesToHost(uri, extraAllowedHosts)) {
            req.headers.set(HttpHeaders.cookieHeader, cookieHeader);
          }
        },
      ),
    );
    if (opened.resp.statusCode != HttpStatus.ok) {
      final status = opened.resp.statusCode;
      await cancelHttpResponse(opened.resp);
      return (statusCode: status, body: null);
    }
    final body = await readUtf8StreamWithTimeout(
      opened.resp,
      fetchTimeout,
      deadline: deadline,
      timeoutMessage: 'subtitle response timed out',
      maxBytes: maxSubtitleBytes,
    );
    return (statusCode: HttpStatus.ok, body: body);
  }

  /// Fetches and caches parsed subtitle cues for [trackId], or returns `null` if
  /// the track does not exist in [manifest].
  ///
  /// Callers that already resolved [upstream] via [findUpstreamTrack] can pass it
  /// to avoid repeating manifest lookup.
  Future<({List<SubtitleCue> cues, bool cached})?> fetchCues({
    required String videoId,
    required String trackId,
    required Map<String, dynamic> manifest,
    required Set<String> extraAllowedHosts,
    UpstreamSubtitleTrack? upstream,
  }) async {
    final resolved = upstream ?? findUpstreamTrack(manifest, trackId);
    if (resolved == null) return null;

    final cacheKey = '$videoId:$trackId';
    final result = await _cueCache.getOrFetch(
      key: cacheKey,
      forceRefresh: false,
      fetch: () async {
        final deadline = DateTime.now().add(fetchTimeout);
        final isTranslated = trackId.startsWith('translate:');
        String? usedCookie = isTranslated ? await _loadCookieHeader() : null;
        var resp = await _fetchUpstreamBody(
          upstream: resolved,
          extraAllowedHosts: extraAllowedHosts,
          deadline: deadline,
          cookieHeader: usedCookie,
        );
        // YouTube rate-limits cookieless timedtext (especially tlang=) with HTTP 429.
        if (resp.statusCode == HttpStatus.tooManyRequests &&
            usedCookie == null &&
            cookieProvider != null) {
          final cookieHeader = await _loadCookieHeader();
          if (cookieHeader != null) {
            resp = await _fetchUpstreamBody(
              upstream: resolved,
              extraAllowedHosts: extraAllowedHosts,
              deadline: deadline,
              cookieHeader: cookieHeader,
            );
          }
        }
        if (resp.statusCode != HttpStatus.ok || resp.body == null) {
          throw HttpException('subtitle upstream HTTP ${resp.statusCode}');
        }
        return resolved.ext == 'vtt' ? parseWebVtt(resp.body!) : parseJson3(resp.body!);
      },
    );
    return (cues: result.entry.value, cached: result.cached);
  }

  /// Parses YouTube timedtext `json3` payloads (manual and rolling ASR).
  static List<SubtitleCue> parseJson3(String rawJson) {
    final decoded = jsonDecode(rawJson);
    if (decoded is! Map) {
      throw const FormatException('Invalid json3 subtitle payload');
    }
    final events = decoded['events'];
    if (events is! List) return const [];

    final rawCues = <({int startMs, int? durationMs, String text})>[];
    for (final ev in events) {
      if (ev is! Map) continue;
      final segs = ev['segs'];
      if (segs is! List || segs.isEmpty) continue;
      final buffer = StringBuffer();
      for (final seg in segs) {
        if (seg is Map && seg['utf8'] != null) {
          buffer.write(seg['utf8'].toString());
        }
      }
      final text = buffer.toString().replaceAll('\r\n', '\n').trim();
      if (text.isEmpty) continue;
      final rawStart = ev['tStartMs'] is num ? (ev['tStartMs'] as num).toInt() : 0;
      final startMs = rawStart < 0 ? 0 : rawStart;
      final rawDur = ev['dDurationMs'] is num ? (ev['dDurationMs'] as num).toInt() : null;
      final durationMs = (rawDur != null && rawDur > 0) ? rawDur : null;
      rawCues.add((startMs: startMs, durationMs: durationMs, text: text));
    }

    rawCues.sort((a, b) => a.startMs.compareTo(b.startMs));
    final cues = <SubtitleCue>[];
    for (var i = 0; i < rawCues.length; i++) {
      final item = rawCues[i];
      int endMs;
      if (item.durationMs != null) {
        endMs = item.startMs + item.durationMs!;
      } else if (i + 1 < rawCues.length) {
        final nextStart = rawCues[i + 1].startMs;
        final capped = item.startMs + 5000;
        endMs = nextStart > item.startMs ? (nextStart < capped ? nextStart : capped) : capped;
      } else {
        endMs = item.startMs + 3000;
      }
      cues.add(SubtitleCue(startMs: item.startMs, endMs: endMs, text: item.text));
    }
    return cues;
  }

  /// Parses WebVTT subtitles, stripping inline tags and decoding common HTML entities.
  static List<SubtitleCue> parseWebVtt(String rawVtt) {
    final normalized = rawVtt.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final cues = <SubtitleCue>[];

    var i = 0;
    while (i < lines.length) {
      final line = lines[i].trim();
      if (line == 'NOTE' || line.startsWith('NOTE ')) {
        i++;
        while (i < lines.length && lines[i].trim().isNotEmpty) {
          i++;
        }
        continue;
      }
      final match = _vttTimingRegex.firstMatch(line);
      if (match == null) {
        i++;
        continue;
      }
      final startMs =
          _vttTimestampMs(match.group(1), match.group(2)!, match.group(3)!, match.group(4)!);
      final endMs =
          _vttTimestampMs(match.group(5), match.group(6)!, match.group(7)!, match.group(8)!);
      i++;
      final textLines = <String>[];
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        final cleaned = _decodeHtmlEntities(lines[i].replaceAll(_vttTagRegex, '')).trim();
        if (cleaned.isNotEmpty) {
          textLines.add(cleaned);
        }
        i++;
      }
      if (textLines.isNotEmpty && endMs > startMs) {
        cues.add(SubtitleCue(startMs: startMs, endMs: endMs, text: textLines.join('\n')));
      }
    }

    cues.sort((a, b) => a.startMs.compareTo(b.startMs));
    return cues;
  }

  static int _vttTimestampMs(String? hours, String minutes, String seconds, String millis) {
    final h = hours != null ? int.parse(hours) : 0;
    final m = int.parse(minutes);
    final s = int.parse(seconds);
    final ms = int.parse(millis);
    return (((h * 60) + m) * 60 + s) * 1000 + ms;
  }

  static String _decodeHtmlEntities(String input) {
    return input
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&apos;', "'")
        .replaceAll('&#39;', "'")
        .replaceAllMapped(_numericEntityRegex, (m) {
      final raw = m.group(1)!;
      final code = raw.startsWith('x') || raw.startsWith('X')
          ? int.tryParse(raw.substring(1), radix: 16)
          : int.tryParse(raw);
      return (code != null && code > 0 && code <= 0x10FFFF && !(code >= 0xD800 && code <= 0xDFFF))
          ? String.fromCharCode(code)
          : m.group(0)!;
    }).replaceAll('&amp;', '&');
  }
}
