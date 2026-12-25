import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'http_client_utils.dart';
import 'myou_server_config.dart';
import 'python_process.dart' as py;
import 'ytdlp_runner.dart';

/// Allowed lifecycle event names for `POST /api/watch-progress/<videoId>`.
class WatchProgressEvent {
  static const String start = 'start';
  static const String progress = 'progress';
  static const String pause = 'pause';
  static const String seek = 'seek';
  static const String ended = 'ended';
  static const String exit = 'exit';

  static const Set<String> all = {start, progress, pause, seek, ended, exit};
}

/// Validated watch-progress update submitted by the client.
class WatchProgressUpdate {
  static final RegExp _sessionIdRegex = RegExp(r'^[A-Za-z0-9._-]{1,64}$');

  final String videoId;
  final String sessionId;
  final String event;
  final double st;
  final double et;
  final double positionSec;
  final double durationSec;
  final bool isLive;

  const WatchProgressUpdate({
    required this.videoId,
    required this.sessionId,
    required this.event,
    required this.st,
    required this.et,
    required this.positionSec,
    this.durationSec = 0,
    this.isLive = false,
  });

  factory WatchProgressUpdate.fromJson(String videoId, Map<String, dynamic> json) {
    final sessionId = (json['sessionId'] ?? '').toString().trim();
    if (!_sessionIdRegex.hasMatch(sessionId)) {
      throw const FormatException('invalid or missing sessionId');
    }

    final event = (json['event'] ?? '').toString().trim();
    if (!WatchProgressEvent.all.contains(event)) {
      throw FormatException('unknown event: $event');
    }

    final positionSec = _readNonNegativeDouble(json, 'positionSec', defaultValue: 0);
    final durationSec = _readNonNegativeDouble(json, 'durationSec', defaultValue: 0);
    final st =
        json.containsKey('st') && json['st'] != null ? _readNonNegativeDouble(json, 'st') : 0.0;
    final et = json.containsKey('et') && json['et'] != null
        ? _readNonNegativeDouble(json, 'et')
        : positionSec;
    if (et < st) {
      throw const FormatException('et must be >= st');
    }

    final isLive = json['isLive'] == true;
    return WatchProgressUpdate(
      videoId: videoId,
      sessionId: sessionId,
      event: event,
      st: st,
      et: et,
      positionSec: positionSec,
      durationSec: durationSec,
      isLive: isLive,
    );
  }

  static double _readNonNegativeDouble(
    Map<String, dynamic> json,
    String key, {
    double? defaultValue,
  }) {
    final raw = json[key];
    if (raw == null) {
      if (defaultValue != null) return defaultValue;
      throw FormatException('missing $key');
    }
    if (raw is! num || !raw.isFinite || raw < 0) {
      throw FormatException('invalid $key');
    }
    return raw.toDouble();
  }
}

/// Authenticated YouTube playbackTracking session held in server RAM only.
class YouTubeWatchSession {
  final String videoId;
  final String playbackUrl;
  final String watchtimeUrl;
  final String cookieHeader;
  final String userAgent;
  final String cpn;
  final double lengthSec;
  bool playbackPingSent;
  final DateTime createdAt;
  DateTime lastUsedAt;

  YouTubeWatchSession({
    required this.videoId,
    required this.playbackUrl,
    required this.watchtimeUrl,
    required this.cookieHeader,
    required this.userAgent,
    required this.cpn,
    required this.lengthSec,
    this.playbackPingSent = false,
    DateTime? createdAt,
    DateTime? lastUsedAt,
  })  : createdAt = createdAt ?? DateTime.now(),
        lastUsedAt = lastUsedAt ?? DateTime.now();
}

/// Extracts an authenticated YouTube playbackTracking session for a video.
abstract interface class WatchSessionExtractor {
  Future<YouTubeWatchSession?> extractWatchSession(String videoId);
}

/// Sends an HTTP GET tracking ping and returns the upstream HTTP status code.
typedef WatchPingTransport = Future<int> Function(Uri uri, Map<String, String> headers);

/// Runs a small Python helper that reuses the installed `yt_dlp` package and
/// browser cookies to extract `playbackTracking` URLs and auth cookies once per session.
class ProcessWatchSessionExtractor implements WatchSessionExtractor {
  static const String extractorScript = r'''
import json
import random
import sys
import urllib.parse
import urllib.request
import zipfile

ytdlp_path = sys.argv[3] if len(sys.argv) > 3 else ''
if ytdlp_path and zipfile.is_zipfile(ytdlp_path):
    sys.path.insert(0, ytdlp_path)

from yt_dlp import YoutubeDL
from yt_dlp.extractor.youtube._video import YoutubeIE
from yt_dlp.utils import get_first, url_or_none

class _SilentLogger:
    def debug(self, msg): pass
    def info(self, msg): pass
    def warning(self, msg): pass
    def error(self, msg): pass

browser = sys.argv[1]
video_id = sys.argv[2]
captured = {}
orig_mark_watched = YoutubeIE._mark_watched

def _capture_mark_watched(self, vid, player_responses):
    captured['playbackUrl'] = get_first(
        player_responses, ('playbackTracking', 'videostatsPlaybackUrl', 'baseUrl'),
        expected_type=url_or_none) or ''
    captured['watchtimeUrl'] = get_first(
        player_responses, ('playbackTracking', 'videostatsWatchtimeUrl', 'baseUrl'),
        expected_type=url_or_none) or ''

opts = {
    'cookiesfrombrowser': (browser,),
    'skip_download': True,
    'simulate': True,
    'mark_watched': True,
    'quiet': True,
    'no_warnings': True,
    'ignore_no_formats_error': True,
    'logger': _SilentLogger(),
    'extractor_args': {'youtube': {'skip': ['dash', 'hls', 'translated_subs']}},
}

YoutubeIE._mark_watched = _capture_mark_watched
try:
    with YoutubeDL(opts) as ydl:
        ydl.extract_info(f'https://www.youtube.com/watch?v={video_id}', download=False)
        watchtime_url = captured.get('watchtimeUrl') or ''
        playback_url = captured.get('playbackUrl') or ''
        target_url = watchtime_url or playback_url
        cookie_header = ''
        if target_url:
            req = urllib.request.Request(target_url)
            ydl.cookiejar.add_cookie_header(req)
            cookie_header = req.get_header('Cookie') or ''
        user_agent = (ydl.params.get('http_headers') or {}).get('User-Agent') or ''
finally:
    YoutubeIE._mark_watched = orig_mark_watched

length_sec = 0.0
for candidate in (watchtime_url, playback_url):
    if candidate:
        qs = urllib.parse.parse_qs(urllib.parse.urlparse(candidate).query)
        raw_len = (qs.get('len') or [None])[0]
        if raw_len:
            try:
                length_sec = float(raw_len)
                break
            except ValueError:
                pass

alphabet = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_'
cpn = ''.join(alphabet[random.randint(0, 255) & 63] for _ in range(16))

print(json.dumps({
    'playbackUrl': playback_url,
    'watchtimeUrl': watchtime_url,
    'cookieHeader': cookie_header,
    'userAgent': user_agent,
    'cpn': cpn,
    'lengthSec': length_sec,
}))
''';

  final String browser;
  final String? ytdlpPath;
  final String? pythonPath;
  final ProcessRunnerFn? processRunner;
  final Duration timeout;
  final void Function(String)? logger;

  ProcessWatchSessionExtractor({
    this.browser = 'chrome',
    this.ytdlpPath,
    this.pythonPath,
    this.processRunner,
    this.timeout = const Duration(seconds: 30),
    this.logger,
  });

  String? _resolveYtDlpPath() {
    return ProcessYtDlpRunner.resolveDefaultYtDlpPath(customPath: ytdlpPath);
  }

  Future<ProcessResult> _runPython(String exe, List<String> args) => py.runProcessWithTimeout(
        exe,
        args,
        timeout: timeout,
        override: processRunner,
      );

  @override
  Future<YouTubeWatchSession?> extractWatchSession(String videoId) async {
    final resolvedYtDlp = _resolveYtDlpPath();
    final exe = py.resolvePythonExecutable(
      pythonPath: pythonPath,
      ytdlpPath: resolvedYtDlp,
    );
    final args = ['-c', extractorScript, browser, videoId, resolvedYtDlp ?? ''];
    final ProcessResult result;
    try {
      result = await _runPython(exe, args);
    } catch (e) {
      logger?.call('[WATCH] Session extract launch failed for $videoId (${e.runtimeType})');
      return null;
    }
    if (result.exitCode != 0) {
      logger?.call('[WATCH] Session extract failed for $videoId (exitCode=${result.exitCode})');
      return null;
    }

    try {
      final raw = (result.stdout as String? ?? '').trim();
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        logger?.call('[WATCH] Session extract returned non-object JSON for $videoId');
        return null;
      }
      final playbackUrl = (decoded['playbackUrl'] ?? '').toString();
      final watchtimeUrl = (decoded['watchtimeUrl'] ?? '').toString();
      final cookieHeader = (decoded['cookieHeader'] ?? '').toString();
      final userAgent = (decoded['userAgent'] ?? '').toString();
      final cpn = (decoded['cpn'] ?? '').toString();
      final lengthRaw = decoded['lengthSec'];
      final lengthSec =
          (lengthRaw is num && lengthRaw.isFinite && lengthRaw > 0) ? lengthRaw.toDouble() : 0.0;

      if (playbackUrl.isEmpty && watchtimeUrl.isEmpty) {
        logger?.call('[WATCH] No playbackTracking URLs found for $videoId');
        return null;
      }
      return YouTubeWatchSession(
        videoId: videoId,
        playbackUrl: playbackUrl,
        watchtimeUrl: watchtimeUrl,
        cookieHeader: cookieHeader,
        userAgent: userAgent,
        cpn: cpn,
        lengthSec: lengthSec,
      );
    } catch (e) {
      // Never log raw stdout since it may contain cookie headers.
      logger?.call('[WATCH] Invalid session JSON for $videoId (${e.runtimeType})');
      return null;
    }
  }
}

class WatchProgressReporter {
  final WatchSessionExtractor extractor;
  final WatchPingTransport? _pingTransport;
  final HttpClient? _httpClient;
  final bool _ownsHttpClient;
  var _closed = false;
  void Function()? _onReported;
  final void Function(String)? logger;
  final Duration sessionTtl;
  final int maxSessions;
  final int maxConcurrentExtractions;

  final Map<String, YouTubeWatchSession> _sessions = {};
  final Map<String, Future<void>> _sessionQueues = {};
  int _activeExtractions = 0;
  final List<Completer<void>> _extractionWaiters = [];

  WatchProgressReporter({
    required this.extractor,
    WatchPingTransport? pingTransport,
    HttpClient? httpClient,
    void Function()? onReported,
    this.logger,
    this.sessionTtl = const Duration(hours: 3),
    this.maxSessions = 64,
    this.maxConcurrentExtractions = 3,
  })  : _onReported = onReported,
        _pingTransport = pingTransport,
        _ownsHttpClient = pingTransport == null && httpClient == null,
        _httpClient = pingTransport == null
            ? (httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10)))
            : null {
    if (maxSessions <= 0) {
      throw ArgumentError.value(maxSessions, 'maxSessions', 'must be positive');
    }
    if (maxConcurrentExtractions <= 0) {
      throw ArgumentError.value(
        maxConcurrentExtractions,
        'maxConcurrentExtractions',
        'must be positive',
      );
    }
  }

  /// Registers a callback invoked after a successful upstream ping if none was set at construction.
  void setOnReportedIfUnset(void Function() callback) {
    _onReported ??= callback;
  }

  /// Only permits HTTPS (default port 443) requests to `youtube.com` or its subdomains before attaching cookies.
  static bool isAllowedTrackingUri(Uri uri) {
    if (uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    return host == 'youtube.com' || host.endsWith('.youtube.com');
  }

  static Uri? buildPlaybackPingUri(YouTubeWatchSession session, WatchProgressUpdate update) {
    if (session.playbackUrl.isEmpty) return null;
    final base = Uri.tryParse(session.playbackUrl);
    if (base == null || !isAllowedTrackingUri(base)) return null;
    final params = Map<String, String>.from(base.queryParameters);
    params['ver'] = '2';
    params['cpn'] = session.cpn;
    params['el'] = 'detailpage';
    params['cmt'] = update.positionSec.toStringAsFixed(1);
    return base.replace(queryParameters: params);
  }

  static Uri? buildWatchtimePingUri(YouTubeWatchSession session, WatchProgressUpdate update) {
    if (session.watchtimeUrl.isEmpty) return null;
    final base = Uri.tryParse(session.watchtimeUrl);
    if (base == null || !isAllowedTrackingUri(base)) return null;

    var st = update.st;
    var et = update.et;
    var cmt = update.positionSec;
    final isEnded = update.event == WatchProgressEvent.ended;
    final isExit = update.event == WatchProgressEvent.exit;
    final isPausedState = isEnded ||
        isExit ||
        update.event == WatchProgressEvent.pause ||
        update.event == WatchProgressEvent.seek;

    if (isEnded && !update.isLive && session.lengthSec > 1) {
      final cap = session.lengthSec - 1;
      if (et > cap) et = cap;
      if (cmt > cap) cmt = cap;
      if (st > et) st = et;
    }

    final params = Map<String, String>.from(base.queryParameters);
    params['ver'] = '2';
    params['cpn'] = session.cpn;
    params['el'] = 'detailpage';
    params['st'] = st.toStringAsFixed(1);
    params['et'] = et.toStringAsFixed(1);
    params['cmt'] = cmt.toStringAsFixed(1);
    params['state'] = isPausedState ? 'paused' : 'playing';
    if (isEnded || isExit) {
      params['final'] = '1';
    }
    return base.replace(queryParameters: params);
  }

  Future<T> _withExtractionSlot<T>(Future<T> Function() action) async {
    if (_activeExtractions >= maxConcurrentExtractions || _extractionWaiters.isNotEmpty) {
      final waiter = Completer<void>();
      _extractionWaiters.add(waiter);
      await waiter.future;
    } else {
      _activeExtractions++;
    }
    try {
      return await action();
    } finally {
      if (_extractionWaiters.isNotEmpty) {
        _extractionWaiters.removeAt(0).complete();
      } else if (_activeExtractions > 0) {
        _activeExtractions--;
      }
    }
  }

  Future<void> handleUpdate(WatchProgressUpdate update) {
    if (_closed) return Future<void>.value();
    final key = '${update.videoId}:${update.sessionId}';
    final maxQueues = maxSessions * 2;
    if (!_sessionQueues.containsKey(key) && _sessionQueues.length >= maxQueues) {
      logger?.call('[WATCH] Dropping update for $key: session queue saturated ($maxQueues)');
      return Future<void>.value();
    }
    final previous = _sessionQueues[key] ?? Future<void>.value();
    late final Future<void> current;
    current = previous.then((_) => _processUpdate(key, update)).catchError((Object e) {
      logger?.call('[WATCH] Unhandled error for $key: ${formatSafeUpstreamError(e)}');
    }).whenComplete(() {
      if (identical(_sessionQueues[key], current)) {
        _sessionQueues.remove(key);
      }
    });
    _sessionQueues[key] = current;
    return current;
  }

  Future<void> _processUpdate(String key, WatchProgressUpdate update) async {
    if (_closed) return;
    _pruneSessions();

    final isExit = update.event == WatchProgressEvent.exit;
    final isEnded = update.event == WatchProgressEvent.ended;

    // Avoid extracting a brand-new session just to discard an already-flushed exit.
    if (isExit && update.et <= update.st && !_sessions.containsKey(key)) {
      return;
    }

    var session = _sessions[key];
    if (session == null) {
      session = await _withExtractionSlot(
          () => _closed ? Future.value(null) : extractor.extractWatchSession(update.videoId));
      if (session == null || _closed) {
        return;
      }
      session.lastUsedAt = DateTime.now();
      _sessions[key] = session;
      _enforceCapacity();
    } else {
      session.lastUsedAt = DateTime.now();
    }

    final headers = <String, String>{
      if (session.cookieHeader.isNotEmpty) 'Cookie': session.cookieHeader,
      'User-Agent': session.userAgent.isNotEmpty ? session.userAgent : kDesktopUserAgent,
      'Referer': 'https://www.youtube.com/',
    };

    var anySuccess = false;
    try {
      if (!session.playbackPingSent) {
        final playbackUri = buildPlaybackPingUri(session, update);
        if (playbackUri == null) {
          if (session.playbackUrl.isNotEmpty) {
            logger?.call('[WATCH] Blocked disallowed playback URL for ${update.videoId}');
          }
        } else {
          try {
            final status = await _sendPing(playbackUri, headers);
            if (status >= 200 && status < 300) {
              session.playbackPingSent = true;
              anySuccess = true;
            }
            logger?.call('[WATCH] playback ping ${update.videoId} -> HTTP $status');
          } catch (e) {
            logger?.call('[WATCH] playback ping ${update.videoId} error: ${e.runtimeType}');
          }
        }
      }

      if (_closed) return;

      final shouldSkipWatchtime = isExit && update.et <= update.st;
      if (!shouldSkipWatchtime) {
        final watchtimeUri = buildWatchtimePingUri(session, update);
        if (watchtimeUri == null) {
          if (session.watchtimeUrl.isNotEmpty) {
            logger?.call('[WATCH] Blocked disallowed watchtime URL for ${update.videoId}');
          }
        } else {
          try {
            final status = await _sendPing(watchtimeUri, headers);
            if (status >= 200 && status < 300) {
              anySuccess = true;
            }
            logger?.call(
              '[WATCH] watchtime ping ${update.videoId} (${update.event} '
              '${update.st.toStringAsFixed(0)}-${update.et.toStringAsFixed(0)}s) -> HTTP $status',
            );
          } catch (e) {
            logger?.call('[WATCH] watchtime ping ${update.videoId} error: ${e.runtimeType}');
          }
        }
      }

      if (anySuccess && !_closed) {
        _onReported?.call();
      }
    } finally {
      if (isEnded || isExit) {
        _sessions.remove(key);
      }
    }
  }

  Future<int> _sendPing(Uri uri, Map<String, String> headers) async {
    final transport = _pingTransport;
    if (transport != null) {
      return transport(uri, headers);
    }
    final client = _httpClient!;
    final resp = await sendHttpRequestWithTimeout(
      client,
      'GET',
      uri,
      timeout: const Duration(seconds: 10),
      timeoutMessage: 'Watch progress ping timed out',
      configure: (req) {
        req.followRedirects = false;
        headers.forEach(req.headers.set);
      },
    );
    await cancelHttpResponse(resp);
    return resp.statusCode;
  }

  void _pruneSessions() {
    final now = DateTime.now();
    _sessions.removeWhere((_, s) => now.difference(s.lastUsedAt) > sessionTtl);
  }

  void _enforceCapacity() {
    while (_sessions.length > maxSessions) {
      String? oldestKey;
      DateTime? oldestTime;
      for (final entry in _sessions.entries) {
        if (oldestTime == null || entry.value.lastUsedAt.isBefore(oldestTime)) {
          oldestTime = entry.value.lastUsedAt;
          oldestKey = entry.key;
        }
      }
      if (oldestKey == null) break;
      _sessions.remove(oldestKey);
    }
  }

  void close() {
    _closed = true;
    while (_extractionWaiters.isNotEmpty) {
      final waiter = _extractionWaiters.removeAt(0);
      if (!waiter.isCompleted) waiter.complete();
    }
    if (_ownsHttpClient) {
      _httpClient?.close(force: true);
    }
    _sessions.clear();
  }
}
