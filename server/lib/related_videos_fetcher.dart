import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';
import 'watch_progress_reporter.dart';
import 'ytdlp_runner.dart';

/// Interface for runners that fetch related / "Up Next" videos for a specific video ID.
abstract interface class RelatedVideosRunner {
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20});
}

/// Interface for reading and updating a user's YouTube like/dislike state for a video.
abstract interface class VideoLikeRunner {
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId);
  Future<void> setVideoLikeStatus(String videoId, String status);
}

/// Opaque YouTube Innertube feedback tokens attached to a Home recommendation card.
class VideoFeedbackTokens {
  final String? notInterested;
  final String? dontRecommendChannel;

  const VideoFeedbackTokens({
    this.notInterested,
    this.dontRecommendChannel,
  });

  bool get isEmpty => notInterested == null && dontRecommendChannel == null;

  String? tokenForAction(String action) => switch (action) {
        'not_interested' => notInterested,
        'dont_recommend_channel' => dontRecommendChannel,
        _ => null,
      };

  VideoFeedbackTokens withoutAction(String action) => switch (action) {
        'not_interested' => VideoFeedbackTokens(dontRecommendChannel: dontRecommendChannel),
        'dont_recommend_channel' => VideoFeedbackTokens(notInterested: notInterested),
        _ => this,
      };
}

/// Raised when no cached YouTube feedback token is available for the requested video/action.
class FeedbackTokenUnavailableException implements Exception {
  final String message;
  const FeedbackTokenUnavailableException(this.message);

  @override
  String toString() => message;
}

/// Interface for submitting Home feed feedback actions ("Not interested" / "Don't recommend channel").
abstract interface class VideoFeedbackRunner {
  Future<void> submitVideoFeedback(String videoId, String action);
}

/// Interface for reading and updating a user's subscription state for a YouTube channel.
abstract interface class ChannelSubscriptionRunner {
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  });

  Future<void> setChannelSubscription(String channelId, {required bool subscribed});
}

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

class _InnertubeAuthException implements Exception {
  final String message;
  final int? statusCode;
  const _InnertubeAuthException(this.message, {this.statusCode});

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
  final String? ytdlpOverride;
  final String? pythonOverride;
  final ProcessRunnerFn? processRunnerOverride;
  final Duration ttl;
  final Duration failureCooldown;
  final Duration timeout;
  final void Function(String)? logger;

  YouTubeCookieSnapshot? _cached;
  DateTime? _lastFailureAt;
  Future<YouTubeCookieSnapshot?>? _inFlight;

  ProcessYouTubeCookieProvider({
    this.browser = 'chrome',
    this.ytdlpOverride,
    this.pythonOverride,
    this.processRunnerOverride,
    this.ttl = const Duration(minutes: 15),
    this.failureCooldown = const Duration(minutes: 2),
    this.timeout = const Duration(seconds: 20),
    this.logger,
  });

  @override
  Future<YouTubeCookieSnapshot?> getCookies() async {
    final now = DateTime.now();
    final cached = _cached;
    if (cached != null && now.difference(cached.fetchedAt) < ttl) {
      return cached;
    }
    final lastFailure = _lastFailureAt;
    if (lastFailure != null && now.difference(lastFailure) < failureCooldown) {
      return null;
    }
    final existing = _inFlight;
    if (existing != null) return existing;

    final future = _fetchSnapshot().whenComplete(() {
      _inFlight = null;
    });
    _inFlight = future;
    final result = await future;
    if (result != null) {
      _cached = result;
      _lastFailureAt = null;
    } else {
      _lastFailureAt = DateTime.now();
    }
    return result;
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
    if (staleSnapshot == null || identical(cached, staleSnapshot)) {
      _cached = null;
    }
    _lastFailureAt = null;
    return getCookies();
  }

  Future<ProcessResult> _runPython(String exe, List<String> args) async {
    if (processRunnerOverride != null) {
      return processRunnerOverride!(exe, args);
    }
    final process = await Process.start(exe, args);
    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    try {
      final exitCode = await process.exitCode.timeout(timeout);
      return ProcessResult(
        process.pid,
        exitCode,
        await stdoutFuture,
        await stderrFuture,
      );
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await Future.wait([
        stdoutFuture.catchError((_) => ''),
        stderrFuture.catchError((_) => ''),
      ]);
      return ProcessResult(process.pid, -1, '', 'timed out after ${timeout.inSeconds}s');
    }
  }

  Future<YouTubeCookieSnapshot?> _fetchSnapshot() async {
    final ytdlpPath = ProcessYtDlpRunner.resolveDefaultYtDlpPath(override: ytdlpOverride);
    final exe = ProcessWatchSessionExtractor.resolvePythonExecutable(
      pythonOverride: pythonOverride,
      ytdlpPath: ytdlpPath,
    );
    final ProcessResult result;
    try {
      result = await _runPython(exe, ['-c', cookieScript, browser, ytdlpPath ?? '']);
    } catch (e) {
      logger?.call('[RELATED] Cookie extract launch failed (${e.runtimeType})');
      return null;
    }
    if (result.exitCode != 0) {
      logger?.call('[RELATED] Cookie extract failed (exitCode=${result.exitCode})');
      return null;
    }
    try {
      final decoded = jsonDecode((result.stdout as String? ?? '').trim());
      if (decoded is! Map<String, dynamic>) {
        logger?.call('[RELATED] Cookie extract returned non-object JSON');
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
      logger?.call('[RELATED] Invalid cookie JSON (${e.runtimeType})');
      return null;
    }
  }
}

/// Fetches related ("Up Next") videos and authenticated browse feeds directly
/// from YouTube Innertube APIs (`/youtubei/v1/next`, `/youtubei/v1/browse`).
class InnertubeRelatedVideosFetcher
    implements
        RelatedVideosRunner,
        VideoLikeRunner,
        VideoFeedbackRunner,
        ChannelSubscriptionRunner {
  static const String _origin = 'https://www.youtube.com';
  static const String _nextUrl = 'https://www.youtube.com/youtubei/v1/next?prettyPrint=false';
  static const String _browseUrl = 'https://www.youtube.com/youtubei/v1/browse?prettyPrint=false';
  static const String _subscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false';
  static const String _unsubscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/unsubscribe?prettyPrint=false';
  static const String _defaultSubscribeParams = 'EgIIAhgA';
  static const String _defaultUnsubscribeParams = 'CgIIAhgA';
  static const Duration _subscriptionInfoTtl = Duration(minutes: 2);
  static const int _maxSubscriptionCacheEntries = 64;
  static const String _feedbackUrl =
      'https://www.youtube.com/youtubei/v1/feedback?prettyPrint=false';
  static const Set<String> validFeedbackActions = {
    'not_interested',
    'dont_recommend_channel',
  };
  static const int _maxFeedbackTokenEntries = 256;
  static const String _likeUrl = 'https://www.youtube.com/youtubei/v1/like/like?prettyPrint=false';
  static const String _dislikeUrl =
      'https://www.youtube.com/youtubei/v1/like/dislike?prettyPrint=false';
  static const String _removeLikeUrl =
      'https://www.youtube.com/youtubei/v1/like/removelike?prettyPrint=false';
  static const Set<String> validLikeStatuses = {'like', 'dislike', 'none'};
  static const Duration _likeInfoTtl = Duration(minutes: 2);
  static const int _maxLikeCacheEntries = 64;
  static const String _clientVersion = '2.20261201.00.00';
  static const int _maxBrowseContinuationPages = 4;
  static const String _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static final RegExp _relativeDateRegex = RegExp(r'\bago\b', caseSensitive: false);

  final YouTubeCookieProvider? cookieProvider;
  final InnertubePostTransport? _transportOverride;
  final HttpClient? _ownedHttpClient;
  final void Function(String)? logger;
  final Duration timeout;
  final Map<String, ({VideoLikeInfo info, DateTime expiresAt})> _likeInfoCache = {};
  final Map<String, int> _likeMutationGen = {};
  final Map<
      String,
      ({
        ChannelSubscriptionInfo info,
        String subscribeParams,
        String unsubscribeParams,
        DateTime expiresAt,
      })> _subscriptionInfoCache = {};
  final Map<String, int> _subscriptionMutationGen = {};
  final Map<String, VideoFeedbackTokens> _feedbackTokens = {};

  InnertubeRelatedVideosFetcher({
    this.cookieProvider,
    InnertubePostTransport? transportOverride,
    HttpClient? httpClient,
    this.logger,
    this.timeout = const Duration(seconds: 10),
  })  : _transportOverride = transportOverride,
        _ownedHttpClient = transportOverride == null
            ? (httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10)))
            : null;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20}) async {
    final safeLimit = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    final provider = cookieProvider;
    if (provider != null) {
      final snapshot = await provider.getCookies();
      if (snapshot != null && snapshot.cookieHeader.isNotEmpty) {
        try {
          final authed = await _attemptFetch(
            videoId,
            limit: safeLimit,
            cookies: snapshot,
          );
          if (authed.isNotEmpty) {
            return authed;
          }
          logger?.call('[RELATED] Authenticated /next returned empty for $videoId; falling back to cookieless');
        } catch (e) {
          logger?.call('[RELATED] Authenticated /next failed for $videoId ($e); falling back to cookieless');
        }
      }
    }

    return _attemptFetch(videoId, limit: safeLimit);
  }

  static const Map<String, dynamic> _clientContext = {
    'client': {
      'clientName': 'WEB',
      'clientVersion': _clientVersion,
      'hl': 'en',
      'gl': 'US',
    },
  };

  Map<String, String> _buildHeaders({
    required String referer,
    YouTubeCookieSnapshot? cookies,
  }) {
    return <String, String>{
      'Content-Type': 'application/json',
      'Origin': _origin,
      'Referer': referer,
      'User-Agent': (cookies != null && cookies.userAgent.isNotEmpty)
          ? cookies.userAgent
          : _defaultUserAgent,
      if (cookies != null && cookies.cookieHeader.isNotEmpty) 'Cookie': cookies.cookieHeader,
      if (cookies != null && cookies.sapisid.isNotEmpty)
        'Authorization': buildSapisidHash(cookies.sapisid, origin: _origin),
    };
  }

  Future<List<RecommendedVideo>> _attemptFetch(
    String videoId, {
    required int limit,
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({
      'videoId': videoId,
      'context': _clientContext,
    });

    final likeGen = _likeMutationGen[videoId] ?? 0;
    final resp = await _postJson(Uri.parse(_nextUrl), headers, body);
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /next HTTP ${resp.statusCode} for $videoId (auth=${cookies != null})';
      logger?.call('[RELATED] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /next returned non-object JSON for $videoId');
    }
    if (cookies != null && !isUnauthenticatedResponse(decoded)) {
      _maybeCacheLikeInfo(
        parseLikeInfoFromNextResponse(decoded, videoId: videoId, authenticated: true),
        expectedGen: likeGen,
      );
    }
    return parseNextResponse(decoded, excludeVideoId: videoId, limit: limit);
  }

  void _maybeCacheLikeInfo(VideoLikeInfo info, {required int expectedGen}) {
    if ((_likeMutationGen[info.videoId] ?? 0) != expectedGen) return;
    if (info.likeCountText.isEmpty && info.status == 'none') return;
    _cacheLikeInfo(info);
  }

  void _cacheLikeInfo(VideoLikeInfo info) {
    _likeInfoCache.remove(info.videoId);
    if (_likeInfoCache.length >= _maxLikeCacheEntries) {
      final now = DateTime.now();
      _likeInfoCache.removeWhere((_, entry) => now.isAfter(entry.expiresAt));
      if (_likeInfoCache.length >= _maxLikeCacheEntries) {
        _likeInfoCache.remove(_likeInfoCache.keys.first);
      }
    }
    _likeInfoCache[info.videoId] = (info: info, expiresAt: DateTime.now().add(_likeInfoTtl));
  }

  static String _sanitizeLikeCountTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'like' || lower == 'liked' || lower == 'dislike') return '';
    return trimmed;
  }

  static String _normalizeYouTubeLikeStatus(String raw) {
    switch (raw.trim().toUpperCase()) {
      case 'LIKE':
        return 'like';
      case 'DISLIKE':
        return 'dislike';
      default:
        return 'none';
    }
  }

  static VideoLikeInfo parseLikeInfoFromNextResponse(
    Map<String, dynamic> data, {
    required String videoId,
    required bool authenticated,
  }) {
    final primaryContents = _asList(
      _asMap(_asMap(_asMap(_asMap(data['contents'])['twoColumnWatchNextResults'])['results'])['results'])['contents'],
    );
    Map<String, dynamic> likeVm = const {};
    for (final rawItem in primaryContents) {
      final primary = _asMap(_asMap(rawItem)['videoPrimaryInfoRenderer']);
      if (primary.isEmpty) continue;
      final buttons = _asList(_asMap(_asMap(primary['videoActions'])['menuRenderer'])['topLevelButtons']);
      for (final rawBtn in buttons) {
        final seg = _asMap(_asMap(rawBtn)['segmentedLikeDislikeButtonViewModel']);
        if (seg.isNotEmpty) {
          likeVm = _asMap(_asMap(seg['likeButtonViewModel'])['likeButtonViewModel']);
          break;
        }
      }
      if (likeVm.isNotEmpty) break;
    }

    final toggle = _asMap(_asMap(likeVm['toggleButtonViewModel'])['toggleButtonViewModel']);
    final defaultTitle = _sanitizeLikeCountTitle(
      (_asMap(_asMap(toggle['defaultButtonViewModel'])['buttonViewModel'])['title'] ?? '').toString(),
    );
    final toggledTitle = _sanitizeLikeCountTitle(
      (_asMap(_asMap(toggle['toggledButtonViewModel'])['buttonViewModel'])['title'] ?? '').toString(),
    );

    var rawStatus = (_asMap(likeVm['likeStatusEntity'])['likeStatus'] ?? '').toString();
    if (rawStatus.isEmpty) {
      final mutations = _asList(_asMap(_asMap(data['frameworkUpdates'])['entityBatchUpdate'])['mutations']);
      for (final rawMutation in mutations) {
        final candidate = (_asMap(_asMap(_asMap(rawMutation)['payload'])['likeStatusEntity'])['likeStatus'] ?? '').toString();
        if (candidate.isNotEmpty) {
          rawStatus = candidate;
          break;
        }
      }
    }

    return VideoLikeInfo(
      videoId: videoId,
      status: _normalizeYouTubeLikeStatus(rawStatus),
      likeCountText: defaultTitle,
      likedCountText: toggledTitle.isNotEmpty ? toggledTitle : defaultTitle,
      authenticated: authenticated,
    );
  }

  Future<VideoLikeInfo> _fetchLikeStatusOnce(
    String videoId, {
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({'videoId': videoId, 'context': _clientContext});
    final likeGen = _likeMutationGen[videoId] ?? 0;
    final resp = await _postJson(Uri.parse(_nextUrl), headers, body);
    if (cookies != null &&
        (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden)) {
      final msg = 'Innertube /next like status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /next like status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /next returned non-object JSON for $videoId');
    }
    if (cookies != null && isUnauthenticatedResponse(decoded)) {
      throw _InnertubeAuthException('Innertube /next returned logged_in=0 for $videoId');
    }
    final info = parseLikeInfoFromNextResponse(
      decoded,
      videoId: videoId,
      authenticated: cookies != null,
    );
    if (info.authenticated) {
      _maybeCacheLikeInfo(info, expectedGen: likeGen);
    }
    return info;
  }

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final cached = _likeInfoCache[videoId];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.info;
    }

    final provider = cookieProvider;
    YouTubeCookieSnapshot? snapshot;
    if (provider != null) {
      snapshot = await provider.getCookies();
    }
    if (snapshot != null && snapshot.cookieHeader.isNotEmpty) {
      try {
        return await _fetchLikeStatusOnce(videoId, cookies: snapshot);
      } on _InnertubeAuthException catch (e) {
        if (provider is RefreshableYouTubeCookieProvider) {
          logger?.call('[LIKE] Stale session ($e); refreshing cookies and retrying once');
          final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
          if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
            try {
              return await _fetchLikeStatusOnce(videoId, cookies: refreshed);
            } on _InnertubeAuthException {
              return _fetchLikeStatusOnce(videoId);
            }
          }
        }
        return _fetchLikeStatusOnce(videoId);
      }
    }
    return _fetchLikeStatusOnce(videoId);
  }

  Future<void> _setLikeStatusOnce(
    String videoId,
    String status,
    YouTubeCookieSnapshot cookies,
  ) async {
    final String url;
    switch (status) {
      case 'like':
        url = _likeUrl;
        break;
      case 'dislike':
        url = _dislikeUrl;
        break;
      case 'none':
        url = _removeLikeUrl;
        break;
      default:
        throw ArgumentError.value(status, 'status', 'must be one of: like, dislike, none');
    }
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'target': {'videoId': videoId},
    });
    final resp = await _postJson(Uri.parse(url), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /like/$status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /like/$status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic> && isUnauthenticatedResponse(decoded)) {
          throw _InnertubeAuthException('Innertube /like/$status returned logged_in=0 for $videoId');
        }
      } on FormatException {
        // HTTP 200 mutation succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, String status) async {
    if (!validLikeStatuses.contains(status)) {
      throw ArgumentError.value(status, 'status', 'must be one of: like, dislike, none');
    }
    final snapshot = await _requireCookies('[LIKE]');
    try {
      await _setLikeStatusOnce(videoId, status, snapshot);
    } on _InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[LIKE] Stale session on set ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _setLikeStatusOnce(videoId, status, refreshed);
          } on _InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[LIKE]', retryErr);
          }
        } else {
          _throwPublicAuthError('[LIKE]', e);
        }
      } else {
        _throwPublicAuthError('[LIKE]', e);
      }
    }

    _likeMutationGen[videoId] = (_likeMutationGen[videoId] ?? 0) + 1;
    final existing = _likeInfoCache[videoId];
    if (existing != null) {
      _cacheLikeInfo(existing.info.copyWith(status: status, authenticated: true));
    }
  }

  void _cacheFeedbackTokens(Map<String, VideoFeedbackTokens> tokens) {
    for (final entry in tokens.entries) {
      if (entry.value.isEmpty) continue;
      _feedbackTokens.remove(entry.key);
      _feedbackTokens[entry.key] = entry.value;
    }
    while (_feedbackTokens.length > _maxFeedbackTokenEntries) {
      _feedbackTokens.remove(_feedbackTokens.keys.first);
    }
  }

  Future<void> _submitFeedbackOnce(
    String videoId,
    String action,
    String token,
    YouTubeCookieSnapshot cookies,
  ) async {
    final headers = _buildHeaders(referer: '$_origin/', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'feedbackTokens': [token],
      'isFeedbackTokenUnencrypted': false,
      'shouldMerge': false,
    });
    final resp = await _postJson(Uri.parse(_feedbackUrl), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /feedback ($action) HTTP ${resp.statusCode} for $videoId';
      logger?.call('[FEEDBACK] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /feedback ($action) HTTP ${resp.statusCode} for $videoId';
      logger?.call('[FEEDBACK] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          if (isUnauthenticatedResponse(decoded)) {
            throw _InnertubeAuthException(
              'Innertube /feedback ($action) returned logged_in=0 for $videoId',
            );
          }
          final responses = _asList(decoded['feedbackResponses']);
          if (responses.isNotEmpty) {
            final first = _asMap(responses.first);
            if (first['isProcessed'] == false) {
              throw HttpException(
                'Innertube /feedback ($action) rejected token for $videoId (isProcessed=false)',
              );
            }
          }
        }
      } on FormatException {
        // HTTP 200 succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> submitVideoFeedback(String videoId, String action) async {
    if (!validFeedbackActions.contains(action)) {
      throw ArgumentError.value(
        action,
        'action',
        'must be one of: ${validFeedbackActions.join(", ")}',
      );
    }
    final existing = _feedbackTokens[videoId];
    final token = existing?.tokenForAction(action);
    if (token == null || token.isEmpty) {
      throw FeedbackTokenUnavailableException(
        'No cached $action feedback token for $videoId (refresh Home feed and try again)',
      );
    }

    final snapshot = await _requireCookies('[FEEDBACK]');
    try {
      await _submitFeedbackOnce(videoId, action, token, snapshot);
    } on _InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[FEEDBACK] Stale session ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _submitFeedbackOnce(videoId, action, token, refreshed);
          } on _InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[FEEDBACK]', retryErr);
          }
        } else {
          _throwPublicAuthError('[FEEDBACK]', e);
        }
      } else {
        _throwPublicAuthError('[FEEDBACK]', e);
      }
    }

    // Consume token only after YouTube accepts it so failed requests can be retried.
    final updated = _feedbackTokens[videoId]?.withoutAction(action);
    if (updated == null || updated.isEmpty) {
      _feedbackTokens.remove(videoId);
    } else {
      _feedbackTokens[videoId] = updated;
    }
  }

  static String _extractUnsubscribeParams(List<dynamic> actions) {
    for (final rawAct in actions) {
      final confirm = _asMap(
        _asMap(_asMap(_asMap(rawAct)['openPopupAction'])['popup'])['confirmDialogRenderer'],
      );
      final unsubEp = _asMap(
        _asMap(
          _asMap(_asMap(confirm['confirmButton'])['buttonRenderer'])['serviceEndpoint'],
        )['unsubscribeEndpoint'],
      );
      final candidate = (unsubEp['params'] ?? '').toString().trim();
      if (candidate.isNotEmpty) return candidate;
    }
    return '';
  }

  static ({
    ChannelSubscriptionInfo info,
    String subscribeParams,
    String unsubscribeParams,
  }) parseBrowseChannelSubscription(
    Map<String, dynamic> data, {
    required String channelId,
    required bool authenticated,
  }) {
    bool? subscribed;
    String subscribeStateKey = '';
    String subscribeParams = '';
    String unsubscribeParams = '';

    // 1. Inspect header first: modern pageHeaderViewModel...subscribeButtonViewModel.
    final header = _asMap(data['header']);
    final pageHeaderVm = _asMap(
      _asMap(_asMap(header['pageHeaderRenderer'])['content'])['pageHeaderViewModel'],
    );
    final rows = _asList(
      _asMap(_asMap(pageHeaderVm['actions'])['flexibleActionsViewModel'])['actionsRows'],
    );
    for (final rawRow in rows) {
      for (final rawAction in _asList(_asMap(rawRow)['actions'])) {
        final subVm = _asMap(_asMap(rawAction)['subscribeButtonViewModel']);
        if (subVm.isEmpty) continue;
        final subContent = _asMap(subVm['subscribeButtonContent']);
        final state = _asMap(subContent['subscribeState']);
        if (subscribeStateKey.isEmpty) {
          subscribeStateKey = (state['key'] ?? '').toString().trim();
        }
        if (subscribed == null && state['subscribed'] is bool) {
          subscribed = state['subscribed'] as bool;
        }
        final subEp = _asMap(
          _asMap(_asMap(subContent['onTapCommand'])['innertubeCommand'])['subscribeEndpoint'],
        );
        if (subscribeParams.isEmpty) {
          subscribeParams = (subEp['params'] ?? '').toString().trim();
        }
        if (unsubscribeParams.isEmpty) {
          final unsubContent = _asMap(subVm['unsubscribeButtonContent']);
          final unsubActions = _asList(
            _asMap(
              _asMap(_asMap(unsubContent['onTapCommand'])['innertubeCommand'])[
                  'signalServiceEndpoint'],
            )['actions'],
          );
          unsubscribeParams = _extractUnsubscribeParams(unsubActions);
        }
      }
    }

    // 2. Fallback to legacy c4TabbedHeaderRenderer.subscribeButton.subscribeButtonRenderer.
    final legacySub = _asMap(
      _asMap(_asMap(header['c4TabbedHeaderRenderer'])['subscribeButton'])['subscribeButtonRenderer'],
    );
    if (legacySub.isNotEmpty) {
      if (subscribed == null && legacySub['subscribed'] is bool) {
        subscribed = legacySub['subscribed'] as bool;
      }
      if (subscribeParams.isEmpty) {
        for (final rawEp in _asList(legacySub['onSubscribeEndpoints'])) {
          final candidate =
              (_asMap(_asMap(rawEp)['subscribeEndpoint'])['params'] ?? '').toString().trim();
          if (candidate.isNotEmpty) {
            subscribeParams = candidate;
            break;
          }
        }
      }
      if (unsubscribeParams.isEmpty) {
        for (final rawEp in _asList(legacySub['onUnsubscribeEndpoints'])) {
          final actions = _asList(_asMap(_asMap(rawEp)['signalServiceEndpoint'])['actions']);
          unsubscribeParams = _extractUnsubscribeParams(actions);
          if (unsubscribeParams.isNotEmpty) break;
        }
      }
    }

    // 3. Reconcile with frameworkUpdates subscriptionStateEntity only when key matches
    //    the header button (or as fallback when header supplied no boolean state).
    final mutations = _asList(
      _asMap(_asMap(data['frameworkUpdates'])['entityBatchUpdate'])['mutations'],
    );
    bool? fallbackEntitySubscribed;
    for (final rawMutation in mutations) {
      final entity = _asMap(_asMap(_asMap(rawMutation)['payload'])['subscriptionStateEntity']);
      if (entity['subscribed'] is! bool) continue;
      final entityKey = (entity['key'] ?? '').toString().trim();
      final entityVal = entity['subscribed'] as bool;
      if (subscribeStateKey.isNotEmpty && entityKey == subscribeStateKey) {
        subscribed = entityVal;
        break;
      }
      fallbackEntitySubscribed ??= entityVal;
    }
    subscribed ??= fallbackEntitySubscribed;

    return (
      info: ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: subscribed ?? false,
        authenticated: authenticated,
      ),
      subscribeParams: subscribeParams.isNotEmpty ? subscribeParams : _defaultSubscribeParams,
      unsubscribeParams:
          unsubscribeParams.isNotEmpty ? unsubscribeParams : _defaultUnsubscribeParams,
    );
  }

  void _cacheSubscriptionInfo({
    required ChannelSubscriptionInfo info,
    required String subscribeParams,
    required String unsubscribeParams,
  }) {
    if (_subscriptionInfoCache.length >= _maxSubscriptionCacheEntries &&
        !_subscriptionInfoCache.containsKey(info.channelId)) {
      final now = DateTime.now();
      _subscriptionInfoCache.removeWhere((_, v) => !now.isBefore(v.expiresAt));
      if (_subscriptionInfoCache.length >= _maxSubscriptionCacheEntries) {
        _subscriptionInfoCache.remove(_subscriptionInfoCache.keys.first);
      }
    }
    _subscriptionInfoCache.remove(info.channelId);
    _subscriptionInfoCache[info.channelId] = (
      info: info,
      subscribeParams: subscribeParams,
      unsubscribeParams: unsubscribeParams,
      expiresAt: DateTime.now().add(_subscriptionInfoTtl),
    );
  }

  Future<ChannelSubscriptionInfo> _fetchChannelSubscriptionOnce(
    String channelId,
    YouTubeCookieSnapshot cookies,
  ) async {
    final expectedGen = _subscriptionMutationGen[channelId] ?? 0;
    final headers = _buildHeaders(referer: '$_origin/channel/$channelId', cookies: cookies);
    final body = jsonEncode({'browseId': channelId, 'context': _clientContext});
    final resp = await _postJson(Uri.parse(_browseUrl), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /browse subscription status HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /browse subscription status HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /browse returned non-object JSON for $channelId');
    }
    if (isUnauthenticatedResponse(decoded)) {
      throw _InnertubeAuthException('Innertube /browse returned logged_in=0 for $channelId');
    }
    final parsed = parseBrowseChannelSubscription(
      decoded,
      channelId: channelId,
      authenticated: true,
    );
    if ((_subscriptionMutationGen[channelId] ?? 0) == expectedGen) {
      _cacheSubscriptionInfo(
        info: parsed.info,
        subscribeParams: parsed.subscribeParams,
        unsubscribeParams: parsed.unsubscribeParams,
      );
    }
    return parsed.info;
  }

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final cached = _subscriptionInfoCache[channelId];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return cached.info;
      }
    }

    final provider = cookieProvider;
    final snapshot = provider != null ? await provider.getCookies() : null;
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return ChannelSubscriptionInfo(channelId: channelId, authenticated: false);
    }

    try {
      return await _fetchChannelSubscriptionOnce(channelId, snapshot);
    } on _InnertubeAuthException catch (e) {
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[SUB] Stale session on get ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            return await _fetchChannelSubscriptionOnce(channelId, refreshed);
          } on _InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[SUB]', retryErr);
          }
        }
      }
      _throwPublicAuthError('[SUB]', e);
    }
  }

  Future<void> _setChannelSubscriptionOnce(
    String channelId, {
    required bool subscribed,
    required String params,
    required YouTubeCookieSnapshot cookies,
  }) async {
    final url = subscribed ? _subscribeUrl : _unsubscribeUrl;
    final action = subscribed ? 'subscribe' : 'unsubscribe';
    final headers = _buildHeaders(referer: '$_origin/channel/$channelId', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'channelIds': [channelId],
      'params': params,
    });
    final resp = await _postJson(Uri.parse(url), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /subscription/$action HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /subscription/$action HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic> && isUnauthenticatedResponse(decoded)) {
          throw _InnertubeAuthException(
            'Innertube /subscription/$action returned logged_in=0 for $channelId',
          );
        }
      } on FormatException {
        // HTTP 200 mutation succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> setChannelSubscription(String channelId, {required bool subscribed}) async {
    final existing = _subscriptionInfoCache[channelId];
    final params = subscribed
        ? (existing?.subscribeParams ?? _defaultSubscribeParams)
        : (existing?.unsubscribeParams ?? _defaultUnsubscribeParams);
    final snapshot = await _requireCookies('[SUB]');
    try {
      await _setChannelSubscriptionOnce(
        channelId,
        subscribed: subscribed,
        params: params,
        cookies: snapshot,
      );
    } on _InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[SUB] Stale session on set ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _setChannelSubscriptionOnce(
              channelId,
              subscribed: subscribed,
              params: params,
              cookies: refreshed,
            );
          } on _InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[SUB]', retryErr);
          }
        } else {
          _throwPublicAuthError('[SUB]', e);
        }
      } else {
        _throwPublicAuthError('[SUB]', e);
      }
    }

    _subscriptionMutationGen[channelId] = (_subscriptionMutationGen[channelId] ?? 0) + 1;
    _cacheSubscriptionInfo(
      info: ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: subscribed,
        authenticated: true,
      ),
      subscribeParams: existing?.subscribeParams ?? _defaultSubscribeParams,
      unsubscribeParams: existing?.unsubscribeParams ?? _defaultUnsubscribeParams,
    );
  }

  Future<({int statusCode, String body})> _postJson(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    final transport = _transportOverride;
    if (transport != null) {
      return transport(uri, headers, body);
    }
    final client = _ownedHttpClient!;
    final req = await client.postUrl(uri).timeout(timeout);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    req.write(body);
    final resp = await req.close().timeout(timeout);
    final text = await utf8.decodeStream(resp).timeout(timeout);
    return (statusCode: resp.statusCode, body: text);
  }

  Future<YouTubeCookieSnapshot> _requireCookies(String label) async {
    final provider = cookieProvider;
    if (provider == null) {
      throw StateError('$label requires a YouTube cookie provider');
    }
    final snapshot = await provider.getCookies();
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      throw StateError('$label requires authenticated YouTube cookies');
    }
    return snapshot;
  }

  /// Returns true when YouTube's `responseContext.serviceTrackingParams`
  /// explicitly reports `logged_in: "0"` (and never `"1"`).
  static bool isUnauthenticatedResponse(Map<String, dynamic> data) {
    final tracking = _asList(_asMap(data['responseContext'])['serviceTrackingParams']);
    var sawLoggedOut = false;
    for (final rawService in tracking) {
      final params = _asList(_asMap(rawService)['params']);
      for (final rawParam in params) {
        final param = _asMap(rawParam);
        if (param['key'] == 'logged_in') {
          final value = param['value']?.toString();
          if (value == '1') {
            return false;
          }
          if (value == '0') {
            sawLoggedOut = true;
          }
        }
      }
    }
    return sawLoggedOut;
  }

  Future<Map<String, dynamic>> _postBrowsePage({
    required String browseId,
    required Map<String, String> headers,
    required String logTag,
    required int page,
    String? continuationToken,
  }) async {
    final payload = <String, dynamic>{
      if (continuationToken == null)
        'browseId': browseId
      else
        'continuation': continuationToken,
      'context': _clientContext,
    };
    final resp = await _postJson(Uri.parse(_browseUrl), headers, jsonEncode(payload));
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /browse ($browseId) HTTP ${resp.statusCode} (page=$page)';
      logger?.call('[$logTag] $msg');
      throw _InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /browse ($browseId) HTTP ${resp.statusCode} (page=$page)';
      logger?.call('[$logTag] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /browse ($browseId) returned non-object JSON');
    }
    if (isUnauthenticatedResponse(decoded)) {
      throw _InnertubeAuthException(
        'Innertube /browse ($browseId) returned unauthenticated session (logged_in=0, page=$page)',
      );
    }
    return decoded;
  }

  Never _throwPublicAuthError(String logTag, _InnertubeAuthException err) {
    if (err.statusCode != null) {
      throw HttpException(err.message);
    }
    throw StateError('$logTag YouTube session is not logged in (refresh Chrome login)');
  }

  Future<List<T>> _fetchBrowsePagesOnce<T>({
    required String browseId,
    required String logTag,
    required int limit,
    int maxLimit = 100,
    int maxPages = _maxBrowseContinuationPages,
    required YouTubeCookieSnapshot cookies,
    String? referer,
    required ({List<T> items, String? continuationToken}) Function(
      Map<String, dynamic> data, {
      required int page,
      required int limit,
    }) parsePage,
    required String Function(T item) idOf,
    void Function()? onPartialPageError,
  }) async {
    final safeLimit = limit < 1 ? 1 : (limit > maxLimit ? maxLimit : limit);
    final headers = _buildHeaders(referer: referer ?? '$_origin/', cookies: cookies);

    final seen = <String>{};
    final out = <T>[];
    final usedTokens = <String>{};
    String? continuationToken;

    for (var page = 0; page <= maxPages && out.length < safeLimit; page++) {
      final Map<String, dynamic> decoded;
      try {
        decoded = await _postBrowsePage(
          browseId: browseId,
          headers: headers,
          logTag: logTag,
          page: page,
          continuationToken: continuationToken,
        );
      } catch (e) {
        if (page > 0 && out.isNotEmpty) {
          logger?.call('[$logTag] Continuation page $page failed ($e); returning ${out.length} items');
          onPartialPageError?.call();
          break;
        }
        rethrow;
      }
      final parsed = parsePage(decoded, page: page, limit: safeLimit);
      var added = 0;
      for (final item in parsed.items) {
        if (out.length >= safeLimit) break;
        if (seen.add(idOf(item))) {
          out.add(item);
          added++;
        }
      }
      final nextToken = parsed.continuationToken;
      // Allow page 0 with added == 0 (e.g., Shorts-only first page) to follow a valid continuation token.
      if ((page > 0 && added == 0) ||
          nextToken == null ||
          nextToken.isEmpty ||
          !usedTokens.add(nextToken)) {
        break;
      }
      continuationToken = nextToken;
    }

    return out;
  }

  Future<List<T>> _fetchBrowsePages<T>({
    required String browseId,
    required String logTag,
    required int limit,
    int maxLimit = 100,
    int maxPages = _maxBrowseContinuationPages,
    required YouTubeCookieSnapshot cookies,
    String? referer,
    required ({List<T> items, String? continuationToken}) Function(
      Map<String, dynamic> data, {
      required int page,
      required int limit,
    }) parsePage,
    required String Function(T item) idOf,
    void Function()? onPartialPageError,
  }) async {
    try {
      return await _fetchBrowsePagesOnce<T>(
        browseId: browseId,
        logTag: logTag,
        limit: limit,
        maxLimit: maxLimit,
        maxPages: maxPages,
        cookies: cookies,
        referer: referer,
        parsePage: parsePage,
        idOf: idOf,
        onPartialPageError: onPartialPageError,
      );
    } on _InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[$logTag] Stale YouTube session detected ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: cookies);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            return await _fetchBrowsePagesOnce<T>(
              browseId: browseId,
              logTag: logTag,
              limit: limit,
              maxLimit: maxLimit,
              maxPages: maxPages,
              cookies: refreshed,
              referer: referer,
              parsePage: parsePage,
              idOf: idOf,
              onPartialPageError: onPartialPageError,
            );
          } on _InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError(logTag, retryErr);
          }
        } else {
          logger?.call('[$logTag] Cookie refresh returned no usable cookies; skipping retry');
        }
      }
      _throwPublicAuthError(logTag, e);
    }
  }

  /// Fetches authenticated Home recommendations via YouTube Innertube
  /// `/youtubei/v1/browse` (`FEwhat_to_watch`) so watch progress and resume
  /// timestamps are included. Returns an empty list if cookies are unavailable.
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    final provider = cookieProvider;
    if (provider == null) return const [];
    final snapshot = await provider.getCookies();
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return const [];
    }
    return _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEwhat_to_watch',
      logTag: 'RECS',
      limit: limit,
      cookies: snapshot,
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseRecommendationsWithFeedback(data, limit: limit);
        _cacheFeedbackTokens(parsed.feedbackTokens);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches authenticated Subscriptions feed via `FEsubscriptions` (excludes Shorts).
  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30}) async {
    final snapshot = await _requireCookies('Subscriptions');
    return _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEsubscriptions',
      logTag: 'SUBS',
      limit: limit,
      cookies: snapshot,
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseRecommendationsResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches authenticated Watch History via `FEhistory` (excludes Shorts).
  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, int? maxPages}) async {
    final result = await fetchHistoryWithStatus(limit: limit, maxPages: maxPages);
    return result.videos;
  }

  /// Fetches authenticated Watch History along with whether continuation pagination
  /// stopped early due to an error (`isPartial`).
  Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistoryWithStatus({
    int limit = 30,
    int? maxPages,
  }) async {
    final snapshot = await _requireCookies('History');
    final effectiveMaxLimit = limit > 100 ? (limit > 1000 ? 1000 : limit) : 100;
    final effectiveMaxPages = maxPages ?? (limit > 100 ? 30 : _maxBrowseContinuationPages);
    var isPartial = false;
    final videos = await _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEhistory',
      logTag: 'HISTORY',
      limit: limit,
      maxLimit: effectiveMaxLimit,
      maxPages: effectiveMaxPages,
      cookies: snapshot,
      idOf: (v) => v.id,
      onPartialPageError: () {
        isPartial = true;
      },
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseHistoryResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
    return (videos: videos, isPartial: isPartial);
  }

  /// Fetches subscribed channel display names via `FEchannels`.
  Future<List<String>> fetchSubscribedChannels({int limit = 500}) async {
    final details = await fetchSubscribedChannelDetails(limit: limit);
    return details.map((c) => c.name).toList();
  }

  /// Fetches subscribed channel metadata (`channelId`, `name`, `avatarUrl`) via `FEchannels`.
  Future<List<ChannelSummary>> fetchSubscribedChannelDetails({int limit = 500}) async {
    final snapshot = await _requireCookies('Subscribed channels');
    return _fetchBrowsePages<ChannelSummary>(
      browseId: 'FEchannels',
      logTag: 'SUB_CHANNELS',
      limit: limit,
      maxLimit: 500,
      maxPages: 10,
      cookies: snapshot,
      referer: '$_origin/feed/channels',
      idOf: (c) => c.channelId.isNotEmpty ? c.channelId : 'name:${c.name.toLowerCase()}',
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseSubscribedChannelDetailsResponse(data, limit: limit);
        return (items: parsed.channels, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Parses subscribed channel names and continuation token from `FEchannels` JSON.
  static ({List<String> channels, String? continuationToken})
      parseBrowseSubscribedChannelsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) {
    final parsed = parseBrowseSubscribedChannelDetailsResponse(data, limit: limit);
    return (
      channels: parsed.channels.map((c) => c.name).toList(),
      continuationToken: parsed.continuationToken,
    );
  }

  /// Parses subscribed channel metadata and continuation token from `FEchannels` JSON.
  /// Intentionally reads pagination tokens only from `continuationItemRenderer`
  /// inside the list/shelf items (ignoring sort-chip tokens in `header.chipBarViewModel`).
  static ({List<ChannelSummary> channels, String? continuationToken})
      parseBrowseSubscribedChannelDetailsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) {
    final rawItems = _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false));
    final seenIds = <String>{};
    final seenNames = <String>{};
    final out = <ChannelSummary>[];
    String? continuationToken;

    void handleChannelEntry(Map<String, dynamic> entry) {
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        return;
      }
      if (out.length >= limit) return;
      final renderer = entry.containsKey('channelRenderer')
          ? _asMap(entry['channelRenderer'])
          : (entry.containsKey('gridChannelRenderer')
              ? _asMap(entry['gridChannelRenderer'])
              : const <String, dynamic>{});
      if (renderer.isEmpty) return;
      final name = _extractText(renderer['title']).trim();
      if (name.isEmpty) return;
      final channelId = (renderer['channelId'] ?? '').toString().trim();
      final lowerName = name.toLowerCase();
      if (channelId.isNotEmpty) {
        if (!seenIds.add(channelId)) return;
      } else if (!seenNames.add(lowerName)) {
        return;
      }
      final avatarUrl = _pickLargestThumbnailOrEmpty(
        _asList(_asMap(renderer['thumbnail'])['thumbnails']),
      );
      out.add(
        ChannelSummary(
          channelId: channelId,
          name: name,
          avatarUrl: avatarUrl,
          isSubscribed: true,
        ),
      );
    }

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('shelfRenderer')) {
        final shelfContent = _asMap(_asMap(entry['shelfRenderer'])['content']);
        final expandedItems = _asList(
          _asMap(shelfContent['expandedShelfContentsRenderer'])['items'],
        );
        final gridItems = _asList(_asMap(shelfContent['gridRenderer'])['items']);
        for (final child in [...expandedItems, ...gridItems]) {
          handleChannelEntry(_asMap(child));
        }
        continue;
      }
      if (entry.containsKey('gridRenderer')) {
        for (final child in _asList(_asMap(entry['gridRenderer'])['items'])) {
          handleChannelEntry(_asMap(child));
        }
        continue;
      }
      handleChannelEntry(entry);
    }

    return (channels: out, continuationToken: continuationToken);
  }

  /// Fetches authenticated user playlists via `FEplaylist_aggregation`.
  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50}) async {
    final snapshot = await _requireCookies('Playlists');
    return _fetchBrowsePages<PlaylistSummary>(
      browseId: 'FEplaylist_aggregation',
      logTag: 'PLAYLISTS',
      limit: limit,
      cookies: snapshot,
      idOf: (p) => p.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowsePlaylistsResponse(data, limit: limit);
        return (items: parsed.playlists, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches videos inside a YouTube playlist (`VL<playlistId>`).
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
  }) async {
    final snapshot = await _requireCookies('Playlist videos');
    final trimmedId = playlistId.trim();
    final browseId = trimmedId.startsWith('VL') ? trimmedId : 'VL$trimmedId';
    final rawListId = trimmedId.startsWith('VL') ? trimmedId.substring(2) : trimmedId;
    String title = '';
    String subtitle = '';

    final videos = await _fetchBrowsePages<RecommendedVideo>(
      browseId: browseId,
      logTag: 'PLAYLIST',
      limit: limit,
      cookies: snapshot,
      referer: rawListId.isNotEmpty ? '$_origin/playlist?list=$rawListId' : '$_origin/',
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowsePlaylistVideosResponse(data, limit: limit);
        if (page == 0) {
          title = parsed.title;
          subtitle = parsed.subtitle;
        }
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );

    return PlaylistVideosData(
      playlistId: trimmedId,
      title: title,
      subtitle: subtitle,
      videos: videos,
    );
  }

  /// Normalizes YouTube watch progress for thumbnail display and playback resume.
  static ({int? watchedPercent, int? resumePositionSeconds}) normalizeWatchProgress({
    required bool isLive,
    int? rawPercent,
    int? rawStartSeconds,
    int? durationSeconds,
  }) {
    if (isLive) {
      return (watchedPercent: null, resumePositionSeconds: null);
    }
    final percent = (rawPercent != null && rawPercent > 0)
        ? (rawPercent > 100 ? 100 : rawPercent)
        : null;

    int? candidate;
    if (rawStartSeconds != null && rawStartSeconds > 0) {
      candidate = rawStartSeconds;
    } else if (percent != null &&
        percent < 95 &&
        durationSeconds != null &&
        durationSeconds > 0) {
      candidate = ((durationSeconds * percent) / 100).round();
    }

    int? resumeSec = candidate;
    if (resumeSec != null &&
        (resumeSec <= 0 ||
            (percent != null && percent >= 95) ||
            (durationSeconds != null &&
                durationSeconds > 0 &&
                resumeSec >= durationSeconds - 5))) {
      resumeSec = null;
    }

    return (watchedPercent: percent, resumePositionSeconds: resumeSec);
  }

  static bool _isShortVideoRenderer(Map<String, dynamic> vr) =>
      _asMap(vr['navigationEndpoint']).containsKey('reelWatchEndpoint');

  /// Parses video items and continuation token from YouTube `/youtubei/v1/browse` JSON.
  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseRecommendationsResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    final parsed = _parseBrowseRecommendationsInternal(
      data,
      limit: limit,
      includeFeedback: false,
    );
    return (videos: parsed.videos, continuationToken: parsed.continuationToken);
  }

  /// Parses Home recommendations along with per-video feedback tokens for
  /// "Not interested" and "Don't recommend channel".
  static ({
    List<RecommendedVideo> videos,
    String? continuationToken,
    Map<String, VideoFeedbackTokens> feedbackTokens,
  }) parseBrowseRecommendationsWithFeedback(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    return _parseBrowseRecommendationsInternal(
      data,
      limit: limit,
      includeFeedback: true,
    );
  }

  static ({
    List<RecommendedVideo> videos,
    String? continuationToken,
    Map<String, VideoFeedbackTokens> feedbackTokens,
  }) _parseBrowseRecommendationsInternal(
    Map<String, dynamic> data, {
    required int limit,
    required bool includeFeedback,
  }) {
    final rawItems = _collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    final feedbackTokens = <String, VideoFeedbackTokens>{};
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = _asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      RecommendedVideo? parsed;
      VideoFeedbackTokens? tokens;
      if (itemMap.containsKey('lockupViewModel')) {
        final vm = _asMap(itemMap['lockupViewModel']);
        if (includeFeedback) {
          tokens = _extractLockupFeedbackTokens(vm);
        }
        parsed = _parseLockupViewModel(vm, feedbackTokens: tokens);
      } else if (itemMap.containsKey('videoRenderer')) {
        final vr = _asMap(itemMap['videoRenderer']);
        if (!_isShortVideoRenderer(vr)) {
          if (includeFeedback) {
            tokens = _extractVideoRendererFeedbackTokens(vr);
          }
          parsed = _parseVideoRenderer(
            vr,
            preferOwnerText: true,
            feedbackTokens: tokens,
          );
        }
      }
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      if (includeFeedback && tokens != null && !tokens.isEmpty) {
        feedbackTokens[parsed.id] = tokens;
      }
      out.add(parsed);
    }

    return (
      videos: out,
      continuationToken: continuationToken,
      feedbackTokens: feedbackTokens,
    );
  }

  static VideoFeedbackTokens _extractLockupFeedbackTokens(Map<String, dynamic> vm) {
    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final showSheet = _asMap(
      _asMap(
        _asMap(_asMap(metaVm['menuButton'])['buttonViewModel'])['onTap'],
      )['innertubeCommand'],
    )['showSheetCommand'];
    final sheetContent = _asMap(
      _asMap(
        _asMap(_asMap(showSheet)['panelLoadingStrategy'])['inlineContent'],
      )['sheetViewModel'],
    )['content'];
    final items = _asList(_asMap(_asMap(sheetContent)['listViewModel'])['listItems']);

    String? notInterested;
    String? dontRecommendChannel;
    for (final rawItem in items) {
      final li = _asMap(_asMap(rawItem)['listItemViewModel']);
      if (li.isEmpty) continue;
      final endpoint = _asMap(
        _asMap(
          _asMap(
            _asMap(_asMap(li['rendererContext'])['commandContext'])['onTap'],
          )['innertubeCommand'],
        )['feedbackEndpoint'],
      );
      final token = (endpoint['feedbackToken'] ?? '').toString().trim();
      if (token.isEmpty) continue;

      final sources = _asList(_asMap(li['leadingImage'])['sources']);
      final iconName = sources.isNotEmpty
          ? (_asMap(_asMap(sources.first)['clientResource'])['imageName'] ?? '')
              .toString()
              .trim()
              .toUpperCase()
          : '';
      final title = (_asMap(li['title'])['content'] ?? '').toString().trim().toLowerCase();

      if (iconName == 'HIDE' || title == 'not interested') {
        notInterested ??= token;
      } else if (iconName == 'REMOVE' || title == "don't recommend channel") {
        dontRecommendChannel ??= token;
      }
    }
    return VideoFeedbackTokens(
      notInterested: notInterested,
      dontRecommendChannel: dontRecommendChannel,
    );
  }

  static VideoFeedbackTokens _extractVideoRendererFeedbackTokens(Map<String, dynamic> vr) {
    final items = _asList(_asMap(_asMap(vr['menu'])['menuRenderer'])['items']);
    String? notInterested;
    String? dontRecommendChannel;
    for (final rawItem in items) {
      final msr = _asMap(_asMap(rawItem)['menuServiceItemRenderer']);
      if (msr.isEmpty) continue;
      final token = (_asMap(
        _asMap(msr['serviceEndpoint'])['feedbackEndpoint'],
      )['feedbackToken'] ??
              '')
          .toString()
          .trim();
      if (token.isEmpty) continue;

      final iconType = (_asMap(msr['icon'])['iconType'] ?? '').toString().trim().toUpperCase();
      final title = _extractText(msr['text']).toLowerCase();
      if (iconType == 'NOT_INTERESTED' || iconType == 'HIDE' || title == 'not interested') {
        notInterested ??= token;
      } else if (iconType == 'REMOVE_CIRCLE_OUTLINE' ||
          iconType == 'REMOVE' ||
          title == "don't recommend channel") {
        dontRecommendChannel ??= token;
      }
    }
    return VideoFeedbackTokens(
      notInterested: notInterested,
      dontRecommendChannel: dontRecommendChannel,
    );
  }

  /// Parses video items and continuation token from YouTube `/youtubei/v1/browse` (`FEhistory`) JSON.
  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseHistoryResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    final rawItems = _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false));
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (entry.containsKey('reelShelfRenderer') || entry.containsKey('shortsLockupViewModel')) {
        continue;
      }

      RecommendedVideo? parsed;
      if (entry.containsKey('lockupViewModel')) {
        parsed = _parseLockupViewModel(_asMap(entry['lockupViewModel']));
      } else if (entry.containsKey('videoRenderer')) {
        final vr = _asMap(entry['videoRenderer']);
        if (!_isShortVideoRenderer(vr)) {
          parsed = _parseVideoRenderer(vr, preferOwnerText: true);
        }
      }
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (videos: out, continuationToken: continuationToken);
  }

  /// Parses playlist cards and continuation token from `FEplaylist_aggregation` JSON.
  static ({List<PlaylistSummary> playlists, String? continuationToken})
      parseBrowsePlaylistsResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) {
    final rawItems = _collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <PlaylistSummary>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = _asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      if (!itemMap.containsKey('lockupViewModel')) continue;

      final parsed = _parsePlaylistLockupViewModel(_asMap(itemMap['lockupViewModel']));
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (playlists: out, continuationToken: continuationToken);
  }

  /// Parses playlist header and videos from a `VL<playlistId>` browse response.
  static ({String title, String subtitle, List<RecommendedVideo> videos, String? continuationToken})
      parseBrowsePlaylistVideosResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) {
    final header = _asMap(data['header']);
    String title = '';
    String subtitle = '';
    if (header.containsKey('playlistHeaderRenderer')) {
      final phr = _asMap(header['playlistHeaderRenderer']);
      title = _extractText(phr['title']);
      subtitle = _extractText(phr['numVideosText']);
    } else if (header.containsKey('pageHeaderRenderer')) {
      final phr = _asMap(header['pageHeaderRenderer']);
      final vm = _asMap(_asMap(phr['content'])['pageHeaderViewModel']);
      final dynamicTitle =
          (_asMap(_asMap(_asMap(vm['title'])['dynamicTextViewModel'])['text'])['content'] ?? '')
              .toString()
              .trim();
      title = dynamicTitle.isNotEmpty
          ? dynamicTitle
          : (phr['pageTitle'] ?? '').toString().trim();
      final rows = _asList(_asMap(_asMap(vm['metadata'])['contentMetadataViewModel'])['metadataRows']);
      subtitle = _joinMetadataRows(rows, skipBoilerplate: false);
    }

    final rawItems = <dynamic>[];
    for (final rawInner in _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false))) {
      final inner = _asMap(rawInner);
      if (inner.containsKey('playlistVideoListRenderer')) {
        rawItems.addAll(_asList(_asMap(inner['playlistVideoListRenderer'])['contents']));
      } else if (inner.containsKey('continuationItemRenderer') ||
          inner.containsKey('playlistVideoRenderer')) {
        rawItems.add(inner);
      }
    }

    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (!entry.containsKey('playlistVideoRenderer')) continue;

      final parsed = _parseVideoRenderer(
        _asMap(entry['playlistVideoRenderer']),
        preferOwnerText: false,
      );
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (
      title: title,
      subtitle: subtitle,
      videos: out,
      continuationToken: continuationToken,
    );
  }

  static List<dynamic> _collectSelectedTabItems(
    Map<String, dynamic> data, {
    required bool gridMode,
  }) {
    final rawItems = <dynamic>[];
    final tabs = _asList(_asMap(_asMap(data['contents'])['twoColumnBrowseResultsRenderer'])['tabs']);
    for (final rawTab in tabs) {
      final tr = _asMap(_asMap(rawTab)['tabRenderer']);
      if (tr['selected'] == true) {
        final content = _asMap(tr['content']);
        rawItems.addAll(
          _asList(_asMap(content[gridMode ? 'richGridRenderer' : 'sectionListRenderer'])['contents']),
        );
        break;
      }
    }
    for (final rawAction in _asList(data['onResponseReceivedActions'])) {
      final action = _asMap(_asMap(rawAction)['appendContinuationItemsAction']);
      rawItems.addAll(_asList(action['continuationItems']));
    }
    return rawItems;
  }

  static List<dynamic> _unwrapItemSections(List<dynamic> items) {
    final unwrapped = <dynamic>[];
    for (final raw in items) {
      final entry = _asMap(raw);
      if (entry.containsKey('itemSectionRenderer')) {
        unwrapped.addAll(_asList(_asMap(entry['itemSectionRenderer'])['contents']));
      } else {
        unwrapped.add(entry);
      }
    }
    return unwrapped;
  }

  static String? _extractContinuationToken(Map<String, dynamic> entry) {
    final token = (_asMap(
      _asMap(_asMap(entry['continuationItemRenderer'])['continuationEndpoint'])[
          'continuationCommand'],
    )['token'] ??
            '')
        .toString()
        .trim();
    return token.isEmpty ? null : token;
  }

  static PlaylistSummary? _parsePlaylistLockupViewModel(Map<String, dynamic> vm) {
    final contentType = (vm['contentType'] ?? '').toString();
    if (contentType != 'LOCKUP_CONTENT_TYPE_PLAYLIST') return null;

    final id = (vm['contentId'] ?? '').toString().trim();
    if (id.isEmpty) return null;

    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final title = (_asMap(metaVm['title'])['content'] ?? '').toString().trim();
    if (title.isEmpty) return null;

    final rows = _asList(_asMap(_asMap(metaVm['metadata'])['contentMetadataViewModel'])['metadataRows']);
    final subtitle = _joinMetadataRows(rows, skipBoilerplate: true);

    final primaryThumb = _asMap(
      _asMap(_asMap(vm['contentImage'])['collectionThumbnailViewModel'])['primaryThumbnail'],
    )['thumbnailViewModel'];
    final thumbVm = _asMap(primaryThumb ?? _asMap(vm['contentImage'])['thumbnailViewModel']);
    final thumbnailUrl = _pickLargestThumbnailOrEmpty(_asList(_asMap(thumbVm['image'])['sources']));

    String videoCountText = '';
    for (final rawOverlay in _asList(thumbVm['overlays'])) {
      final badges = _asList(
        _asMap(_asMap(rawOverlay)['thumbnailOverlayBadgeViewModel'])['thumbnailBadges'],
      );
      for (final rawBadge in badges) {
        final text = (_asMap(_asMap(rawBadge)['thumbnailBadgeViewModel'])['text'] ?? '')
            .toString()
            .trim();
        if (text.isNotEmpty) {
          videoCountText = text;
          break;
        }
      }
      if (videoCountText.isNotEmpty) break;
    }

    return PlaylistSummary(
      id: id,
      title: title,
      subtitle: subtitle,
      thumbnailUrl: thumbnailUrl,
      videoCountText: videoCountText,
    );
  }

  static String _joinMetadataRows(List<dynamic> rows, {required bool skipBoilerplate}) {
    final parts = <String>[];
    for (final rawRow in rows) {
      for (final rawPart in _asList(_asMap(rawRow)['metadataParts'])) {
        final text = (_asMap(_asMap(rawPart)['text'])['content'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        if (skipBoilerplate) {
          final lower = text.toLowerCase();
          if (lower == 'playlist' || lower == 'view full playlist') continue;
        }
        parts.add(text);
      }
    }
    return parts.join(' • ');
  }

  /// Parses related video items from YouTube `/youtubei/v1/next` JSON.
  static List<RecommendedVideo> parseNextResponse(
    Map<String, dynamic> data, {
    required String excludeVideoId,
    int limit = 20,
  }) {
    final results = _asList(
      _asMap(
        _asMap(
          _asMap(_asMap(data['contents'])['twoColumnWatchNextResults'])['secondaryResults'],
        )['secondaryResults'],
      )['results'],
    );
    if (results.isEmpty) return const [];

    final items = _unwrapItemSections(results);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    for (final raw in items) {
      if (out.length >= limit) break;
      final map = _asMap(raw);
      RecommendedVideo? parsed;
      if (map.containsKey('lockupViewModel')) {
        parsed = _parseLockupViewModel(_asMap(map['lockupViewModel']));
      } else if (map.containsKey('compactVideoRenderer')) {
        parsed = _parseCompactVideoRenderer(_asMap(map['compactVideoRenderer']));
      }
      if (parsed == null) continue;
      if (parsed.id.isEmpty || parsed.id == excludeVideoId || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }
    return out;
  }

  static RecommendedVideo? _parseLockupViewModel(
    Map<String, dynamic> vm, {
    VideoFeedbackTokens? feedbackTokens,
  }) {
    final contentType = (vm['contentType'] ?? '').toString();
    if (contentType.isNotEmpty && contentType != 'LOCKUP_CONTENT_TYPE_VIDEO') {
      return null;
    }
    final videoId = (vm['contentId'] ?? '').toString().trim();
    if (videoId.isEmpty) return null;

    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final title = (_asMap(metaVm['title'])['content'] ?? '').toString().trim();
    if (title.isEmpty) return null;

    final rows = _asList(_asMap(_asMap(metaVm['metadata'])['contentMetadataViewModel'])['metadataRows']);
    final channel = _firstTextFromRow(rows, 0);
    final uploadDate = _extractRelativeDate(rows);
    final onTap = _asMap(
      _asMap(
        _asMap(_asMap(metaVm['image'])['decoratedAvatarViewModel'])['rendererContext'],
      )['commandContext'],
    )['onTap'];
    final browseEndpoint = _asMap(_asMap(_asMap(onTap)['innertubeCommand'])['browseEndpoint']);
    final channelId = (browseEndpoint['browseId'] ?? '').toString();

    final thumbVm = _asMap(_asMap(vm['contentImage'])['thumbnailViewModel']);
    final thumbnailUrl = _pickLargestThumbnail(
      _asList(_asMap(thumbVm['image'])['sources']),
      videoId,
    );

    String badgeText = '';
    var isLive = false;
    int? rawPercent;
    for (final overlay in _asList(thumbVm['overlays'])) {
      final overlayMap = _asMap(overlay);
      final bottom = _asMap(overlayMap['thumbnailBottomOverlayViewModel']);
      if (rawPercent == null) {
        final progressVm = _asMap(_asMap(bottom['progressBar'])['thumbnailOverlayProgressBarViewModel']);
        final directProgressVm = _asMap(overlayMap['thumbnailOverlayProgressBarViewModel']);
        final pctNum = progressVm['startPercent'] ?? directProgressVm['startPercent'];
        if (pctNum is num) rawPercent = pctNum.round();
      }
      if (badgeText.isEmpty) {
        final badges = _asList(bottom['badges']);
        for (final b in badges) {
          final bvm = _asMap(_asMap(b)['thumbnailBadgeViewModel']);
          final text = (bvm['text'] ?? '').toString().trim();
          final style = (bvm['badgeStyle'] ?? '').toString();
          if (text.isNotEmpty) {
            badgeText = text;
            if (style.contains('LIVE') || text.toUpperCase() == 'LIVE') {
              isLive = true;
            }
            break;
          }
        }
      }
    }

    final onTapWatch = _asMap(
      _asMap(
        _asMap(_asMap(vm['rendererContext'])['commandContext'])['onTap'],
      )['innertubeCommand'],
    )['watchEndpoint'];
    final inlineWatch = _asMap(
      _asMap(
        _asMap(_asMap(vm['itemPlayback'])['inlinePlayerData'])['onSelect'],
      )['innertubeCommand'],
    )['watchEndpoint'];
    final startNum =
        _asMap(onTapWatch)['startTimeSeconds'] ?? _asMap(inlineWatch)['startTimeSeconds'];
    final rawStartSeconds = startNum is num ? startNum.round() : null;

    final durationSeconds = isLive ? null : parseDurationText(badgeText);
    final progress = normalizeWatchProgress(
      isLive: isLive,
      rawPercent: rawPercent,
      rawStartSeconds: rawStartSeconds,
      durationSeconds: durationSeconds,
    );
    return RecommendedVideo(
      id: videoId,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: thumbnailUrl,
      durationSeconds: durationSeconds,
      durationText: isLive ? 'LIVE' : badgeText,
      isLive: isLive,
      uploadDate: uploadDate,
      watchedPercent: progress.watchedPercent,
      resumePositionSeconds: progress.resumePositionSeconds,
      canMarkNotInterested: feedbackTokens?.notInterested != null,
      canDontRecommendChannel: feedbackTokens?.dontRecommendChannel != null,
    );
  }

  static RecommendedVideo? _parseCompactVideoRenderer(Map<String, dynamic> r) =>
      _parseVideoRenderer(r, preferOwnerText: false);

  static RecommendedVideo? _parseVideoRenderer(
    Map<String, dynamic> r, {
    required bool preferOwnerText,
    VideoFeedbackTokens? feedbackTokens,
  }) {
    final videoId = (r['videoId'] ?? '').toString().trim();
    if (videoId.isEmpty) return null;

    final title = _extractText(r['title']);
    if (title.isEmpty) return null;

    final bylineNode = preferOwnerText
        ? (r['ownerText'] ?? r['shortBylineText'])
        : (r['shortBylineText'] ?? r['ownerText']);
    final bylineRuns = _asList(_asMap(bylineNode)['runs']);
    final firstRun = bylineRuns.isNotEmpty ? _asMap(bylineRuns.first) : const <String, dynamic>{};
    final channel = (firstRun['text'] ?? _extractText(bylineNode)).toString().trim();
    final channelId = (_asMap(_asMap(firstRun['navigationEndpoint'])['browseEndpoint'])['browseId'] ?? '')
        .toString();

    final thumbnailUrl = _pickLargestThumbnail(
      _asList(_asMap(r['thumbnail'])['thumbnails']),
      videoId,
    );
    final rawLengthText = _extractText(r['lengthText']);
    final isLive = rawLengthText.toUpperCase() == 'LIVE';
    var lengthText = rawLengthText;
    int? durationSeconds = isLive ? null : parseDurationText(rawLengthText);
    if (!isLive && durationSeconds == null) {
      final fallbackSec = int.tryParse((r['lengthSeconds'] ?? '').toString().trim());
      if (fallbackSec != null && fallbackSec > 0) {
        durationSeconds = fallbackSec;
        lengthText = formatDurationSeconds(fallbackSec);
      }
    }
    var uploadDate = _extractText(r['publishedTimeText']).replaceAll('\u00a0', ' ');
    if (uploadDate.isEmpty) {
      final infoText = _extractText(r['videoInfo']).replaceAll('\u00a0', ' ');
      for (final segment in infoText.split('•')) {
        final trimmed = segment.trim();
        if (trimmed.isNotEmpty && _relativeDateRegex.hasMatch(trimmed)) {
          uploadDate = trimmed;
          break;
        }
      }
    }

    int? rawPercent;
    for (final overlay in _asList(r['thumbnailOverlays'])) {
      final resumeRenderer = _asMap(_asMap(overlay)['thumbnailOverlayResumePlaybackRenderer']);
      final pctNum = resumeRenderer['percentDurationWatched'];
      if (pctNum is num) {
        rawPercent = pctNum.round();
        break;
      }
    }
    final startNum = _asMap(_asMap(r['navigationEndpoint'])['watchEndpoint'])['startTimeSeconds'];
    final rawStartSeconds = startNum is num ? startNum.round() : null;
    final progress = normalizeWatchProgress(
      isLive: isLive,
      rawPercent: rawPercent,
      rawStartSeconds: rawStartSeconds,
      durationSeconds: durationSeconds,
    );

    return RecommendedVideo(
      id: videoId,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: thumbnailUrl,
      durationSeconds: durationSeconds,
      durationText: isLive ? 'LIVE' : lengthText,
      isLive: isLive,
      uploadDate: uploadDate,
      watchedPercent: progress.watchedPercent,
      resumePositionSeconds: progress.resumePositionSeconds,
      canMarkNotInterested: feedbackTokens?.notInterested != null,
      canDontRecommendChannel: feedbackTokens?.dontRecommendChannel != null,
    );
  }

  /// Formats integer seconds as `"M:SS"` or `"H:MM:SS"`.
  static String formatDurationSeconds(int seconds) {
    final safe = seconds < 0 ? 0 : seconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Parses `"MM:SS"` or `"H:MM:SS"` into integer seconds, returning `null` if invalid.
  static int? parseDurationText(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    var total = 0;
    for (final p in parts) {
      final value = int.tryParse(p);
      if (value == null || value < 0) return null;
      total = total * 60 + value;
    }
    return total;
  }

  static String _pickLargestThumbnailOrEmpty(List<dynamic> sources) {
    String bestUrl = '';
    var bestWidth = -1;
    for (final item in sources) {
      final m = _asMap(item);
      final rawUrl = (m['url'] ?? '').toString().trim();
      if (rawUrl.isEmpty) continue;
      final width = (m['width'] as num?)?.toInt() ?? 0;
      if (width >= bestWidth) {
        bestWidth = width;
        bestUrl = rawUrl.startsWith('//') ? 'https:$rawUrl' : rawUrl;
      }
    }
    return bestUrl;
  }

  static String _pickLargestThumbnail(List<dynamic> sources, String videoId) {
    final best = _pickLargestThumbnailOrEmpty(sources);
    if (best.isNotEmpty) return best;
    return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
  }

  static String _firstTextFromRow(List<dynamic> rows, int index) {
    if (index < 0 || index >= rows.length) return '';
    final parts = _asList(_asMap(rows[index])['metadataParts']);
    if (parts.isEmpty) return '';
    return (_asMap(_asMap(parts.first)['text'])['content'] ?? '').toString().trim();
  }

  static String _extractRelativeDate(List<dynamic> rows) {
    for (var i = 1; i < rows.length; i++) {
      final parts = _asList(_asMap(rows[i])['metadataParts']);
      for (final p in parts) {
        final raw = (_asMap(_asMap(p)['text'])['content'] ?? '').toString();
        final normalized = raw.replaceAll('\u00a0', ' ').trim();
        if (normalized.isNotEmpty && _relativeDateRegex.hasMatch(normalized)) {
          return normalized;
        }
      }
    }
    return '';
  }

  static String _extractText(dynamic node) {
    final map = _asMap(node);
    final simple = (map['simpleText'] ?? '').toString().trim();
    if (simple.isNotEmpty) return simple;
    final runs = _asList(map['runs']);
    if (runs.isEmpty) return '';
    return runs.map((r) => (_asMap(r)['text'] ?? '').toString()).join().trim();
  }

  static Map<String, dynamic> _asMap(dynamic value) =>
      value is Map<String, dynamic> ? value : const {};

  static List<dynamic> _asList(dynamic value) => value is List<dynamic> ? value : const [];

  void close() {
    _ownedHttpClient?.close(force: true);
  }
}
