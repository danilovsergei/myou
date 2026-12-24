import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'browse_cache.dart';
import 'channel_feed_checker.dart';
import 'channel_stats_store.dart';
import 'format_selector.dart';
import 'log_uploader.dart';
import 'models.dart';
import 'related_videos_fetcher.dart';
import 'stream_proxy_handler.dart';
import 'update_catalog.dart';
import 'voice_context_coordinator.dart';
import 'voice_transcriber.dart';
import 'watch_progress_reporter.dart';
import 'ytdlp_runner.dart';

typedef RecommendationsFetcher = VoiceRecommendationsFetcher;
typedef HistoryWithStatusFetcher = VoiceHistoryWithStatusFetcher;
typedef SubscribedChannelsFetcher = VoiceSubscribedChannelsFetcher;
typedef SubscribedChannelDetailsFetcher = VoiceSubscribedChannelDetailsFetcher;
typedef PlaylistsFetcher = Future<List<PlaylistSummary>> Function({required int limit});
typedef PlaylistVideosFetcher = Future<PlaylistVideosData> Function(
  String playlistId, {
  required int limit,
});

class MyouProxyServer {
  static const Duration _recommendationsTtl = Duration(minutes: 2);
  static const Duration _relatedTtl = Duration(minutes: 5);
  static const int _maxRelatedCacheEntries = 64;
  static const int _maxWatchProgressBodyBytes = 8192;
  static const int _maxLogUploadBodyBytes = 1024 * 1024;
  static const int _maxTranscribeBodyBytes = 2 * 1024 * 1024;
  static const int _maxChannelHideBodyBytes = 4096;
  static const int _maxChannelOrderBodyBytes = 16384;
  static const int _maxVideoLikeBodyBytes = 2048;
  static const int _maxVideoFeedbackBodyBytes = 2048;
  static const int _maxChannelSubscriptionBodyBytes = 2048;
  static const int _maxPinnedChannels = 100;
  static const Set<String> _allowedTranscribeMimeTypes = {
    'audio/wav',
    'audio/x-wav',
    'audio/wave',
    'audio/mp4',
    'audio/aac',
    'audio/ogg',
    'audio/webm',
    'audio/flac',
    'audio/mpeg',
  };

  final int httpPort;
  final int udpPort;
  final int defaultRecommendationsLimit;
  final YtDlpRunner runner;
  final ChannelVideosRunner? _channelRunner;
  final SearchVideosRunner? _searchRunner;
  RelatedVideosRunner? _relatedRunner;
  final bool _ownsRelatedRunner;
  VideoLikeRunner? _videoLikeRunner;
  VideoFeedbackRunner? _videoFeedbackRunner;
  ChannelSubscriptionRunner? _channelSubscriptionRunner;
  RecommendationsFetcher? _recommendationsInnertubeFetcher;
  RecommendationsFetcher? _subscriptionsFetcher;
  SubscribedChannelsFetcher? _subscribedChannelsFetcher;
  SubscribedChannelDetailsFetcher? _subscribedChannelDetailsFetcher;
  RecommendationsFetcher? _historyFetcher;
  HistoryWithStatusFetcher? _historyWithStatusFetcher;
  PlaylistsFetcher? _playlistsFetcher;
  PlaylistVideosFetcher? _playlistVideosFetcher;
  WatchProgressReporter? _watchProgressReporter;
  final bool _ownsWatchProgressReporter;
  final LogUploader _logUploader;
  final bool _ownsLogUploader;
  final VoiceTranscriber? _voiceTranscriber;
  final Duration _voiceContextRefreshInterval;
  ChannelFeedChecker? _channelFeedChecker;
  final bool _ownsChannelFeedChecker;
  final Duration transientRetryDelay;
  final Set<String> extraAllowedUpstreamHosts;
  final int streamChunkBytes;
  final Duration upstreamConnectTimeout;
  final Duration upstreamReadTimeout;
  final int maxStreamChunkRetries;
  final UpdateCatalog _updateCatalog;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  static final RegExp _videoIdRegex = RegExp(r'^[A-Za-z0-9_-]{3,32}$');
  static final RegExp _channelIdRegex = FormatSelector.routeChannelIdRegex;
  static final RegExp _ucChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{2,62}$');
  static final RegExp _playlistIdRegex = RegExp(r'^(?!VL$)[A-Za-z0-9_-]{2,80}$');

  int _browseCacheEpoch = 0;
  final EpochTtlCache<int, List<RecommendedVideo>> _recommendationsCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<RecommendedVideo>> _subscriptionsCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<RecommendedVideo>> _historyCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<PlaylistSummary>> _playlistsCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, PlaylistVideosData> _playlistVideosCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, ChannelVideosData> _channelVideosCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, SearchResultsData> _searchCache =
      EpochTtlCache(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, List<RecommendedVideo>> _relatedCache =
      EpochTtlCache(defaultTtl: _relatedTtl, maxEntries: _maxRelatedCacheEntries);

  final List<String> _logs = [];

  late final ChannelStatsStore _channelStats;
  late final VoiceContextCoordinator _voiceContext;
  late final StreamProxyHandler _streamProxy;

  void _log(String msg) {
    final now = DateTime.now().toIso8601String().substring(11, 23);
    final entry = '[$now] $msg';
    _logs.add(entry);
    if (_logs.length > 200) _logs.removeAt(0);
    print(entry);
  }

  factory MyouProxyServer({
    int httpPort = 8090,
    int udpPort = 8091,
    int defaultRecommendationsLimit = 30,
    YtDlpRunner? runner,
    ChannelVideosRunner? channelRunner,
    SearchVideosRunner? searchRunner,
    RelatedVideosRunner? relatedRunner,
    VideoLikeRunner? videoLikeRunner,
    VideoFeedbackRunner? videoFeedbackRunner,
    ChannelSubscriptionRunner? channelSubscriptionRunner,
    RecommendationsFetcher? recommendationsInnertubeFetcher,
    RecommendationsFetcher? subscriptionsFetcher,
    SubscribedChannelsFetcher? subscribedChannelsFetcher,
    SubscribedChannelDetailsFetcher? subscribedChannelDetailsFetcher,
    RecommendationsFetcher? historyFetcher,
    PlaylistsFetcher? playlistsFetcher,
    PlaylistVideosFetcher? playlistVideosFetcher,
    WatchProgressReporter? watchProgressReporter,
    WatchSessionExtractor? watchSessionExtractorOverride,
    WatchPingTransport? watchPingTransportOverride,
    LogUploader? logUploader,
    VoiceTranscriber? voiceTranscriber,
    Duration voiceContextRefreshInterval = const Duration(hours: 1),
    String? channelStatsPath,
    ChannelFeedChecker? channelFeedChecker,
    Duration transientRetryDelay = const Duration(milliseconds: 1750),
    Set<String> extraAllowedUpstreamHosts = const {},
    int streamChunkBytes = 4 * 1024 * 1024,
    Duration upstreamConnectTimeout = const Duration(seconds: 8),
    Duration upstreamReadTimeout = const Duration(seconds: 7),
    int maxStreamChunkRetries = 3,
    List<String>? binDirsOverride,
  }) {
    final resolvedRunner = runner ?? ProcessYtDlpRunner();
    final ownsRelated = relatedRunner == null && resolvedRunner is ProcessYtDlpRunner;
    final ownsReporter = watchProgressReporter == null &&
        (watchSessionExtractorOverride != null || resolvedRunner is ProcessYtDlpRunner);
    final ownsFeedChecker = channelFeedChecker == null && ownsRelated;
    final server = MyouProxyServer._internal(
      httpPort: httpPort,
      udpPort: udpPort,
      defaultRecommendationsLimit: defaultRecommendationsLimit,
      runner: resolvedRunner,
      channelRunner: channelRunner ??
          (resolvedRunner is ChannelVideosRunner ? resolvedRunner as ChannelVideosRunner : null),
      searchRunner: searchRunner ??
          (resolvedRunner is SearchVideosRunner ? resolvedRunner as SearchVideosRunner : null),
      relatedRunner: relatedRunner,
      ownsRelatedRunner: ownsRelated,
      videoLikeRunner: videoLikeRunner,
      videoFeedbackRunner: videoFeedbackRunner,
      channelSubscriptionRunner: channelSubscriptionRunner,
      recommendationsInnertubeFetcher: recommendationsInnertubeFetcher,
      subscriptionsFetcher: subscriptionsFetcher,
      subscribedChannelsFetcher: subscribedChannelsFetcher,
      subscribedChannelDetailsFetcher: subscribedChannelDetailsFetcher,
      historyFetcher: historyFetcher,
      playlistsFetcher: playlistsFetcher,
      playlistVideosFetcher: playlistVideosFetcher,
      watchProgressReporter: watchProgressReporter,
      ownsWatchProgressReporter: ownsReporter,
      logUploader: logUploader ?? DpasteLogUploader(),
      ownsLogUploader: logUploader == null,
      voiceTranscriber: voiceTranscriber,
      voiceContextRefreshInterval: voiceContextRefreshInterval,
      channelStatsPath: channelStatsPath,
      channelFeedChecker: channelFeedChecker,
      ownsChannelFeedChecker: ownsFeedChecker,
      transientRetryDelay: transientRetryDelay,
      extraAllowedUpstreamHosts: extraAllowedUpstreamHosts,
      streamChunkBytes: streamChunkBytes,
      upstreamConnectTimeout: upstreamConnectTimeout,
      upstreamReadTimeout: upstreamReadTimeout,
      maxStreamChunkRetries: maxStreamChunkRetries,
      updateCatalog: UpdateCatalog(
        binDirs: binDirsOverride ?? UpdateCatalog.defaultBinDirs,
      ),
    );
    if (ownsRelated) {
      final procRunner = resolvedRunner;
      final innertubeFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: ProcessYouTubeCookieProvider(
          browser: procRunner.browser,
          ytdlpOverride: procRunner.ytdlpOverride,
          logger: server._log,
        ),
        logger: server._log,
      );
      server._relatedRunner = innertubeFetcher;
      server._videoLikeRunner ??= innertubeFetcher;
      server._videoFeedbackRunner ??= innertubeFetcher;
      server._channelSubscriptionRunner ??= innertubeFetcher;
      server._recommendationsInnertubeFetcher ??= innertubeFetcher.fetchRecommendations;
      server._subscriptionsFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchSubscriptions(limit: limit);
      server._voiceContext.subscriptionsFetcher = server._subscriptionsFetcher;
      if (subscribedChannelsFetcher == null) {
        server._subscribedChannelDetailsFetcher ??= ({required int limit}) =>
            innertubeFetcher.fetchSubscribedChannelDetails(limit: limit);
        server._voiceContext.subscribedChannelDetailsFetcher =
            server._subscribedChannelDetailsFetcher;
      }
      server._subscribedChannelsFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchSubscribedChannels(limit: limit);
      server._voiceContext.subscribedChannelsFetcher = server._subscribedChannelsFetcher;
      if (historyFetcher == null) {
        server._historyWithStatusFetcher ??= ({required int limit}) =>
            innertubeFetcher.fetchHistoryWithStatus(limit: limit);
        server._voiceContext.historyWithStatusFetcher = server._historyWithStatusFetcher;
      }
      server._historyFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchHistory(limit: limit);
      server._voiceContext.historyFetcher = server._historyFetcher;
      server._playlistsFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchPlaylists(limit: limit);
      server._playlistVideosFetcher ??= (playlistId, {required int limit}) =>
          innertubeFetcher.fetchPlaylistVideos(playlistId, limit: limit);
    }
    if (ownsFeedChecker) {
      server._channelFeedChecker = ChannelFeedChecker(logger: server._log);
      server._voiceContext.channelFeedChecker = server._channelFeedChecker;
    }
    if (ownsReporter) {
      final extractor = watchSessionExtractorOverride ??
          ProcessWatchSessionExtractor(
            browser: (resolvedRunner as ProcessYtDlpRunner).browser,
            ytdlpOverride: resolvedRunner.ytdlpOverride,
            logger: server._log,
          );
      server._watchProgressReporter = WatchProgressReporter(
        extractor: extractor,
        pingTransport: watchPingTransportOverride,
        onReported: server._invalidateRecommendationsCache,
        logger: server._log,
      );
    }
    return server;
  }

  MyouProxyServer._internal({
    required this.httpPort,
    required this.udpPort,
    required this.defaultRecommendationsLimit,
    required this.runner,
    required ChannelVideosRunner? channelRunner,
    required SearchVideosRunner? searchRunner,
    required RelatedVideosRunner? relatedRunner,
    required bool ownsRelatedRunner,
    required VideoLikeRunner? videoLikeRunner,
    required VideoFeedbackRunner? videoFeedbackRunner,
    required ChannelSubscriptionRunner? channelSubscriptionRunner,
    required RecommendationsFetcher? recommendationsInnertubeFetcher,
    required RecommendationsFetcher? subscriptionsFetcher,
    required SubscribedChannelsFetcher? subscribedChannelsFetcher,
    required SubscribedChannelDetailsFetcher? subscribedChannelDetailsFetcher,
    required RecommendationsFetcher? historyFetcher,
    required PlaylistsFetcher? playlistsFetcher,
    required PlaylistVideosFetcher? playlistVideosFetcher,
    required WatchProgressReporter? watchProgressReporter,
    required bool ownsWatchProgressReporter,
    required LogUploader logUploader,
    required bool ownsLogUploader,
    required VoiceTranscriber? voiceTranscriber,
    required Duration voiceContextRefreshInterval,
    required String? channelStatsPath,
    required ChannelFeedChecker? channelFeedChecker,
    required bool ownsChannelFeedChecker,
    required this.transientRetryDelay,
    required this.extraAllowedUpstreamHosts,
    required this.streamChunkBytes,
    required this.upstreamConnectTimeout,
    required this.upstreamReadTimeout,
    required this.maxStreamChunkRetries,
    required UpdateCatalog updateCatalog,
  })  : _channelRunner = channelRunner,
        _searchRunner = searchRunner,
        _relatedRunner = relatedRunner,
        _ownsRelatedRunner = ownsRelatedRunner,
        _videoLikeRunner = videoLikeRunner,
        _videoFeedbackRunner = videoFeedbackRunner,
        _channelSubscriptionRunner = channelSubscriptionRunner,
        _recommendationsInnertubeFetcher = recommendationsInnertubeFetcher,
        _subscriptionsFetcher = subscriptionsFetcher,
        _subscribedChannelsFetcher = subscribedChannelsFetcher,
        _subscribedChannelDetailsFetcher = subscribedChannelDetailsFetcher,
        _historyFetcher = historyFetcher,
        _playlistsFetcher = playlistsFetcher,
        _playlistVideosFetcher = playlistVideosFetcher,
        _watchProgressReporter = watchProgressReporter,
        _ownsWatchProgressReporter = ownsWatchProgressReporter,
        _logUploader = logUploader,
        _ownsLogUploader = ownsLogUploader,
        _voiceTranscriber = voiceTranscriber,
        _voiceContextRefreshInterval = voiceContextRefreshInterval,
        _channelFeedChecker = channelFeedChecker,
        _ownsChannelFeedChecker = ownsChannelFeedChecker,
        _updateCatalog = updateCatalog {
    _channelStats = ChannelStatsStore(
      storagePath: channelStatsPath,
      logger: _log,
    );
    _voiceContext = VoiceContextCoordinator(
      channelStats: _channelStats,
      voiceTranscriber: _voiceTranscriber,
      refreshInterval: _voiceContextRefreshInterval,
      log: _log,
      subscriptionsFetcher: _subscriptionsFetcher,
      subscribedChannelsFetcher: _subscribedChannelsFetcher,
      subscribedChannelDetailsFetcher: _subscribedChannelDetailsFetcher,
      historyFetcher: _historyFetcher,
      historyWithStatusFetcher: _historyWithStatusFetcher,
      channelFeedChecker: _channelFeedChecker,
    );
    _streamProxy = StreamProxyHandler(
      runner: runner,
      transientRetryDelay: transientRetryDelay,
      extraAllowedUpstreamHosts: extraAllowedUpstreamHosts,
      streamChunkBytes: streamChunkBytes,
      upstreamConnectTimeout: upstreamConnectTimeout,
      upstreamReadTimeout: upstreamReadTimeout,
      maxStreamChunkRetries: maxStreamChunkRetries,
      videoIdRegex: _videoIdRegex,
      log: _log,
      sendJson: _sendJson,
      baseUrlFor: _baseUrlFor,
    );
  }

  int get boundHttpPort => _httpServer?.port ?? httpPort;
  int get boundUdpPort => _udpSocket?.port ?? udpPort;

  Future<void> start() async {
    _channelStats.load();
    _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, httpPort, shared: true);
    _httpServer!.listen(_handleHttpRequest);
    _log('[MYOU_SERVER] HTTP proxy listening on http://0.0.0.0:$boundHttpPort');

    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen(_handleUdpPacket);
      _log('[MYOU_SERVER] UDP discovery active on port $boundUdpPort');
    } catch (e) {
      _log('[MYOU_SERVER] Warning: failed to bind UDP discovery port $udpPort: $e');
    }

    _voiceContext.start();
  }

  Future<void> stop() async {
    _voiceContext.stop();
    _udpSocket?.close();
    if (_ownsWatchProgressReporter) {
      _watchProgressReporter?.close();
    }
    if (_ownsLogUploader) {
      _logUploader.close();
    }
    if (_ownsRelatedRunner && _relatedRunner is InnertubeRelatedVideosFetcher) {
      (_relatedRunner as InnertubeRelatedVideosFetcher).close();
    }
    if (_ownsChannelFeedChecker) {
      _channelFeedChecker?.close();
    }
    await _httpServer?.close(force: true);
    _streamProxy.close();
  }

  Future<void> refreshVoiceContext({bool refreshChannelFeeds = true}) =>
      _voiceContext.refresh(refreshChannelFeeds: refreshChannelFeeds);

  void _invalidateRecommendationsCache() {
    _browseCacheEpoch++;
    _recommendationsCache.invalidateAll();
    _relatedCache.invalidateAll(bumpKeyEpochs: false, clearPending: false);
    _historyCache.invalidateAll(bumpKeyEpochs: false);
    _playlistVideosCache.invalidateAll(bumpKeyEpochs: false);
  }

  Map<String, dynamic> _discoveryPayload() => {
        'service': 'myou-stream-proxy',
        'hostname': Platform.localHostname,
        'http_port': boundHttpPort,
        'platform': Platform.operatingSystem,
        'has_updates': _updateCatalog.hasAnyApk(),
        'voice_transcribe': _voiceTranscriber?.isConfigured ?? false,
        'voice_vocabulary_count': _voiceContext.voiceVocabulary.length,
      };

  void _handleUdpPacket(RawSocketEvent event) {
    final socket = _udpSocket;
    if (event != RawSocketEvent.read || socket == null) return;
    final dg = socket.receive();
    if (dg == null) return;
    final message = utf8.decode(dg.data, allowMalformed: true).trim();
    if (message == 'MYOU_PROXY_DISCOVERY_PING') {
      socket.send(utf8.encode(jsonEncode(_discoveryPayload())), dg.address, dg.port);
    }
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    req.response.headers.set('Access-Control-Allow-Origin', '*');
    req.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, HEAD, OPTIONS');
    req.response.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type, Accept');

    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    final remoteIp = req.connectionInfo?.remoteAddress.address ?? 'unknown';
    if (path != '/api/logs') {
      _log('[HTTP] ${req.method} ${req.uri.path}${req.uri.hasQuery ? "?${req.uri.query}" : ""} from $remoteIp');
    }
    try {
      if (path == '/health') {
        await _sendJson(req, HttpStatus.ok, {
          'status': 'ok',
          'version': '1.0.0',
          ..._discoveryPayload(),
        });
      } else if (path == '/api/logs') {
        await _sendJson(req, HttpStatus.ok, {'logs': List<String>.from(_logs)});
      } else if (path == '/api/logs/upload') {
        await _handleLogUpload(req);
      } else if (path == '/api/recommendations') {
        await _handleRecommendations(req);
      } else if (path == '/api/subscriptions') {
        await _handleVideoBrowseFeed(
          req,
          label: 'SUBS',
          fetcher: _subscriptionsFetcher,
          cache: _subscriptionsCache,
          trackGlobalInvalidation: false,
        );
      } else if (path == '/api/history') {
        await _handleVideoBrowseFeed(
          req,
          label: 'HISTORY',
          fetcher: _historyFetcher,
          cache: _historyCache,
          trackGlobalInvalidation: true,
        );
      } else if (path == '/api/channels') {
        await _handleChannels(req);
      } else if (path == '/api/channels/hide') {
        await _handleHideChannel(req);
      } else if (path == '/api/channels/order') {
        await _handleChannelsOrder(req);
      } else if (path == '/api/playlists') {
        await _handlePlaylists(req);
      } else if (path.startsWith('/api/playlists/')) {
        final rest = path.substring('/api/playlists/'.length).split('/');
        if (rest.length == 2 && rest[1] == 'videos') {
          final String playlistId;
          try {
            playlistId = Uri.decodeComponent(rest[0]).trim();
          } on ArgumentError {
            await _sendJson(req, HttpStatus.badRequest, {'error': 'malformed playlistId'});
            return;
          }
          await _handlePlaylistVideos(req, playlistId);
        } else {
          await _sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
        }
      } else if (path == '/api/search') {
        await _handleSearch(req);
      } else if (path == '/api/transcribe') {
        await _handleTranscribe(req);
      } else if (path == '/api/updates/latest') {
        await _handleUpdatesLatest(req);
      } else if (path.startsWith('/download/')) {
        final String filename;
        try {
          filename = Uri.decodeComponent(path.substring('/download/'.length));
        } on ArgumentError {
          await _sendJson(req, HttpStatus.badRequest, {'error': 'malformed download filename'});
          return;
        }
        await _handleDownload(req, filename);
      } else if (path.startsWith('/api/resolve/')) {
        final videoId = path.substring('/api/resolve/'.length).trim();
        await _handleResolve(req, videoId);
      } else if (path.startsWith('/api/related/')) {
        final videoId = path.substring('/api/related/'.length).trim();
        await _handleRelatedVideos(req, videoId);
      } else if (path.startsWith('/api/watch-progress/')) {
        final videoId = path.substring('/api/watch-progress/'.length).trim();
        await _handleWatchProgress(req, videoId);
      } else if (path.startsWith('/api/video/')) {
        final rest = path.substring('/api/video/'.length).split('/');
        if (rest.length == 2 && rest[1] == 'like') {
          await _handleVideoLike(req, rest[0].trim());
        } else if (rest.length == 2 && rest[1] == 'feedback') {
          await _handleVideoFeedback(req, rest[0].trim());
        } else {
          await _sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
        }
      } else if (path.startsWith('/api/channel/')) {
        final rest = path.substring('/api/channel/'.length).split('/');
        if (rest.length == 2 && (rest[1] == 'videos' || rest[1] == 'subscription')) {
          final String channelId;
          try {
            channelId = Uri.decodeComponent(rest[0]).trim();
          } on ArgumentError {
            await _sendJson(req, HttpStatus.badRequest, {'error': 'malformed channelId'});
            return;
          }
          if (rest[1] == 'videos') {
            await _handleChannelVideos(req, channelId);
          } else {
            await _handleChannelSubscription(req, channelId);
          }
        } else {
          await _sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
        }
      } else if (path.startsWith('/stream/')) {
        final videoId = path.substring('/stream/'.length).trim();
        final itag = (req.uri.queryParameters['itag'] ?? req.uri.queryParameters['format'] ?? '').trim();
        await _streamProxy.handleStream(req, videoId, itag);
      } else if (path.startsWith('/hls/')) {
        await _streamProxy.handleHlsPlaylist(req, path);
      } else if (path == '/hls_proxy') {
        await _streamProxy.handleHlsProxy(req);
      } else {
        await _sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
      }
    } catch (e, stack) {
      _log('[ERROR] ${req.method} $path: $e');
      print('[MYOU_SERVER] Error handling ${req.method} $path: $e\n$stack');
      try {
        await _sendJson(req, HttpStatus.internalServerError, {'error': e.toString()});
      } catch (_) {
        // Client may already have disconnected; outer catch already logged stack.
      }
    }
  }

  Future<void> _sendJson(HttpRequest req, int statusCode, Map<String, dynamic> payload) async {
    req.response.statusCode = statusCode;
    req.response.headers.contentType = ContentType.json;
    req.response.write(jsonEncode(payload));
    await req.response.close();
  }

  String _baseUrlFor(HttpRequest req) {
    final host = req.headers.value('host') ?? '127.0.0.1:$boundHttpPort';
    return 'http://$host';
  }

  Future<void> _handleRecommendations(HttpRequest req) async {
    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100)
        ? parsedLimit
        : defaultRecommendationsLimit;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    final result = await _recommendationsCache.getOrFetch(
      key: limit,
      forceRefresh: forceRefresh,
      fetch: () => _fetchRecommendationsWithWatchProgress(limit: limit),
    );
    if (!result.cached) {
      _voiceContext.recordPassiveChannels(
        result.entry.value.map((v) => (channelId: v.channelId, name: v.channel, avatarUrl: '')),
      );
      _log('[RECS] Fetched ${result.entry.value.length} recommendations (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, {
      'videos': result.entry.value.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<({CachedEntry<V> entry, bool cached})?> _fetchWithEpochCache<K, V>({
    required HttpRequest req,
    required K cacheKey,
    required bool forceRefresh,
    required EpochTtlCache<K, V> cache,
    required Future<V> Function() fetch,
    required bool trackGlobalInvalidation,
    bool Function(V value)? shouldCache,
  }) async {
    try {
      return await cache.getOrFetch(
        key: cacheKey,
        forceRefresh: forceRefresh,
        fetch: fetch,
        shouldCache: shouldCache,
        externalEpoch: trackGlobalInvalidation ? () => _browseCacheEpoch : null,
      );
    } on StateError catch (e) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
      return null;
    } on HttpException catch (e) {
      await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
      return null;
    }
  }

  Future<void> _handleVideoBrowseFeed(
    HttpRequest req, {
    required String label,
    required RecommendationsFetcher? fetcher,
    required EpochTtlCache<int, List<RecommendedVideo>> cache,
    required bool trackGlobalInvalidation,
  }) async {
    if (fetcher == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': '$label feed requires authenticated Innertube cookies',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100)
        ? parsedLimit
        : defaultRecommendationsLimit;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    final result = await _fetchWithEpochCache<int, List<RecommendedVideo>>(
      req: req,
      cacheKey: limit,
      forceRefresh: forceRefresh,
      cache: cache,
      fetch: () => fetcher(limit: limit),
      trackGlobalInvalidation: trackGlobalInvalidation,
      shouldCache: (videos) => videos.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      _voiceContext.recordPassiveChannels(
        result.entry.value.map((v) => (channelId: v.channelId, name: v.channel, avatarUrl: '')),
      );
      _log('[$label] Fetched ${result.entry.value.length} videos (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, {
      'videos': result.entry.value.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> _handleChannels(HttpRequest req) async {
    if (req.method != 'GET') {
      req.response.headers.set('Allow', 'GET, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'GET required'});
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= VoiceContextCoordinator.subscribedChannelsLimit)
        ? parsedLimit
        : 100;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    if ((forceRefresh || _channelStats.isEmpty) && _voiceContext.hasAnyStatsFetcher) {
      await _voiceContext.refresh(refreshChannelFeeds: false);
    }
    if (_channelFeedChecker != null) {
      await _voiceContext.refreshChannelNewVideos(forceRefresh: forceRefresh);
    }

    final channels = _channelStats.orderedChannels(
      limit: limit,
      prioritizeNew: true,
      excludeHidden: true,
    );
    await _sendJson(req, HttpStatus.ok, {
      'channels': channels.map((c) => c.toJson()).toList(),
      'total': _channelStats.visibleLength,
      'updatedAt': _channelStats.updatedAt?.toUtc().toIso8601String(),
    });
  }

  Future<Map<String, dynamic>?> _readPostJsonObject(HttpRequest req, int maxBytes) async {
    if (req.method != 'POST') {
      req.response.headers.set('Allow', 'POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'POST required'});
      return null;
    }
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > maxBytes) {
        await _sendJson(req, HttpStatus.requestEntityTooLarge, {'error': 'request body too large'});
        return null;
      }
    }
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'JSON object required'});
        return null;
      }
      return decoded;
    } on FormatException catch (e) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid JSON: ${e.message}'});
      return null;
    }
  }

  Future<void> _handleHideChannel(HttpRequest req) async {
    final body = await _readPostJsonObject(req, _maxChannelHideBodyBytes);
    if (body == null) return;

    final rawId = body['channelId'];
    final rawName = body['name'];
    if ((rawId != null && rawId is! String) || (rawName != null && rawName is! String)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'channelId and name must be strings'});
      return;
    }
    final channelId = (rawId as String?)?.trim() ?? '';
    final name = (rawName as String?)?.trim() ?? '';
    if (channelId.isEmpty && name.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'channelId or name required'});
      return;
    }

    final hidden = _channelStats.hideChannel(channelId: channelId, name: name);
    if (!hidden) {
      await _sendJson(req, HttpStatus.notFound, {'error': 'channel not found'});
      return;
    }
    _channelStats.save();
    _log('[CHANNELS] Hidden channel id="$channelId" name="$name"');
    await _sendJson(req, HttpStatus.ok, {'status': 'ok'});
  }

  Future<void> _handleChannelsOrder(HttpRequest req) async {
    final body = await _readPostJsonObject(req, _maxChannelOrderBodyBytes);
    if (body == null) return;

    final rawIds = body['pinnedChannelIds'];
    if (rawIds is! List || rawIds.length > _maxPinnedChannels) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'pinnedChannelIds list required (max $_maxPinnedChannels)',
      });
      return;
    }
    final ids = <String>[];
    for (final item in rawIds) {
      if (item is! String) {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'pinnedChannelIds entries must be strings'});
        return;
      }
      ids.add(item);
    }

    final pinnedCount = _channelStats.setPinnedChannels(ids);
    _channelStats.save();
    _log('[CHANNELS] Updated pinned order ($pinnedCount pinned)');
    await _sendJson(req, HttpStatus.ok, {'status': 'ok', 'pinnedCount': pinnedCount});
  }

  Future<void> _handlePlaylists(HttpRequest req) async {
    final fetcher = _playlistsFetcher;
    if (fetcher == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'PLAYLISTS requires authenticated Innertube cookies',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100) ? parsedLimit : 50;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    final result = await _fetchWithEpochCache<int, List<PlaylistSummary>>(
      req: req,
      cacheKey: limit,
      forceRefresh: forceRefresh,
      cache: _playlistsCache,
      fetch: () => fetcher(limit: limit),
      trackGlobalInvalidation: false,
      shouldCache: (playlists) => playlists.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      _log('[PLAYLISTS] Fetched ${result.entry.value.length} playlists (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, {
      'playlists': result.entry.value.map((p) => p.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> _handlePlaylistVideos(HttpRequest req, String playlistId) async {
    if (!_playlistIdRegex.hasMatch(playlistId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid playlistId'});
      return;
    }

    final fetcher = _playlistVideosFetcher;
    if (fetcher == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'PLAYLIST videos require authenticated Innertube cookies',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100) ? parsedLimit : 50;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$playlistId:$limit';

    final result = await _fetchWithEpochCache<String, PlaylistVideosData>(
      req: req,
      cacheKey: cacheKey,
      forceRefresh: forceRefresh,
      cache: _playlistVideosCache,
      fetch: () => fetcher(playlistId, limit: limit),
      trackGlobalInvalidation: true,
      shouldCache: (data) => data.videos.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      _log('[PLAYLIST] $playlistId -> ${result.entry.value.videos.length} videos (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, result.entry.value.toJson());
  }

  Future<List<RecommendedVideo>> _fetchRecommendationsWithWatchProgress({
    required int limit,
  }) async {
    final innertubeFetcher = _recommendationsInnertubeFetcher;
    if (innertubeFetcher != null) {
      try {
        final videos = await innertubeFetcher(limit: limit);
        if (videos.isNotEmpty) {
          return videos;
        }
        _log('[RECS] Innertube /browse returned empty; falling back to yt-dlp');
      } catch (e) {
        _log('[RECS] Innertube /browse failed ($e); falling back to yt-dlp');
      }
    }
    return runner.fetchRecommendations(limit: limit);
  }

  Future<void> _handleSearch(HttpRequest req) async {
    final query = (req.uri.queryParameters['q'] ?? '').trim();
    if (query.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'missing search query'});
      return;
    }
    if (query.length > 200) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'search query too long'});
      return;
    }

    final searchRunner = _searchRunner;
    if (searchRunner == null) {
      await _sendJson(req, HttpStatus.notImplemented, {
        'error': 'search not supported by runner',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100)
        ? parsedLimit
        : defaultRecommendationsLimit;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '${query.toLowerCase()}:$limit';

    final result = await _searchCache.getOrFetch(
      key: cacheKey,
      forceRefresh: forceRefresh,
      fetch: () => searchRunner is RichSearchRunner
          ? searchRunner.searchAll(query, limit: limit)
          : searchRunner
              .searchVideos(query, limit: limit)
              .then((videos) => SearchResultsData(videos: videos)),
    );
    if (!result.cached) {
      _log(
        '[SEARCH] "$query" -> ${result.entry.value.channels.length} channels, '
        '${result.entry.value.videos.length} videos (limit=$limit, refresh=$forceRefresh)',
      );
    }

    await _sendJson(req, HttpStatus.ok, {
      'query': query,
      'channels': result.entry.value.channels.map((c) => c.toJson()).toList(),
      'videos': result.entry.value.videos.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> _handleChannelVideos(HttpRequest req, String channelId) async {
    if (!_channelIdRegex.hasMatch(channelId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid channelId'});
      return;
    }

    final channelRunner = _channelRunner;
    if (channelRunner == null) {
      await _sendJson(req, HttpStatus.notImplemented, {
        'error': 'channel videos not supported by runner',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 100)
        ? parsedLimit
        : defaultRecommendationsLimit;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$channelId:$limit';

    final result = await _channelVideosCache.getOrFetch(
      key: cacheKey,
      forceRefresh: forceRefresh,
      fetch: () => channelRunner.fetchChannelVideos(channelId, limit: limit),
    );
    final data = result.entry.value;
    if (!result.cached) {
      _voiceContext.recordPassiveChannels([
        (channelId: data.channelId, name: data.channelName, avatarUrl: data.avatarUrl),
      ]);
      _log('[CHANNEL] $channelId -> ${data.videos.length} videos (limit=$limit, refresh=$forceRefresh)');
    }
    await _sendJson(req, HttpStatus.ok, data.toJson());
  }

  void _invalidateSubscriptionsCache() {
    _subscriptionsCache.invalidateAll();
  }

  Future<void> _handleChannelSubscription(HttpRequest req, String channelId) async {
    if (!_ucChannelIdRegex.hasMatch(channelId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'canonical UC channelId required'});
      return;
    }
    if (req.method != 'GET' && req.method != 'POST') {
      req.response.headers.set('Allow', 'GET, POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'GET or POST required'});
      return;
    }

    final subRunner = _channelSubscriptionRunner;
    if (subRunner == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'channel subscription API not configured',
      });
      return;
    }

    Future<Map<String, dynamic>?> runSubAction(
      Future<Map<String, dynamic>> Function() action,
    ) async {
      try {
        return await action();
      } on StateError catch (e) {
        await _sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
        return null;
      } on HttpException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
        return null;
      } on FormatException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
        return null;
      } on TimeoutException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message ?? 'upstream timeout'});
        return null;
      }
    }

    if (req.method == 'GET') {
      final forceRefresh = req.uri.queryParameters['refresh'] == '1';
      final payload = await runSubAction(() async {
        final info = await subRunner.fetchChannelSubscriptionStatus(
          channelId,
          forceRefresh: forceRefresh,
        );
        return info.toJson();
      });
      if (payload != null) {
        await _sendJson(req, HttpStatus.ok, payload);
      }
      return;
    }

    final body = await _readPostJsonObject(req, _maxChannelSubscriptionBodyBytes);
    if (body == null) return;
    final rawSubscribed = body['subscribed'];
    if (rawSubscribed is! bool) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'subscribed boolean required'});
      return;
    }
    final rawName = body['channelName'];
    final rawAvatar = body['avatarUrl'];
    if ((rawName != null && rawName is! String) || (rawAvatar != null && rawAvatar is! String)) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'channelName and avatarUrl must be strings',
      });
      return;
    }
    final channelName = (rawName as String?)?.trim() ?? '';
    final avatarUrl = (rawAvatar as String?)?.trim() ?? '';

    final payload = await runSubAction(() async {
      await subRunner.setChannelSubscription(channelId, subscribed: rawSubscribed);
      _channelStats.setChannelSubscribed(
        channelId: channelId,
        name: channelName,
        avatarUrl: avatarUrl,
        subscribed: rawSubscribed,
      );
      _channelStats.save();
      _voiceContext.rebuildVocabulary();
      _invalidateSubscriptionsCache();
      _log('[SUB] $channelId -> subscribed=$rawSubscribed');
      return ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: rawSubscribed,
        authenticated: true,
      ).toJson();
    });
    if (payload != null) {
      await _sendJson(req, HttpStatus.ok, payload);
    }
  }

  Future<void> _handleResolve(HttpRequest req, String videoId) async {
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }

    if (req.uri.queryParameters['refresh'] == '1') {
      _streamProxy.evictVideoCache(videoId);
    }

    final manifest = await _streamProxy.getOrExtractManifest(videoId);
    final resolved = FormatSelector.selectStreams(
      videoId: videoId,
      manifest: manifest,
      baseUrl: _baseUrlFor(req),
    );
    final top = resolved.videoStreams.isNotEmpty
        ? '${resolved.videoStreams.first.height}p/${resolved.videoStreams.first.formatId}(hasAudio=${resolved.videoStreams.first.hasAudio})'
        : 'none';
    final defaultAudio = resolved.audioTracks.isNotEmpty
        ? '${resolved.audioTracks.first.formatId}(${resolved.audioTracks.first.language.isNotEmpty ? resolved.audioTracks.first.language : "default"},orig=${resolved.audioTracks.first.isOriginal})'
        : 'none';
    _log(
      '[RESOLVE] $videoId -> ${resolved.videoStreams.length} streams '
      '(top=$top, extAudio=${resolved.audioUrl.isNotEmpty}, '
      'audioTracks=${resolved.audioTracks.length}, defaultAudio=$defaultAudio, isLive=${resolved.isLive})',
    );
    await _sendJson(req, HttpStatus.ok, resolved.toJson());
  }

  Future<void> _handleRelatedVideos(HttpRequest req, String videoId) async {
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }

    final relatedRunner = _relatedRunner;
    if (relatedRunner == null) {
      await _sendJson(req, HttpStatus.notImplemented, {
        'error': 'related videos not supported by runner',
      });
      return;
    }

    final parsedLimit = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= 50)
        ? parsedLimit
        : 20;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$videoId:$limit';

    final result = await _relatedCache.getOrFetch(
      key: cacheKey,
      forceRefresh: forceRefresh,
      fetch: () => relatedRunner.fetchRelatedVideos(videoId, limit: limit),
    );
    if (!result.cached) {
      _log('[RELATED] $videoId -> ${result.entry.value.length} videos (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, {
      'videoId': videoId,
      'videos': result.entry.value.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> _handleVideoLike(HttpRequest req, String videoId) async {
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }

    if (req.method != 'GET' && req.method != 'POST') {
      req.response.headers.set('Allow', 'GET, POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'GET or POST required'});
      return;
    }

    final likeRunner = _videoLikeRunner;
    if (likeRunner == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'video like API not configured',
      });
      return;
    }

    Future<Map<String, dynamic>?> runLikeAction(
      Future<Map<String, dynamic>> Function() action,
    ) async {
      try {
        return await action();
      } on StateError catch (e) {
        await _sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
        return null;
      } on HttpException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
        return null;
      } on FormatException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
        return null;
      } on TimeoutException catch (e) {
        await _sendJson(req, HttpStatus.badGateway, {'error': e.message ?? 'upstream timeout'});
        return null;
      }
    }

    if (req.method == 'GET') {
      final payload = await runLikeAction(() async {
        final info = await likeRunner.fetchVideoLikeStatus(videoId);
        return info.toJson();
      });
      if (payload != null) {
        await _sendJson(req, HttpStatus.ok, payload);
      }
      return;
    }

    final body = await _readPostJsonObject(req, _maxVideoLikeBodyBytes);
    if (body == null) return;
    final rawStatus = body['status'];
    if (rawStatus is! String || !InnertubeRelatedVideosFetcher.validLikeStatuses.contains(rawStatus)) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'status must be one of: like, dislike, none',
      });
      return;
    }

    final payload = await runLikeAction(() async {
      await likeRunner.setVideoLikeStatus(videoId, rawStatus);
      _log('[LIKE] $videoId -> $rawStatus');
      return {'status': rawStatus, 'videoId': videoId};
    });
    if (payload != null) {
      await _sendJson(req, HttpStatus.ok, payload);
    }
  }

  void _evictFeedbackFromRecommendationsCache({
    required String videoId,
    required String action,
    String channelId = '',
    String channelName = '',
  }) {
    _recommendationsCache.bumpEpoch();
    _recommendationsCache.clearInFlight();

    var resolvedChannelId = channelId.trim();
    var resolvedChannelName = channelName.trim();
    if (action == 'dont_recommend_channel' &&
        resolvedChannelId.isEmpty &&
        resolvedChannelName.isEmpty) {
      for (final entry in _recommendationsCache.values) {
        for (final v in entry.value) {
          if (v.id == videoId) {
            resolvedChannelId = v.channelId.trim();
            resolvedChannelName = v.channel.trim();
            break;
          }
        }
        if (resolvedChannelId.isNotEmpty || resolvedChannelName.isNotEmpty) break;
      }
    }

    final lowerName = resolvedChannelName.toLowerCase();
    final emptyKeys = <int>[];
    final updates = <int, CachedEntry<List<RecommendedVideo>>>{};
    for (final entry in _recommendationsCache.entries) {
      final cached = entry.value;
      final filtered = cached.value.where((v) {
        if (action == 'not_interested') {
          return v.id != videoId;
        }
        if (resolvedChannelId.isNotEmpty) {
          return v.channelId != resolvedChannelId;
        }
        if (lowerName.isNotEmpty) {
          return v.channel.trim().toLowerCase() != lowerName;
        }
        return v.id != videoId;
      }).toList();
      if (filtered.isEmpty) {
        emptyKeys.add(entry.key);
      } else {
        final remainingTtl = cached.expiresAt.difference(DateTime.now());
        if (remainingTtl <= Duration.zero) {
          emptyKeys.add(entry.key);
        } else {
          updates[entry.key] = CachedEntry(filtered, remainingTtl);
        }
      }
    }
    for (final entry in updates.entries) {
      _recommendationsCache.putEntry(entry.key, entry.value);
    }
    for (final key in emptyKeys) {
      _recommendationsCache.remove(key);
    }
  }

  Future<void> _handleVideoFeedback(HttpRequest req, String videoId) async {
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }

    final body = await _readPostJsonObject(req, _maxVideoFeedbackBodyBytes);
    if (body == null) return;

    final feedbackRunner = _videoFeedbackRunner;
    if (feedbackRunner == null) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'video feedback API not configured',
      });
      return;
    }
    final rawAction = body['action'];
    if (rawAction is! String ||
        !InnertubeRelatedVideosFetcher.validFeedbackActions.contains(rawAction)) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'action must be one of: not_interested, dont_recommend_channel',
      });
      return;
    }
    final rawChannelId = body['channelId'];
    final rawChannel = body['channel'];
    if ((rawChannelId != null && rawChannelId is! String) ||
        (rawChannel != null && rawChannel is! String)) {
      await _sendJson(req, HttpStatus.badRequest, {
        'error': 'channelId and channel must be strings',
      });
      return;
    }
    final channelId = (rawChannelId as String?)?.trim() ?? '';
    final channel = (rawChannel as String?)?.trim() ?? '';

    try {
      await feedbackRunner.submitVideoFeedback(videoId, rawAction);
    } on FeedbackTokenUnavailableException catch (e) {
      await _sendJson(req, HttpStatus.conflict, {'error': e.message});
      return;
    } on StateError catch (e) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
      return;
    } on HttpException catch (e) {
      await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
      return;
    } on TimeoutException catch (e) {
      await _sendJson(req, HttpStatus.badGateway, {'error': e.message ?? 'upstream timeout'});
      return;
    }

    _evictFeedbackFromRecommendationsCache(
      videoId: videoId,
      action: rawAction,
      channelId: channelId,
      channelName: channel,
    );
    _log('[FEEDBACK] $videoId -> $rawAction (channelId="$channelId")');
    await _sendJson(req, HttpStatus.ok, {
      'status': 'ok',
      'videoId': videoId,
      'action': rawAction,
    });
  }

  Future<void> _handleWatchProgress(HttpRequest req, String videoId) async {
    if (req.method != 'POST') {
      req.response.headers.set('Allow', 'POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'POST required'});
      return;
    }
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }

    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > _maxWatchProgressBodyBytes) {
        await _sendJson(req, HttpStatus.requestEntityTooLarge, {'error': 'request body too large'});
        return;
      }
    }

    final WatchProgressUpdate update;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'JSON object required'});
        return;
      }
      update = WatchProgressUpdate.fromJson(videoId, decoded);
    } on FormatException catch (e) {
      await _sendJson(req, HttpStatus.badRequest, {'error': e.message});
      return;
    }

    if (update.positionSec > 0 ||
        update.event == WatchProgressEvent.start ||
        update.event == WatchProgressEvent.ended) {
      _channelStats.markVideoWatched(videoId);
    }

    await _sendJson(req, HttpStatus.accepted, {
      'status': 'accepted',
      'videoId': videoId,
      'event': update.event,
    });

    final reporter = _watchProgressReporter;
    if (reporter != null) {
      unawaited(
        reporter.handleUpdate(update).catchError((Object e) {
          _log('[WATCH] Error handling $videoId: $e');
        }),
      );
    }
  }

  Future<void> _handleLogUpload(HttpRequest req) async {
    if (req.method != 'POST') {
      req.response.headers.set('Allow', 'POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'POST required'});
      return;
    }

    if (req.contentLength > _maxLogUploadBodyBytes) {
      await _sendJson(
        req,
        HttpStatus.requestEntityTooLarge,
        {'error': 'Log payload too large (max 1 MB)'},
      );
      return;
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > _maxLogUploadBodyBytes) {
        await _sendJson(
          req,
          HttpStatus.requestEntityTooLarge,
          {'error': 'Log payload too large (max 1 MB)'},
        );
        return;
      }
    }

    final bytes = builder.takeBytes();
    final String rawBody;
    try {
      rawBody = utf8.decode(bytes);
    } on FormatException {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Invalid UTF-8 log payload'});
      return;
    }

    final mime = req.headers.contentType?.mimeType.trim().toLowerCase() ?? '';
    final String content;
    if (mime == 'application/json') {
      try {
        final decoded = jsonDecode(rawBody);
        if (decoded is! Map || decoded['content'] is! String) {
          await _sendJson(
            req,
            HttpStatus.badRequest,
            {'error': 'JSON body must include string field "content"'},
          );
          return;
        }
        content = decoded['content'] as String;
      } on FormatException {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'Malformed JSON body'});
        return;
      }
    } else {
      content = rawBody;
    }

    if (content.trim().isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Log content is empty'});
      return;
    }

    final sw = Stopwatch()..start();
    try {
      final url = await _logUploader.upload(content);
      _log('[LOGS_UPLOAD] Uploaded ${bytes.length} bytes -> $url in ${sw.elapsedMilliseconds}ms');
      await _sendJson(req, HttpStatus.ok, {'url': url});
    } on LogUploadException catch (e) {
      _log('[LOGS_UPLOAD] Upload failed HTTP ${e.statusCode}: ${e.message}');
      await _sendJson(req, e.statusCode, {'error': e.message});
    }
  }

  Future<void> _handleTranscribe(HttpRequest req) async {
    if (req.method != 'POST') {
      req.response.headers.set('Allow', 'POST, OPTIONS');
      await _sendJson(req, HttpStatus.methodNotAllowed, {'error': 'POST required'});
      return;
    }

    final transcriber = _voiceTranscriber;
    if (transcriber == null || !transcriber.isConfigured) {
      await _sendJson(
        req,
        HttpStatus.serviceUnavailable,
        {'error': 'Voice transcription is not configured on this server.'},
      );
      return;
    }

    final rawMime = req.headers.contentType?.mimeType.trim().toLowerCase() ?? '';
    final mimeType = (rawMime.isEmpty || rawMime == 'application/octet-stream')
        ? 'audio/wav'
        : rawMime;
    if (!_allowedTranscribeMimeTypes.contains(mimeType)) {
      await _sendJson(
        req,
        HttpStatus.badRequest,
        {'error': 'Unsupported audio content type: $mimeType'},
      );
      return;
    }

    if (req.contentLength > _maxTranscribeBodyBytes) {
      await _sendJson(
        req,
        HttpStatus.requestEntityTooLarge,
        {'error': 'Audio payload too large (max 2 MB)'},
      );
      return;
    }

    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
      if (builder.length > _maxTranscribeBodyBytes) {
        await _sendJson(
          req,
          HttpStatus.requestEntityTooLarge,
          {'error': 'Audio payload too large (max 2 MB)'},
        );
        return;
      }
    }

    final audioBytes = builder.takeBytes();
    if (audioBytes.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'Audio payload is empty'});
      return;
    }

    final sw = Stopwatch()..start();
    final vocabulary = _voiceContext.voiceVocabulary;
    try {
      final String text;
      if (transcriber is VocabularyAwareVoiceTranscriber && vocabulary.isNotEmpty) {
        text = await transcriber.transcribeWithVocabulary(
          audioBytes,
          mimeType: mimeType,
          customVocabulary: vocabulary,
        );
      } else {
        text = await transcriber.transcribe(audioBytes, mimeType: mimeType);
      }
      _log(
        '[VOICE] Transcribed ${audioBytes.length} bytes ($mimeType, vocab=${vocabulary.length}) '
        '-> ${text.length} chars in ${sw.elapsedMilliseconds}ms',
      );
      await _sendJson(req, HttpStatus.ok, {
        'text': text,
        'provider': transcriber.providerName,
      });
    } on VoiceTranscribeException catch (e) {
      _log('[VOICE] Transcription error HTTP ${e.statusCode}: ${e.message}');
      await _sendJson(req, e.statusCode, {'error': e.message});
    }
  }

  Future<void> _handleUpdatesLatest(HttpRequest req) async {
    final target = req.uri.queryParameters['target'] ?? '';
    final abi = req.uri.queryParameters['abi'] ?? '';
    final candidate = _updateCatalog.selectLatest(
      baseUrl: _baseUrlFor(req),
      target: target,
      abi: abi,
    );
    if (candidate == null) {
      await _sendJson(req, HttpStatus.notFound, {
        'error': 'No APK builds found on this server.',
      });
      return;
    }
    await _sendJson(req, HttpStatus.ok, candidate.toUpdateJson());
  }

  Future<void> _handleDownload(HttpRequest req, String filename) async {
    final file = _updateCatalog.resolveDownloadFile(filename);
    if (file == null) {
      await _sendJson(req, HttpStatus.notFound, {
        'error': 'APK not found: $filename',
      });
      return;
    }

    final size = file.lengthSync();
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType =
        ContentType('application', 'vnd.android.package-archive');
    req.response.headers.set('Content-Disposition', 'attachment; filename="${file.uri.pathSegments.last}"');
    req.response.headers.contentLength = size;

    if (req.method != 'HEAD') {
      try {
        await req.response.addStream(file.openRead());
      } catch (_) {
        // Client may disconnect mid-download.
      }
    }
    try {
      await req.response.close();
    } catch (_) {
      // Best-effort close after download ends or disconnects.
    }
  }
}
