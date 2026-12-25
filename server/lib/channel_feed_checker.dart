import 'dart:async';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import 'browse_cache.dart';
import 'http_client_utils.dart';
import 'myou_server_config.dart';

/// Minimal metadata for a non-Short upload parsed from a YouTube Atom RSS feed.
class ChannelFeedVideo {
  final String videoId;
  final DateTime publishedAt;

  const ChannelFeedVideo({
    required this.videoId,
    required this.publishedAt,
  });
}

typedef FeedGetTransport = Future<({int statusCode, String body})> Function(Uri uri);

/// Fetches and caches public YouTube Atom RSS feeds (`videos.xml?channel_id=UC...`)
/// so the server can surface new non-Short uploads without requiring subscriptions.
class ChannelFeedChecker {
  static const Duration defaultTtl = Duration(minutes: 15);
  static const Duration defaultFailureCooldown = Duration(minutes: 5);
  static const int defaultConcurrency = 5;
  static const Duration defaultRequestTimeout = Duration(seconds: 5);

  static final RegExp _ucChannelIdRegex = kStrictUcChannelIdRegex;
  static final RegExp _entryRegex =
      RegExp(r'<entry\b[^>]*>([\s\S]*?)</entry>', caseSensitive: false);
  static final RegExp _videoIdRegex =
      RegExp(r'<yt:videoId>\s*([A-Za-z0-9_-]{3,32})\s*</yt:videoId>', caseSensitive: false);
  static final RegExp _publishedRegex =
      RegExp(r'<published>\s*([^<]+?)\s*</published>', caseSensitive: false);
  static final RegExp _feedTagRegex = RegExp(r'<feed[\s>]', caseSensitive: false);
  static final RegExp _linkTagRegex = RegExp(r'<link\b([^>]*)>', caseSensitive: false);
  static final RegExp _hrefRegex =
      RegExp(r'''\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')''', caseSensitive: false);

  static const int maxCacheEntries = 500;
  static const int _maxFeedBytes = 2 * 1024 * 1024;
  final int _concurrency;
  final Duration _requestTimeout;
  final Duration _failureCooldown;
  final DateTime Function() _clock;
  final void Function(String) _logger;
  final FeedGetTransport? _transport;
  final HttpClient? _ownedHttpClient;
  final EpochTtlCache<String, List<ChannelFeedVideo>?> _cache;
  final Map<String, DateTime> _failedUntil = {};

  ChannelFeedChecker({
    Duration ttl = defaultTtl,
    Duration failureCooldown = defaultFailureCooldown,
    int concurrency = defaultConcurrency,
    Duration requestTimeout = defaultRequestTimeout,
    FeedGetTransport? getTransport,
    DateTime Function()? clock,
    void Function(String)? logger,
  })  : _concurrency = concurrency < 1 ? 1 : concurrency,
        _requestTimeout = requestTimeout,
        _failureCooldown = failureCooldown,
        _clock = (() => (clock ?? DateTime.now)().toUtc()),
        _logger = logger ?? _defaultLogger,
        _cache = EpochTtlCache<String, List<ChannelFeedVideo>?>(
          defaultTtl: ttl,
          maxEntries: maxCacheEntries,
          clock: () => (clock ?? DateTime.now)().toUtc(),
        ),
        _ownedHttpClient = getTransport == null
            ? (HttpClient()
              ..connectionTimeout = requestTimeout
              ..idleTimeout = const Duration(seconds: 15))
            : null,
        _transport = getTransport;

  static void _defaultLogger(String message) => stderr.writeln(message);

  static bool isValidChannelId(String channelId) => _ucChannelIdRegex.hasMatch(channelId.trim());

  /// Parses `<entry>` elements from YouTube's Atom XML feed, skipping `/shorts/`
  /// entries and ignoring entries missing a valid video ID or ISO-8601 timestamp.
  static List<ChannelFeedVideo> parseAtomFeed(String xml) {
    final results = <ChannelFeedVideo>[];
    for (final match in _entryRegex.allMatches(xml)) {
      final entry = match.group(1) ?? '';
      final idMatch = _videoIdRegex.firstMatch(entry);
      final publishedMatch = _publishedRegex.firstMatch(entry);
      if (idMatch == null || publishedMatch == null) continue;

      final publishedAt = DateTime.tryParse(publishedMatch.group(1)!.trim())?.toUtc();
      if (publishedAt == null) continue;

      if (_isShortsEntry(entry)) continue;

      results.add(ChannelFeedVideo(
        videoId: idMatch.group(1)!.trim(),
        publishedAt: publishedAt,
      ));
    }
    return results;
  }

  static final RegExp _relAttrRegex =
      RegExp(r'''\brel\s*=\s*(?:"([^"]*)"|'([^']*)')''', caseSensitive: false);

  static bool _isShortsEntry(String entryXml) {
    for (final linkMatch in _linkTagRegex.allMatches(entryXml)) {
      final attrs = linkMatch.group(1) ?? '';
      final relMatch = _relAttrRegex.firstMatch(attrs);
      final rel = (relMatch?.group(1) ?? relMatch?.group(2))?.toLowerCase();
      if (rel != null && rel != 'alternate') continue;
      final hrefMatch = _hrefRegex.firstMatch(attrs);
      final href = (hrefMatch?.group(1) ?? hrefMatch?.group(2) ?? '').toLowerCase();
      if (href.contains('/shorts/')) return true;
    }
    return false;
  }

  /// Fetches latest non-Short uploads for valid `UC...` channel IDs with bounded
  /// concurrency, TTL caching, and per-channel error isolation.
  Future<Map<String, List<ChannelFeedVideo>>> fetchLatestUploads(
    Iterable<String> channelIds, {
    bool forceRefresh = false,
  }) async {
    final uniqueValid = <String>{};
    for (final raw in channelIds) {
      final id = raw.trim();
      if (isValidChannelId(id)) uniqueValid.add(id);
    }

    final results = <String, List<ChannelFeedVideo>>{};
    final toFetch = <String>[];
    final now = _clock();
    for (final id in uniqueValid) {
      if (!forceRefresh) {
        final cached = _cache.getFresh(id);
        if (cached != null && cached.value != null) {
          results[id] = cached.value!;
          continue;
        }
        final cooldownUntil = _failedUntil[id];
        if (cooldownUntil != null) {
          if (now.isBefore(cooldownUntil)) {
            continue;
          }
          _failedUntil.remove(id);
        }
      }
      toFetch.add(id);
    }

    if (toFetch.isEmpty) return results;

    var nextIndex = 0;
    final workerCount = toFetch.length < _concurrency ? toFetch.length : _concurrency;

    Future<void> runWorker() async {
      while (true) {
        final idx = nextIndex++;
        if (idx >= toFetch.length) return;
        final channelId = toFetch[idx];
        final fetched = await _cache.getOrFetch(
          key: channelId,
          forceRefresh: forceRefresh,
          fetch: () => _fetchOne(channelId),
          shouldCache: (videos) => videos != null,
        );
        final videos = fetched.entry.value;
        if (videos != null) {
          _failedUntil.remove(channelId);
          results[channelId] = videos;
        } else if (_failureCooldown > Duration.zero &&
            _cache.getFresh(channelId) == null &&
            !_cache.hasInFlight(channelId)) {
          _failedUntil.remove(channelId);
          while (_failedUntil.length >= maxCacheEntries) {
            _failedUntil.remove(_failedUntil.keys.first);
          }
          _failedUntil[channelId] = _clock().add(_failureCooldown);
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => runWorker()));
    return results;
  }

  Future<List<ChannelFeedVideo>?> _fetchOne(String channelId) async {
    final uri = Uri.https('www.youtube.com', '/feeds/videos.xml', {'channel_id': channelId});
    final transport = _transport;
    try {
      final resp = transport != null
          ? await transport(uri).timeout(
              _requestTimeout,
              onTimeout: () =>
                  throw TimeoutException('RSS feed request timed out', _requestTimeout),
            )
          : await _httpGet(uri);
      if (resp.statusCode != HttpStatus.ok) {
        _logger('[CHANNEL_FEED] $channelId -> HTTP ${resp.statusCode}');
        return null;
      }
      if (!_feedTagRegex.hasMatch(resp.body)) {
        _logger('[CHANNEL_FEED] $channelId -> non-Atom HTTP 200 response');
        return null;
      }
      return List.unmodifiable(parseAtomFeed(resp.body));
    } catch (e) {
      _logger('[CHANNEL_FEED] $channelId fetch failed: ${formatSafeUpstreamError(e)}');
      return null;
    }
  }

  Future<({int statusCode, String body})> _httpGet(Uri uri) async {
    final client = _ownedHttpClient!;
    final deadline = DateTime.now().add(_requestTimeout);
    final resp = await sendHttpRequestWithTimeout(
      client,
      'GET',
      uri,
      timeout: remainingUntil(
        deadline,
        message: 'RSS feed request timed out',
        totalTimeout: _requestTimeout,
      ),
      timeoutMessage: 'RSS feed request timed out',
      configure: (req) {
        req.followRedirects = false;
        req.headers.set(HttpHeaders.userAgentHeader, kDesktopUserAgent);
      },
    );
    if (resp.statusCode != HttpStatus.ok) {
      await cancelHttpResponse(resp);
      return (statusCode: resp.statusCode, body: '');
    }
    final body = await readUtf8StreamWithTimeout(
      resp,
      _requestTimeout,
      deadline: deadline,
      timeoutMessage: 'RSS feed request timed out',
      maxBytes: _maxFeedBytes,
    );
    return (statusCode: resp.statusCode, body: body);
  }

  void close() {
    _ownedHttpClient?.close(force: true);
  }
}
