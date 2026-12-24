import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_models.dart';
import 'log_service.dart';
import 'watch_progress_store.dart';

typedef HttpClientFactory = http.Client Function();

class ProxyHttpException implements Exception {
  final int statusCode;
  final String message;

  const ProxyHttpException(this.statusCode, this.message);

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class ProxyClient extends ChangeNotifier {
  static const String defaultBaseUrl = 'http://192.168.31.49:8090';
  static const int defaultUdpDiscoveryPort = 8091;
  static const String _prefsKey = 'myou_proxy_base_url';

  final HttpClientFactory? _httpClientFactory;
  final Duration _initialRequestTimeout;
  final Duration _retryRequestTimeout;
  final Duration _retryDelay;
  final int _maxRetries;
  final WatchProgressStore watchProgress = WatchProgressStore();
  late http.Client _httpClient;
  String _baseUrl;
  bool _isConnected = false;
  bool? _voiceTranscribeAvailable;
  bool _disposed = false;
  final Map<String, List<SearchChannel>> _lastSearchChannelsByQuery = {};
  final Map<String, int> _searchSeqByQuery = {};

  ProxyClient({
    String? baseUrl,
    http.Client? httpClient,
    HttpClientFactory? httpClientFactory,
    Duration initialRequestTimeout = const Duration(seconds: 12),
    Duration retryRequestTimeout = const Duration(seconds: 25),
    Duration retryDelay = const Duration(milliseconds: 500),
    int maxRetries = 2,
  })  : _baseUrl = normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
        _initialRequestTimeout = initialRequestTimeout,
        _retryRequestTimeout = retryRequestTimeout,
        _retryDelay = retryDelay,
        _maxRetries = maxRetries,
        assert(maxRetries >= 0, 'maxRetries must be non-negative'),
        assert(
          httpClient == null || httpClientFactory == null,
          'Provide either httpClient or httpClientFactory, not both',
        ),
        _httpClientFactory =
            httpClient != null ? null : (httpClientFactory ?? _createDefaultHttpClient) {
    _httpClient = httpClient ?? _httpClientFactory!();
  }

  static http.Client _createDefaultHttpClient() {
    final ioHttp = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 5);
    return IOClient(ioHttp);
  }

  String get baseUrl => _baseUrl;
  bool get isConnected => _isConnected;
  bool? get voiceTranscribeAvailable => _voiceTranscribeAvailable;

  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultBaseUrl;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && !parsed.hasPort && parsed.scheme == 'http') {
      return '${parsed.scheme}://${parsed.host}:8090';
    }
    return trimmed;
  }

  Future<void> loadSavedBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    if (_disposed) return;
    final saved = prefs.getString(_prefsKey);
    if (saved != null && saved.trim().isNotEmpty) {
      final normalized = normalizeBaseUrl(saved);
      if (normalized != _baseUrl) {
        _baseUrl = normalized;
        watchProgress.clear();
        _voiceTranscribeAvailable = null;
        _lastSearchChannelsByQuery.clear();
        _searchSeqByQuery.clear();
        _resetHttpClient();
        notifyListeners();
      }
    }
  }

  Future<void> setBaseUrl(String url) async {
    final normalized = normalizeBaseUrl(url);
    final changed = normalized != _baseUrl;
    _baseUrl = normalized;
    if (changed) {
      watchProgress.clear();
      _voiceTranscribeAvailable = null;
      _lastSearchChannelsByQuery.clear();
      _searchSeqByQuery.clear();
      _resetHttpClient();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, normalized);
    if (_disposed) return;
    notifyListeners();
  }

  void _resetHttpClient({http.Client? ifSameAs}) {
    if (_httpClientFactory == null || _disposed) return;
    if (ifSameAs != null && !identical(_httpClient, ifSameAs)) return;
    final old = _httpClient;
    _httpClient = _httpClientFactory();
    old.close();
  }

  static bool _isRetryableTransportError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException ||
        error is HttpException ||
        error is HandshakeException;
  }

  Future<http.Response> _getWithFreshSocketRetry(
    Uri uri, {
    required String label,
    Duration? initialTimeout,
    Duration? retryTimeout,
    int? maxRetries,
  }) async {
    final firstTimeout = initialTimeout ?? _initialRequestTimeout;
    final secondTimeout = retryTimeout ?? _retryRequestTimeout;
    final effectiveMaxRetries = maxRetries ?? _maxRetries;

    for (var attempt = 0; attempt <= effectiveMaxRetries; attempt++) {
      final attemptClient = _httpClient;
      final timeout = attempt == 0 ? firstTimeout : secondTimeout;
      try {
        return await attemptClient.get(uri).timeout(timeout);
      } catch (e) {
        if (!_isRetryableTransportError(e) || _disposed || attempt >= effectiveMaxRetries) {
          if (_isRetryableTransportError(e) && attempt >= effectiveMaxRetries) {
            _setConnected(false);
          }
          rethrow;
        }

        final delay = _retryDelay * (1 << attempt);
        LogService.instance.log(
          '[PROXY] $label transport error ($e) -> resetting HTTP pool and retrying '
          '(${attempt + 1}/$effectiveMaxRetries, delay=${delay.inMilliseconds}ms)',
        );
        _resetHttpClient(ifSameAs: attemptClient);

        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (_disposed) rethrow;
        }
      }
    }
    throw StateError('Unreachable retry state for $label');
  }

  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async {
    try {
      final resp = await _getWithFreshSocketRetry(
        Uri.parse('$_baseUrl/health'),
        label: 'checkHealth',
        initialTimeout: timeout,
        retryTimeout: timeout,
        maxRetries: math.min(_maxRetries, 1),
      );
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        final ok = decoded is Map && decoded['status'] == 'ok';
        if (decoded is Map && decoded['voice_transcribe'] is bool) {
          _voiceTranscribeAvailable = decoded['voice_transcribe'] as bool;
        }
        _setConnected(ok);
        LogService.instance.log('[PROXY] checkHealth($_baseUrl) -> $ok');
        return ok;
      }
      _setConnected(false);
      LogService.instance.log('[PROXY] checkHealth($_baseUrl) -> HTTP ${resp.statusCode}');
      return false;
    } catch (e) {
      _setConnected(false);
      LogService.instance.log('[PROXY] checkHealth($_baseUrl) failed: $e');
      return false;
    }
  }

  /// Broadcasts UDP discovery ping on [udpPort] and returns the discovered URL if found.
  Future<String?> discoverOnLan({
    int udpPort = defaultUdpDiscoveryPort,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    RawDatagramSocket? socket;
    StreamSubscription<RawSocketEvent>? sub;
    Timer? timer;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;

      final completer = Completer<String?>();
      // Attach onError before send() so async socket errors (e.g. Android Doze EPERM)
      // never escape to PlatformDispatcher as unhandled exceptions.
      sub = socket.listen(
        (event) {
          if (event != RawSocketEvent.read) return;
          final dg = socket?.receive();
          if (dg == null) return;
          try {
            final decoded = jsonDecode(utf8.decode(dg.data));
            if (decoded is Map && decoded['service'] == 'myou-stream-proxy') {
              final httpPort = (decoded['http_port'] as num?)?.toInt() ?? 8090;
              final url = 'http://${dg.address.address}:$httpPort';
              if (!completer.isCompleted) completer.complete(url);
            }
          } catch (_) {
            // Ignore non-JSON or unrelated LAN UDP datagrams.
          }
        },
        onError: (Object error, StackTrace _) {
          LogService.instance.log('[PROXY] discoverOnLan socket error: $error');
          if (!completer.isCompleted) completer.complete(null);
        },
        cancelOnError: true,
      );

      try {
        socket.send(
          utf8.encode('MYOU_PROXY_DISCOVERY_PING'),
          InternetAddress('255.255.255.255'),
          udpPort,
        );
      } catch (e) {
        LogService.instance.log('[PROXY] discoverOnLan send failed: $e');
        return null;
      }

      timer = Timer(timeout, () {
        if (!completer.isCompleted) completer.complete(null);
      });

      final discovered = await completer.future;

      if (discovered != null) {
        LogService.instance.log('[PROXY] discoverOnLan found $discovered');
        await setBaseUrl(discovered);
        _setConnected(true);
      } else {
        LogService.instance.log('[PROXY] discoverOnLan found no servers');
      }
      return discovered;
    } catch (e) {
      LogService.instance.log('[PROXY] discoverOnLan failed: $e');
      return null;
    } finally {
      timer?.cancel();
      await sub?.cancel();
      socket?.close();
    }
  }

  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/recommendations').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchRecommendations');
    if (resp.statusCode != 200) {
      _setConnected(false);
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchRecommendations HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final videos = _parseRecommendedVideos(resp.body);
    LogService.instance.log('[PROXY] fetchRecommendations -> ${videos.length} videos in ${sw.elapsedMilliseconds}ms');
    return videos;
  }

  Future<List<RecommendedVideo>> _fetchBrowseVideoList({
    required String path,
    required String label,
    required int limit,
    required bool refresh,
  }) async {
    final uri = Uri.parse('$_baseUrl$path').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: label);
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] $label HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final videos = _parseRecommendedVideos(resp.body);
    LogService.instance.log('[PROXY] $label -> ${videos.length} videos in ${sw.elapsedMilliseconds}ms');
    return videos;
  }

  Future<List<RecommendedVideo>> fetchSubscriptions({
    int limit = 30,
    bool refresh = false,
  }) =>
      _fetchBrowseVideoList(
        path: '/api/subscriptions',
        label: 'fetchSubscriptions',
        limit: limit,
        refresh: refresh,
      );

  Future<List<RecommendedVideo>> fetchHistory({
    int limit = 30,
    bool refresh = false,
  }) =>
      _fetchBrowseVideoList(
        path: '/api/history',
        label: 'fetchHistory',
        limit: limit,
        refresh: refresh,
      );

  Future<List<WatchedChannelSummary>> fetchWatchedChannels({
    int limit = 100,
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/channels').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchWatchedChannels');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchWatchedChannels HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = (decoded['channels'] as List<dynamic>?) ?? const [];
    final channels = list
        .whereType<Map<String, dynamic>>()
        .map(WatchedChannelSummary.fromJson)
        .where((c) => c.name.isNotEmpty)
        .toList();
    LogService.instance.log(
      '[PROXY] fetchWatchedChannels -> ${channels.length} channels in ${sw.elapsedMilliseconds}ms',
    );
    return channels;
  }

  /// Persistently hides a channel from the Channels tab via `POST /api/channels/hide`.
  Future<void> hideWatchedChannel({
    required String channelId,
    required String name,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/channels/hide');
    final resp = await _httpClient
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'channelId': channelId, 'name': name}),
        )
        .timeout(_initialRequestTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] hideWatchedChannel HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
  }

  /// Saves the ordered list of pinned top channel keys via `POST /api/channels/order`.
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) async {
    final uri = Uri.parse('$_baseUrl/api/channels/order');
    final resp = await _httpClient
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'pinnedChannelIds': pinnedChannelIds}),
        )
        .timeout(_initialRequestTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] updatePinnedChannels HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
  }

  /// Submits a Home feed feedback action ("Not interested" / "Don't recommend channel").
  Future<void> submitVideoFeedback({
    required String videoId,
    required VideoFeedbackAction action,
    String channelId = '',
    String channel = '',
  }) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse('$_baseUrl/api/video/$encodedId/feedback');
    final resp = await _httpClient
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'action': action.apiValue,
            if (channelId.isNotEmpty) 'channelId': channelId,
            if (channel.isNotEmpty) 'channel': channel,
          }),
        )
        .timeout(_initialRequestTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = _extractError(resp.body);
      LogService.instance.log(
        '[PROXY] submitVideoFeedback($videoId, ${action.apiValue}) HTTP ${resp.statusCode}: $err',
      );
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
  }

  Future<List<PlaylistSummary>> fetchPlaylists({
    int limit = 50,
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/playlists').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchPlaylists');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchPlaylists HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = (decoded['playlists'] as List<dynamic>?) ?? const [];
    final playlists = list.whereType<Map<String, dynamic>>().map(PlaylistSummary.fromJson).toList();
    LogService.instance.log(
      '[PROXY] fetchPlaylists -> ${playlists.length} playlists in ${sw.elapsedMilliseconds}ms',
    );
    return playlists;
  }

  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
    bool refresh = false,
  }) async {
    final encodedId = Uri.encodeComponent(playlistId.trim());
    final uri = Uri.parse('$_baseUrl/api/playlists/$encodedId/videos').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchPlaylistVideos($playlistId)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchPlaylistVideos($playlistId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final data = PlaylistVideosData.fromJson(decoded);
    LogService.instance.log(
      '[PROXY] fetchPlaylistVideos($playlistId) -> ${data.videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return data;
  }

  /// Returns channels cached from the most recent [search] for [query].
  /// Used by `SearchScreen` after `searchVideos` so existing test subclasses
  /// overriding `searchVideos` stay backward-compatible without changes.
  List<SearchChannel> channelsForSearch(String query) {
    final key = query.trim().toLowerCase();
    return _lastSearchChannelsByQuery[key] ?? const [];
  }

  /// Searches YouTube via `/api/search`, returning both clickable channels and videos.
  Future<SearchResults> search(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    final cacheKey = trimmed.toLowerCase();
    final seq = (_searchSeqByQuery[cacheKey] ?? 0) + 1;
    _searchSeqByQuery[cacheKey] = seq;

    final uri = Uri.parse('$_baseUrl/api/search').replace(
      queryParameters: {
        'q': trimmed,
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] search GET $uri');
    final resp = await _getWithFreshSocketRetry(uri, label: 'search($trimmed)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] search($trimmed) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawChannels = (decoded['channels'] as List<dynamic>?) ?? const [];
    final channels = rawChannels
        .whereType<Map<String, dynamic>>()
        .map(SearchChannel.fromJson)
        .where((c) => c.channelId.isNotEmpty && c.name.isNotEmpty)
        .toList();
    final rawVideos = (decoded['videos'] as List<dynamic>?) ?? const [];
    final videos = rawVideos
        .whereType<Map<String, dynamic>>()
        .map(RecommendedVideo.fromJson)
        .toList();

    // Prevent stale overlapping responses from clobbering a newer search for the same query.
    if (_searchSeqByQuery[cacheKey] == seq) {
      _lastSearchChannelsByQuery.remove(cacheKey);
      _lastSearchChannelsByQuery[cacheKey] = List.unmodifiable(channels);
      if (_lastSearchChannelsByQuery.length > 16) {
        _lastSearchChannelsByQuery.remove(_lastSearchChannelsByQuery.keys.first);
      }
    }

    LogService.instance.log(
      '[PROXY] search($trimmed) -> ${channels.length} channels, '
      '${videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return SearchResults(channels: channels, videos: videos);
  }

  /// Searches YouTube via the proxy server's `/api/search` endpoint (videos list).
  /// Call [channelsForSearch] afterward to read any channel results returned for the query.
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async {
    final results = await search(query, limit: limit, refresh: refresh);
    return results.videos;
  }

  List<RecommendedVideo> _parseRecommendedVideos(String body) {
    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final list = (decoded['videos'] as List<dynamic>?) ?? const [];
    return list.whereType<Map<String, dynamic>>().map(RecommendedVideo.fromJson).toList();
  }

  Future<ResolvedStreamData> resolveVideo(
    String videoId, {
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/resolve/$videoId').replace(
      queryParameters: refresh ? {'refresh': '1'} : null,
    );
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] resolveVideo GET $uri');
    final resp = await _getWithFreshSocketRetry(uri, label: 'resolveVideo($videoId)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] resolveVideo($videoId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final data = ResolvedStreamData.fromJson(decoded);
    LogService.instance.log('[PROXY] resolveVideo($videoId) -> ${data.videoStreams.length} streams in ${sw.elapsedMilliseconds}ms');
    return data;
  }

  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    final encodedId = Uri.encodeComponent(channelId.trim());
    final uri = Uri.parse('$_baseUrl/api/channel/$encodedId/videos').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] fetchChannelVideos GET $uri');
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchChannelVideos($channelId)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchChannelVideos($channelId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final data = ChannelVideosData.fromJson(decoded);
    LogService.instance.log(
      '[PROXY] fetchChannelVideos($channelId) -> ${data.videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return data;
  }

  /// Fetches the authenticated user's subscription state for a canonical `UC...` channel ID.
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool refresh = false,
  }) async {
    final encodedId = Uri.encodeComponent(channelId.trim());
    final uri = Uri.parse('$_baseUrl/api/channel/$encodedId/subscription').replace(
      queryParameters: refresh ? {'refresh': '1'} : null,
    );
    final resp = await _getWithFreshSocketRetry(
      uri,
      label: 'fetchChannelSubscriptionStatus($channelId)',
    );
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log(
        '[PROXY] fetchChannelSubscriptionStatus($channelId) HTTP ${resp.statusCode}: $err',
      );
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    return ChannelSubscriptionInfo.fromJson(decoded);
  }

  /// Subscribes or unsubscribes the authenticated user from a canonical `UC...` channel ID.
  Future<void> setChannelSubscription({
    required String channelId,
    required bool subscribed,
    String channelName = '',
    String avatarUrl = '',
  }) async {
    final encodedId = Uri.encodeComponent(channelId.trim());
    final uri = Uri.parse('$_baseUrl/api/channel/$encodedId/subscription');
    final resp = await _httpClient
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'subscribed': subscribed,
            if (channelName.isNotEmpty) 'channelName': channelName,
            if (avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
          }),
        )
        .timeout(_initialRequestTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = _extractError(resp.body);
      LogService.instance.log(
        '[PROXY] setChannelSubscription($channelId, subscribed=$subscribed) HTTP ${resp.statusCode}: $err',
      );
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
  }

  /// Fetches related / "Up next" videos for [videoId] from `/api/related/<videoId>`.
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/related/$videoId').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final sw = Stopwatch()..start();
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchRelatedVideos($videoId)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchRelatedVideos($videoId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    final videos = _parseRecommendedVideos(resp.body);
    LogService.instance.log(
      '[PROXY] fetchRelatedVideos($videoId) -> ${videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return videos;
  }

  /// Fetches the user's YouTube like/dislike status and like count for [videoId].
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse('$_baseUrl/api/video/$encodedId/like');
    final resp = await _getWithFreshSocketRetry(uri, label: 'fetchVideoLikeStatus($videoId)');
    if (resp.statusCode != 200) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] fetchVideoLikeStatus($videoId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
    return VideoLikeInfo.fromJson(jsonDecode(resp.body) as Map<String, dynamic>);
  }

  /// Updates the user's YouTube like/dislike state (`like`, `dislike`, or `none`).
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse('$_baseUrl/api/video/$encodedId/like');
    final resp = await _httpClient
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({'status': status.apiValue}),
        )
        .timeout(_initialRequestTimeout);
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] setVideoLikeStatus($videoId) HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    _setConnected(true);
  }

  /// Transcribes a recorded voice-search clip via `POST /api/transcribe`.
  Future<String> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final uri = Uri.parse('$_baseUrl/api/transcribe');
    final sw = Stopwatch()..start();
    final resp = await _httpClient
        .post(
          uri,
          headers: {'Content-Type': mimeType},
          body: audioBytes,
        )
        .timeout(timeout);
    if (resp.statusCode != 200) {
      if (resp.statusCode == 503 || resp.statusCode == 404) {
        _voiceTranscribeAvailable = false;
      }
      final err = _extractError(resp.body);
      LogService.instance.log('[PROXY] transcribeAudio HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final text = (decoded['text'] as String?)?.trim() ?? '';
    _voiceTranscribeAvailable = true;
    _setConnected(true);
    LogService.instance.log(
      '[PROXY] transcribeAudio -> ${text.length} chars in ${sw.elapsedMilliseconds}ms',
    );
    return text;
  }

  /// Sends a best-effort watch-progress update without mutating connection state or throwing.
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_disposed) return;
    final uri = Uri.parse('$_baseUrl/api/watch-progress/$videoId');
    try {
      final resp = await _httpClient
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        LogService.instance.log(
          '[PROXY] reportWatchProgress($videoId) HTTP ${resp.statusCode}: ${_extractError(resp.body)}',
        );
      }
    } catch (e) {
      LogService.instance.log('[PROXY] reportWatchProgress($videoId) failed: $e');
    }
  }

  void _setConnected(bool value) {
    if (_disposed) return;
    if (_isConnected != value) {
      _isConnected = value;
      notifyListeners();
    }
  }

  String _extractError(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] != null) {
        return decoded['error'].toString();
      }
    } catch (_) {
      // Non-JSON HTTP error body; return raw body or generic message below.
    }
    return body.isEmpty ? 'Request failed' : body;
  }

  @override
  void dispose() {
    _disposed = true;
    watchProgress.dispose();
    _httpClient.close();
    super.dispose();
  }
}
