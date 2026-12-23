import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

class _CachedFeed {
  final List<ChannelFeedVideo> videos;
  final DateTime expiresAt;

  const _CachedFeed(this.videos, this.expiresAt);
}

/// Fetches and caches public YouTube Atom RSS feeds (`videos.xml?channel_id=UC...`)
/// so the server can surface new non-Short uploads without requiring subscriptions.
class ChannelFeedChecker {
  static const Duration defaultTtl = Duration(minutes: 15);
  static const int defaultConcurrency = 5;
  static const Duration defaultRequestTimeout = Duration(seconds: 5);

  static final RegExp _ucChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
  static final RegExp _entryRegex = RegExp(r'<entry\b[^>]*>([\s\S]*?)</entry>', caseSensitive: false);
  static final RegExp _videoIdRegex =
      RegExp(r'<yt:videoId>\s*([A-Za-z0-9_-]{3,32})\s*</yt:videoId>', caseSensitive: false);
  static final RegExp _publishedRegex =
      RegExp(r'<published>\s*([^<]+?)\s*</published>', caseSensitive: false);
  static final RegExp _feedTagRegex = RegExp(r'<feed[\s>]', caseSensitive: false);
  static final RegExp _linkTagRegex = RegExp(r'<link\b([^>]*)>', caseSensitive: false);
  static final RegExp _hrefRegex =
      RegExp(r'''\bhref\s*=\s*(?:"([^"]*)"|'([^']*)')''', caseSensitive: false);

  final Duration _ttl;
  final int _concurrency;
  final Duration _requestTimeout;
  final DateTime Function() _clock;
  final void Function(String) _logger;
  final FeedGetTransport? _transport;
  final HttpClient? _ownedHttpClient;
  final Map<String, _CachedFeed> _cache = {};

  ChannelFeedChecker({
    Duration ttl = defaultTtl,
    int concurrency = defaultConcurrency,
    Duration requestTimeout = defaultRequestTimeout,
    FeedGetTransport? getTransport,
    DateTime Function()? clock,
    void Function(String)? logger,
  })  : _ttl = ttl,
        _concurrency = concurrency < 1 ? 1 : concurrency,
        _requestTimeout = requestTimeout,
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _logger = logger ?? print,
        _ownedHttpClient = getTransport == null
            ? (HttpClient()
              ..connectionTimeout = requestTimeout
              ..idleTimeout = const Duration(seconds: 15))
            : null,
        _transport = getTransport;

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
    final now = _clock().toUtc();
    final uniqueValid = <String>{};
    for (final raw in channelIds) {
      final id = raw.trim();
      if (isValidChannelId(id)) uniqueValid.add(id);
    }

    final results = <String, List<ChannelFeedVideo>>{};
    final toFetch = <String>[];
    for (final id in uniqueValid) {
      final cached = _cache[id];
      if (!forceRefresh && cached != null && now.isBefore(cached.expiresAt)) {
        results[id] = cached.videos;
      } else {
        toFetch.add(id);
      }
    }

    if (toFetch.isEmpty) return results;

    var nextIndex = 0;
    final workerCount = toFetch.length < _concurrency ? toFetch.length : _concurrency;

    Future<void> runWorker() async {
      while (true) {
        final idx = nextIndex++;
        if (idx >= toFetch.length) return;
        final channelId = toFetch[idx];
        final videos = await _fetchOne(channelId);
        if (videos != null) {
          _cache[channelId] = _CachedFeed(videos, _clock().toUtc().add(_ttl));
          results[channelId] = videos;
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => runWorker()));
    return results;
  }

  Future<List<ChannelFeedVideo>?> _fetchOne(String channelId) async {
    final uri = Uri.https('www.youtube.com', '/feeds/videos.xml', {'channel_id': channelId});
    final transport = _transport;
    HttpClientRequest? activeRequest;
    var timedOut = false;
    try {
      final future = transport != null
          ? transport(uri)
          : _httpGet(
              uri,
              onRequest: (req) {
                activeRequest = req;
                if (timedOut) {
                  req.abort();
                }
              },
              isCancelled: () => timedOut,
            );
      final resp = await future.timeout(
        _requestTimeout,
        onTimeout: () {
          timedOut = true;
          activeRequest?.abort();
          throw TimeoutException('RSS feed request timed out', _requestTimeout);
        },
      );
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
      _logger('[CHANNEL_FEED] $channelId fetch failed: $e');
      return null;
    }
  }

  Future<({int statusCode, String body})> _httpGet(
    Uri uri, {
    required void Function(HttpClientRequest) onRequest,
    required bool Function() isCancelled,
  }) async {
    final client = _ownedHttpClient!;
    final req = await client.getUrl(uri);
    onRequest(req);
    if (isCancelled()) {
      throw TimeoutException('RSS feed request timed out', _requestTimeout);
    }
    req.headers.set(
      HttpHeaders.userAgentHeader,
      'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36',
    );
    final resp = await req.close();
    if (resp.statusCode != HttpStatus.ok) {
      await resp.drain<void>();
      return (statusCode: resp.statusCode, body: '');
    }
    final body = await utf8.decodeStream(resp);
    return (statusCode: resp.statusCode, body: body);
  }

  void close() {
    _ownedHttpClient?.close(force: true);
  }
}
