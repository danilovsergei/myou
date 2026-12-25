import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'log_service.dart';
import 'proxy_http_transport.dart';
import 'proxy_lan_discovery.dart' as discovery;
import 'watch_progress_store.dart';

export 'proxy_http_transport.dart' show HttpClientFactory, ProxyHttpException;

class ProxyClient extends ChangeNotifier {
  static const String defaultBaseUrl = ProxyHttpTransport.defaultBaseUrl;
  static const int defaultUdpDiscoveryPort = discovery.defaultUdpDiscoveryPort;
  static const String _prefsKey = 'myou_proxy_base_url';

  late final ProxyHttpTransport _transport;
  final Future<String?> Function({int udpPort, Duration timeout}) _lanDiscoverer;
  final WatchProgressStore watchProgress = WatchProgressStore();
  String _baseUrl;
  bool _isConnected = false;
  bool? _voiceTranscribeAvailable;
  bool _baseUrlExplicitlySet = false;
  bool _hasSavedBaseUrl = false;
  bool _disposed = false;
  int _baseUrlGeneration = 0;
  int _baseUrlSetSeq = 0;
  Future<void> _prefsWriteQueue = Future<void>.value();

  ProxyClient({
    String? baseUrl,
    http.Client? httpClient,
    Duration initialRequestTimeout = const Duration(seconds: 12),
    Duration retryRequestTimeout = const Duration(seconds: 25),
    Duration retryDelay = const Duration(milliseconds: 500),
    int maxRetries = 2,
    @visibleForTesting Future<String?> Function({int udpPort, Duration timeout})? lanDiscoverer,
  }) : _baseUrl = ProxyHttpTransport.normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
       _lanDiscoverer = lanDiscoverer ?? discovery.discoverProxyOnLan {
    _transport = ProxyHttpTransport(
      httpClient: httpClient,
      initialRequestTimeout: initialRequestTimeout,
      retryRequestTimeout: retryRequestTimeout,
      retryDelay: retryDelay,
      maxRetries: maxRetries,
    );
  }

  ProxyClient.withClientFactory({
    String? baseUrl,
    required HttpClientFactory httpClientFactory,
    Duration initialRequestTimeout = const Duration(seconds: 12),
    Duration retryRequestTimeout = const Duration(seconds: 25),
    Duration retryDelay = const Duration(milliseconds: 500),
    int maxRetries = 2,
    @visibleForTesting Future<String?> Function({int udpPort, Duration timeout})? lanDiscoverer,
  }) : _baseUrl = ProxyHttpTransport.normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
       _lanDiscoverer = lanDiscoverer ?? discovery.discoverProxyOnLan {
    _transport = ProxyHttpTransport.withClientFactory(
      httpClientFactory: httpClientFactory,
      initialRequestTimeout: initialRequestTimeout,
      retryRequestTimeout: retryRequestTimeout,
      retryDelay: retryDelay,
      maxRetries: maxRetries,
    );
  }

  String get baseUrl => _baseUrl;
  bool get isConnected => _isConnected;
  bool get hasExplicitBaseUrl => _baseUrlExplicitlySet;
  bool get hasSavedBaseUrl => _hasSavedBaseUrl;
  bool? get voiceTranscribeAvailable => _voiceTranscribeAvailable;

  void _applyBaseUrlReset(String normalized) {
    _baseUrlGeneration++;
    _baseUrl = normalized;
    _isConnected = false;
    watchProgress.clear();
    _voiceTranscribeAvailable = null;
    _transport.resetClient();
  }

  Future<void> loadSavedBaseUrl() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_disposed || _baseUrlExplicitlySet) return;
      final saved = prefs.getString(_prefsKey);
      if (saved != null && saved.trim().isNotEmpty) {
        _hasSavedBaseUrl = true;
        final normalized = ProxyHttpTransport.normalizeBaseUrl(saved);
        if (normalized != _baseUrl) {
          _applyBaseUrlReset(normalized);
          notifyListeners();
        }
      }
    } catch (e) {
      LogService.instance.log('[PROXY] Failed to load saved baseUrl: $e');
    }
  }

  Future<bool> setBaseUrl(String url) async {
    if (_disposed) return false;
    _baseUrlExplicitlySet = true;
    _hasSavedBaseUrl = true;
    _baseUrlSetSeq++;
    final normalized = ProxyHttpTransport.normalizeBaseUrl(url);
    final changed = normalized != _baseUrl;
    if (changed) {
      _applyBaseUrlReset(normalized);
    } else {
      _baseUrl = normalized;
    }
    if (!_disposed) notifyListeners();
    final persisted = Completer<bool>();
    final next = _prefsWriteQueue.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = await prefs.setString(_prefsKey, normalized);
        if (!saved) {
          LogService.instance.log('[PROXY] SharedPreferences.setString returned false for baseUrl');
        }
        persisted.complete(saved);
      } catch (e) {
        LogService.instance.log('[PROXY] Failed to persist baseUrl: $e');
        persisted.complete(false);
      }
    });
    _prefsWriteQueue = next;
    await next;
    return persisted.future;
  }

  Future<Map<String, dynamic>> _getJsonObject(Uri uri, {required String label}) async {
    final gen = _baseUrlGeneration;
    final resp = await _transport.getWithFreshSocketRetry(
      uri,
      label: label,
      isAborted: () => _baseUrlGeneration != gen,
      onExhausted: () {
        if (_baseUrlGeneration == gen) _setConnected(false);
      },
    );
    if (resp.statusCode != 200) {
      final err = extractJsonErrorMessage(resp.body);
      LogService.instance.log('[PROXY] $label HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected JSON object');
    }
    if (_baseUrlGeneration == gen) _setConnected(true);
    return decoded;
  }

  Future<void> _postJsonExpectOk(
    Uri uri,
    Map<String, dynamic> body, {
    required String label,
  }) async {
    final gen = _baseUrlGeneration;
    final http.Response resp;
    try {
      resp = await _transport.postJson(uri, body);
    } catch (e) {
      if (ProxyHttpTransport.isRetryableTransportError(e) && _baseUrlGeneration == gen) {
        _setConnected(false);
      }
      rethrow;
    }
    if (resp.statusCode < 200 || resp.statusCode >= 300) {
      final err = extractJsonErrorMessage(resp.body);
      LogService.instance.log('[PROXY] $label HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    if (_baseUrlGeneration == gen) _setConnected(true);
  }

  void _updateConnectionAndVoice({required bool connected, bool? voiceTranscribeAvailable}) {
    if (_disposed) return;
    var voiceChanged = false;
    if (voiceTranscribeAvailable != null && _voiceTranscribeAvailable != voiceTranscribeAvailable) {
      _voiceTranscribeAvailable = voiceTranscribeAvailable;
      voiceChanged = true;
    }
    final prevConnected = _isConnected;
    _setConnected(connected);
    if (voiceChanged && prevConnected == connected) {
      notifyListeners();
    }
  }

  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3), int? maxRetries}) async {
    final gen = _baseUrlGeneration;
    try {
      final healthRetries = maxRetries ?? (_transport.maxRetries < 1 ? _transport.maxRetries : 1);
      final resp = await _transport.getWithFreshSocketRetry(
        Uri.parse('$_baseUrl/health'),
        label: 'checkHealth',
        initialTimeout: timeout,
        retryTimeout: timeout,
        maxRetries: healthRetries,
        isAborted: () => _baseUrlGeneration != gen,
        onExhausted: () {
          if (_baseUrlGeneration == gen) _setConnected(false);
        },
      );
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        final ok = decoded is Map && decoded['status'] == 'ok';
        final nextVoice = (decoded is Map && decoded['voice_transcribe'] is bool)
            ? decoded['voice_transcribe'] as bool
            : null;
        if (_baseUrlGeneration == gen) {
          _updateConnectionAndVoice(connected: ok, voiceTranscribeAvailable: nextVoice);
        }
        LogService.instance.log('[PROXY] checkHealth($_baseUrl) -> $ok');
        return ok;
      }
      if (_baseUrlGeneration == gen) _setConnected(false);
      LogService.instance.log('[PROXY] checkHealth($_baseUrl) -> HTTP ${resp.statusCode}');
      return false;
    } catch (e) {
      if (_baseUrlGeneration == gen) _setConnected(false);
      LogService.instance.log('[PROXY] checkHealth($_baseUrl) failed: $e');
      return false;
    }
  }

  /// Broadcasts UDP discovery ping on [udpPort] and returns the discovered URL if found.
  Future<String?> discoverOnLan({
    int udpPort = defaultUdpDiscoveryPort,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    final gen = _baseUrlGeneration;
    final setSeq = _baseUrlSetSeq;
    final discovered = await _lanDiscoverer(udpPort: udpPort, timeout: timeout);
    if (discovered == null || _disposed) return null;
    if (_baseUrlGeneration != gen || _baseUrlSetSeq != setSeq) return null;
    final normalized = ProxyHttpTransport.normalizeBaseUrl(discovered);
    await setBaseUrl(discovered);
    if (!_disposed && _baseUrl == normalized) {
      _setConnected(true);
    }
    return discovered;
  }

  Future<List<RecommendedVideo>> _fetchBrowseVideoList({
    required String path,
    required String label,
    required int limit,
    required bool refresh,
  }) async {
    final uri = Uri.parse(
      '$_baseUrl$path',
    ).replace(queryParameters: {'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    final decoded = await _getJsonObject(uri, label: label);
    final list = (decoded['videos'] as List<dynamic>?) ?? const [];
    final videos = list.whereType<Map<String, dynamic>>().map(RecommendedVideo.fromJson).toList();
    LogService.instance.log(
      '[PROXY] $label -> ${videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return videos;
  }

  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) =>
      _fetchBrowseVideoList(
        path: '/api/recommendations',
        label: 'fetchRecommendations',
        limit: limit,
        refresh: refresh,
      );

  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30, bool refresh = false}) =>
      _fetchBrowseVideoList(
        path: '/api/subscriptions',
        label: 'fetchSubscriptions',
        limit: limit,
        refresh: refresh,
      );

  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, bool refresh = false}) =>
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
    final uri = Uri.parse(
      '$_baseUrl/api/channels',
    ).replace(queryParameters: {'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    final decoded = await _getJsonObject(uri, label: 'fetchWatchedChannels');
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
  Future<void> hideWatchedChannel({required String channelId, required String name}) =>
      _postJsonExpectOk(Uri.parse('$_baseUrl/api/channels/hide'), {
        'channelId': channelId,
        'name': name,
      }, label: 'hideWatchedChannel');

  /// Saves the ordered list of pinned top channel keys via `POST /api/channels/order`.
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) => _postJsonExpectOk(
    Uri.parse('$_baseUrl/api/channels/order'),
    {'pinnedChannelIds': pinnedChannelIds},
    label: 'updatePinnedChannels',
  );

  /// Submits a Home feed feedback action ("Not interested" / "Don't recommend channel").
  Future<void> submitVideoFeedback({
    required String videoId,
    required VideoFeedbackAction action,
    String channelId = '',
    String channel = '',
  }) {
    final encodedId = Uri.encodeComponent(videoId.trim());
    return _postJsonExpectOk(Uri.parse('$_baseUrl/api/video/$encodedId/feedback'), {
      'action': action.apiValue,
      if (channelId.isNotEmpty) 'channelId': channelId,
      if (channel.isNotEmpty) 'channel': channel,
    }, label: 'submitVideoFeedback($videoId, ${action.apiValue})');
  }

  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50, bool refresh = false}) async {
    final uri = Uri.parse(
      '$_baseUrl/api/playlists',
    ).replace(queryParameters: {'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    final decoded = await _getJsonObject(uri, label: 'fetchPlaylists');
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
    final uri = Uri.parse(
      '$_baseUrl/api/playlists/$encodedId/videos',
    ).replace(queryParameters: {'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    final decoded = await _getJsonObject(uri, label: 'fetchPlaylistVideos($playlistId)');
    final data = PlaylistVideosData.fromJson(decoded);
    LogService.instance.log(
      '[PROXY] fetchPlaylistVideos($playlistId) -> ${data.videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return data;
  }

  /// Searches YouTube via `/api/search`, returning both clickable channels and videos.
  Future<SearchResults> search(String query, {int limit = 30, bool refresh = false}) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const SearchResults();

    final uri = Uri.parse(
      '$_baseUrl/api/search',
    ).replace(queryParameters: {'q': trimmed, 'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] search GET /api/search (len=${trimmed.length}, limit=$limit)');
    final decoded = await _getJsonObject(uri, label: 'search(len=${trimmed.length})');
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

    LogService.instance.log(
      '[PROXY] search(len=${trimmed.length}) -> ${channels.length} channels, '
      '${videos.length} videos in ${sw.elapsedMilliseconds}ms',
    );
    return SearchResults(channels: channels, videos: videos);
  }

  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse(
      '$_baseUrl/api/resolve/$encodedId',
    ).replace(queryParameters: refresh ? {'refresh': '1'} : null);
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] resolveVideo GET $uri');
    final decoded = await _getJsonObject(uri, label: 'resolveVideo($videoId)');
    final data = ResolvedStreamData.fromJson(decoded);
    LogService.instance.log(
      '[PROXY] resolveVideo($videoId) -> ${data.videoStreams.length} streams in ${sw.elapsedMilliseconds}ms',
    );
    return data;
  }

  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    final encodedId = Uri.encodeComponent(channelId.trim());
    final uri = Uri.parse(
      '$_baseUrl/api/channel/$encodedId/videos',
    ).replace(queryParameters: {'limit': '$limit', if (refresh) 'refresh': '1'});
    final sw = Stopwatch()..start();
    LogService.instance.log('[PROXY] fetchChannelVideos GET $uri');
    final decoded = await _getJsonObject(uri, label: 'fetchChannelVideos($channelId)');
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
    final uri = Uri.parse(
      '$_baseUrl/api/channel/$encodedId/subscription',
    ).replace(queryParameters: refresh ? {'refresh': '1'} : null);
    final decoded = await _getJsonObject(uri, label: 'fetchChannelSubscriptionStatus($channelId)');
    return ChannelSubscriptionInfo.fromJson(decoded);
  }

  /// Subscribes or unsubscribes the authenticated user from a canonical `UC...` channel ID.
  Future<void> setChannelSubscription({
    required String channelId,
    required bool subscribed,
    String channelName = '',
    String avatarUrl = '',
  }) {
    final encodedId = Uri.encodeComponent(channelId.trim());
    return _postJsonExpectOk(Uri.parse('$_baseUrl/api/channel/$encodedId/subscription'), {
      'subscribed': subscribed,
      if (channelName.isNotEmpty) 'channelName': channelName,
      if (avatarUrl.isNotEmpty) 'avatarUrl': avatarUrl,
    }, label: 'setChannelSubscription($channelId, subscribed=$subscribed)');
  }

  /// Fetches parsed subtitle cues for [trackId] on [videoId] from `/api/subtitles/<videoId>`.
  Future<List<SubtitleCue>> fetchSubtitles(String videoId, String trackId) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse(
      '$_baseUrl/api/subtitles/$encodedId',
    ).replace(queryParameters: {'id': trackId});
    final decoded = await _getJsonObject(uri, label: 'fetchSubtitles($videoId, $trackId)');
    final rawCues = (decoded['cues'] as List<dynamic>?) ?? const [];
    return rawCues.whereType<Map<String, dynamic>>().map(SubtitleCue.fromJson).toList();
  }

  /// Fetches related / "Up next" videos for [videoId] from `/api/related/<videoId>`.
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) {
    final encodedId = Uri.encodeComponent(videoId.trim());
    return _fetchBrowseVideoList(
      path: '/api/related/$encodedId',
      label: 'fetchRelatedVideos($videoId)',
      limit: limit,
      refresh: refresh,
    );
  }

  /// Fetches the user's YouTube like/dislike status and like count for [videoId].
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse('$_baseUrl/api/video/$encodedId/like');
    final decoded = await _getJsonObject(uri, label: 'fetchVideoLikeStatus($videoId)');
    return VideoLikeInfo.fromJson(decoded);
  }

  /// Updates the user's YouTube like/dislike state (`like`, `dislike`, or `none`).
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) {
    final encodedId = Uri.encodeComponent(videoId.trim());
    return _postJsonExpectOk(Uri.parse('$_baseUrl/api/video/$encodedId/like'), {
      'status': status.apiValue,
    }, label: 'setVideoLikeStatus($videoId)');
  }

  /// Transcribes a recorded voice-search clip via `POST /api/transcribe`.
  Future<String> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (_disposed) {
      throw StateError('ProxyClient has been disposed');
    }
    final gen = _baseUrlGeneration;
    final uri = Uri.parse('$_baseUrl/api/transcribe');
    final sw = Stopwatch()..start();
    final http.Response resp;
    try {
      resp = await _transport.client
          .post(uri, headers: {'Content-Type': mimeType}, body: audioBytes)
          .timeout(timeout);
    } catch (e) {
      if (ProxyHttpTransport.isRetryableTransportError(e) && _baseUrlGeneration == gen) {
        _setConnected(false);
      }
      rethrow;
    }
    if (resp.statusCode != 200) {
      if (!_disposed &&
          _baseUrlGeneration == gen &&
          (resp.statusCode == 503 || resp.statusCode == 404) &&
          _voiceTranscribeAvailable != false) {
        _voiceTranscribeAvailable = false;
        notifyListeners();
      }
      final err = extractJsonErrorMessage(resp.body);
      LogService.instance.log('[PROXY] transcribeAudio HTTP ${resp.statusCode}: $err');
      throw ProxyHttpException(resp.statusCode, err);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected JSON object');
    }
    final text = (decoded['text'] as String?)?.trim() ?? '';
    if (_baseUrlGeneration == gen) {
      _updateConnectionAndVoice(connected: true, voiceTranscribeAvailable: true);
    }
    LogService.instance.log(
      '[PROXY] transcribeAudio -> ${text.length} chars in ${sw.elapsedMilliseconds}ms',
    );
    return text;
  }

  /// Sends a non-critical watch-progress update without mutating connection state or throwing.
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (_disposed) return;
    final encodedId = Uri.encodeComponent(videoId.trim());
    final uri = Uri.parse('$_baseUrl/api/watch-progress/$encodedId');
    try {
      final resp = await _transport.postJson(uri, payload, timeout: timeout);
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        LogService.instance.log(
          '[PROXY] reportWatchProgress($videoId) HTTP ${resp.statusCode}: ${extractJsonErrorMessage(resp.body)}',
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

  @override
  void dispose() {
    _disposed = true;
    watchProgress.dispose();
    _transport.dispose();
    super.dispose();
  }
}
