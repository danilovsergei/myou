import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'python_process.dart';
import 'ytdlp_runner.dart';

/// Cached YouTube cookie credentials held in server RAM only.
class YouTubeCookieSnapshot {
  final String cookieHeader;
  final String sapisid;
  final String userAgent;
  final DateTime fetchedAt;

  YouTubeCookieSnapshot({
    required this.cookieHeader,
    required this.sapisid,
    this.userAgent = '',
    DateTime? fetchedAt,
  }) : fetchedAt = fetchedAt ?? DateTime.now();
}

/// Supplies browser cookies for authenticated Innertube requests.
abstract interface class YouTubeCookieProvider {
  Future<YouTubeCookieSnapshot?> getCookies();
}

/// Optional capability for cookie providers that cache snapshots and can
/// re-extract fresh cookies when YouTube rotates session tokens (`PSIDTS`).
abstract interface class RefreshableYouTubeCookieProvider implements YouTubeCookieProvider {
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot});
}

/// Internal authentication failure thrown on 401/403 or `logged_in=0` responses
/// so callers can refresh cookies and retry once.
class InnertubeAuthException implements Exception {
  final String message;
  final int? statusCode;
  const InnertubeAuthException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

/// Transport hook for POSTing JSON payloads to YouTube Innertube endpoints.
typedef InnertubePostTransport = Future<({int statusCode, String body})> Function(
  Uri uri,
  Map<String, String> headers,
  String body,
);

/// Pure-Dart RFC 3174 SHA-1 returning lowercase 40-char hex (used for `SAPISIDHASH`).
String sha1Hex(String input) {
  final src = utf8.encode(input);
  final bitLength = src.length * 8;

  final paddedLength = ((src.length + 9 + 63) ~/ 64) * 64;
  final padded = Uint8List(paddedLength);
  padded.setRange(0, src.length, src);
  padded[src.length] = 0x80;

  final bd = ByteData.sublistView(padded);
  bd.setUint64(paddedLength - 8, bitLength, Endian.big);

  var h0 = 0x67452301;
  var h1 = 0xefcdab89;
  var h2 = 0x98badcfe;
  var h3 = 0x10325476;
  var h4 = 0xc3d2e1f0;
  final w = Uint32List(80);

  int rotl(int x, int n) => ((x << n) | (x >>> (32 - n))) & 0xffffffff;

  for (var offset = 0; offset < paddedLength; offset += 64) {
    for (var i = 0; i < 16; i++) {
      w[i] = bd.getUint32(offset + i * 4, Endian.big);
    }
    for (var i = 16; i < 80; i++) {
      w[i] = rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }

    var a = h0;
    var b = h1;
    var c = h2;
    var d = h3;
    var e = h4;

    for (var i = 0; i < 80; i++) {
      final int f;
      final int k;
      if (i < 20) {
        f = (b & c) | ((~b & 0xffffffff) & d);
        k = 0x5a827999;
      } else if (i < 40) {
        f = b ^ c ^ d;
        k = 0x6ed9eba1;
      } else if (i < 60) {
        f = (b & c) | (b & d) | (c & d);
        k = 0x8f1bbcdc;
      } else {
        f = b ^ c ^ d;
        k = 0xca62c1d6;
      }
      final temp = (rotl(a, 5) + f + e + k + w[i]) & 0xffffffff;
      e = d;
      d = c;
      c = rotl(b, 30);
      b = a;
      a = temp;
    }

    h0 = (h0 + a) & 0xffffffff;
    h1 = (h1 + b) & 0xffffffff;
    h2 = (h2 + c) & 0xffffffff;
    h3 = (h3 + d) & 0xffffffff;
    h4 = (h4 + e) & 0xffffffff;
  }

  String hex32(int v) => v.toRadixString(16).padLeft(8, '0');
  return '${hex32(h0)}${hex32(h1)}${hex32(h2)}${hex32(h3)}${hex32(h4)}';
}

/// Builds the YouTube `Authorization: SAPISIDHASH <ts>_<sha1>` header value.
///
/// Pass [timestampSec] for deterministic RFC/unit-test verification.
String buildSapisidHash(
  String sapisid, {
  int? timestampSec,
  String origin = 'https://www.youtube.com',
}) {
  final ts = timestampSec ?? (DateTime.now().millisecondsSinceEpoch ~/ 1000);
  final digest = sha1Hex('$ts $sapisid $origin');
  return 'SAPISIDHASH ${ts}_$digest';
}

/// Extracts and caches YouTube cookies from the configured browser via `yt_dlp`.
class ProcessYouTubeCookieProvider implements RefreshableYouTubeCookieProvider {
  static const String cookieScript = r'''
import json
import sys
import urllib.request
import zipfile

browser = sys.argv[1]
ytdlp_path = sys.argv[2] if len(sys.argv) > 2 else ''
if ytdlp_path and zipfile.is_zipfile(ytdlp_path):
    sys.path.insert(0, ytdlp_path)

from yt_dlp import YoutubeDL

class _SilentLogger:
    def debug(self, msg): pass
    def info(self, msg): pass
    def warning(self, msg): pass
    def error(self, msg): pass

opts = {
    'cookiesfrombrowser': (browser,),
    'quiet': True,
    'no_warnings': True,
    'logger': _SilentLogger(),
}

with YoutubeDL(opts) as ydl:
    req = urllib.request.Request('https://www.youtube.com/youtubei/v1/next?prettyPrint=false')
    ydl.cookiejar.add_cookie_header(req)
    cookie_header = req.get_header('Cookie') or ''
    user_agent = (ydl.params.get('http_headers') or {}).get('User-Agent') or ''

sapisid = ''
for part in cookie_header.split(';'):
    k, _, v = part.strip().partition('=')
    if k == 'SAPISID':
        sapisid = v
        break
    if k == '__Secure-3PAPISID' and not sapisid:
        sapisid = v

print(json.dumps({
    'cookieHeader': cookie_header,
    'sapisid': sapisid,
    'userAgent': user_agent,
}))
''';

  final String browser;
  final String? ytdlpPath;
  final String? pythonPath;
  final ProcessRunnerFn? processRunner;
  final Duration ttl;
  final Duration failureCooldown;
  final Duration timeout;
  final void Function(String)? logger;

  YouTubeCookieSnapshot? _cached;
  DateTime? _lastFailureAt;
  Future<YouTubeCookieSnapshot?>? _inFlight;
  bool _inFlightIsRefresh = false;
  int _generation = 0;

  ProcessYouTubeCookieProvider({
    this.browser = 'chrome',
    this.ytdlpPath,
    this.pythonPath,
    this.processRunner,
    this.ttl = const Duration(minutes: 15),
    this.failureCooldown = const Duration(minutes: 2),
    this.timeout = const Duration(seconds: 20),
    this.logger,
  });

  @override
  Future<YouTubeCookieSnapshot?> getCookies() => _getCookies(isRefresh: false);

  Future<YouTubeCookieSnapshot?> _getCookies({required bool isRefresh}) {
    final now = DateTime.now();
    final cached = _cached;
    if (cached != null && now.difference(cached.fetchedAt) < ttl) {
      return Future.value(cached);
    }
    final lastFailure = _lastFailureAt;
    if (lastFailure != null && now.difference(lastFailure) < failureCooldown) {
      return Future.value(null);
    }
    final existing = _inFlight;
    if (existing != null) return existing;

    final gen = _generation;
    late final Future<YouTubeCookieSnapshot?> future;
    future = _fetchSnapshot().then((result) {
      if (gen == _generation) {
        if (result != null) {
          _cached = result;
          _lastFailureAt = null;
        } else {
          _lastFailureAt = DateTime.now();
        }
      }
      return result;
    }).whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
        _inFlightIsRefresh = false;
      }
    });
    _inFlight = future;
    _inFlightIsRefresh = isRefresh;
    return future;
  }

  @override
  Future<YouTubeCookieSnapshot?> refreshCookies({YouTubeCookieSnapshot? staleSnapshot}) async {
    final cached = _cached;
    if (staleSnapshot != null &&
        cached != null &&
        !identical(cached, staleSnapshot) &&
        DateTime.now().difference(cached.fetchedAt) < ttl) {
      return cached;
    }
    if (staleSnapshot != null && cached == null && _inFlight != null && _inFlightIsRefresh) {
      return _inFlight!;
    }
    final lastFailure = _lastFailureAt;
    if (staleSnapshot != null &&
        lastFailure != null &&
        DateTime.now().difference(lastFailure) < failureCooldown &&
        !lastFailure.isBefore(staleSnapshot.fetchedAt)) {
      return null;
    }
    _generation++;
    _inFlight = null;
    _inFlightIsRefresh = false;
    final isExpired = cached != null && DateTime.now().difference(cached.fetchedAt) >= ttl;
    if (staleSnapshot == null || identical(cached, staleSnapshot) || isExpired) {
      _cached = null;
    }
    _lastFailureAt = null;
    return _getCookies(isRefresh: true);
  }

  Future<ProcessResult> _runPython(String exe, List<String> args) => runProcessWithTimeout(
        exe,
        args,
        timeout: timeout,
        override: processRunner,
      );

  Future<YouTubeCookieSnapshot?> _fetchSnapshot() async {
    final resolvedYtDlp = ProcessYtDlpRunner.resolveDefaultYtDlpPath(customPath: ytdlpPath);
    final exe = resolvePythonExecutable(
      pythonPath: pythonPath,
      ytdlpPath: resolvedYtDlp,
    );
    final ProcessResult result;
    try {
      result = await _runPython(exe, ['-c', cookieScript, browser, resolvedYtDlp ?? '']);
    } catch (e) {
      logger?.call('[COOKIES] Cookie extract launch failed (${e.runtimeType})');
      return null;
    }
    if (result.exitCode != 0) {
      logger?.call('[COOKIES] Cookie extract failed (exitCode=${result.exitCode})');
      return null;
    }
    try {
      final decoded = jsonDecode((result.stdout as String? ?? '').trim());
      if (decoded is! Map<String, dynamic>) {
        logger?.call('[COOKIES] Cookie extract returned non-object JSON');
        return null;
      }
      final cookieHeader = (decoded['cookieHeader'] ?? '').toString();
      if (cookieHeader.isEmpty) return null;
      return YouTubeCookieSnapshot(
        cookieHeader: cookieHeader,
        sapisid: (decoded['sapisid'] ?? '').toString(),
        userAgent: (decoded['userAgent'] ?? '').toString(),
      );
    } catch (e) {
      // Never log raw stdout since it may contain cookie values.
      logger?.call('[COOKIES] Invalid cookie JSON (${e.runtimeType})');
      return null;
    }
  }
}
