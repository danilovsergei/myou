import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'channel_feed_checker.dart';
import 'channel_stats_store.dart';
import 'format_selector.dart';
import 'log_uploader.dart';
import 'models.dart';
import 'related_videos_fetcher.dart';
import 'update_catalog.dart';
import 'voice_transcriber.dart';
import 'watch_progress_reporter.dart';
import 'ytdlp_runner.dart';

class _CachedEntry<T> {
  final T value;
  final DateTime expiresAt;
  final DateTime createdAt;

  _CachedEntry(this.value, Duration ttl)
      : createdAt = DateTime.now(),
        expiresAt = DateTime.now().add(ttl);

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

typedef RecommendationsFetcher = Future<List<RecommendedVideo>> Function({required int limit});
typedef HistoryWithStatusFetcher = Future<({List<RecommendedVideo> videos, bool isPartial})>
    Function({required int limit});
typedef SubscribedChannelsFetcher = Future<List<String>> Function({required int limit});
typedef SubscribedChannelDetailsFetcher = Future<List<ChannelSummary>> Function({required int limit});
typedef PlaylistsFetcher = Future<List<PlaylistSummary>> Function({required int limit});
typedef PlaylistVideosFetcher = Future<PlaylistVideosData> Function(
  String playlistId, {
  required int limit,
});

class MyouProxyServer {
  static const String _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const Duration _recommendationsTtl = Duration(minutes: 2);
  static const Duration _relatedTtl = Duration(minutes: 5);
  static const int _maxRelatedCacheEntries = 64;
  static const int _maxWatchProgressBodyBytes = 8192;
  static const int _maxLogUploadBodyBytes = 1024 * 1024;
  static const int _maxTranscribeBodyBytes = 2 * 1024 * 1024;
  static const int _voiceSubscribedChannelsLimit = 500;
  static const int _voiceHistoryBackfillLimit = 1000;
  static const int _voiceHistoryIncrementalLimit = 100;
  static const int _voiceVocabularyMaxTerms = 500;
  static const int _channelFeedCheckLimit = 60;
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
  static const Duration _manifestTtl = Duration(hours: 5);
  static const Duration _liveManifestTtl = Duration(minutes: 15);
  static const Duration _freshStreamWindow = Duration(seconds: 15);
  static const int _transientMaxRetries = 2;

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
  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);
  static final RegExp _videoIdRegex = RegExp(r'^[A-Za-z0-9_-]{3,32}$');
  static final RegExp _channelIdRegex = FormatSelector.routeChannelIdRegex;
  static final RegExp _ucChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{2,62}$');
  static final RegExp _playlistIdRegex = RegExp(r'^(?!VL$)[A-Za-z0-9_-]{2,80}$');

  int _browseCacheEpoch = 0;
  int _recommendationsEpoch = 0;
  final Map<int, _CachedEntry<List<RecommendedVideo>>> _recommendationsCache = {};
  final Map<int, Future<List<RecommendedVideo>>> _inFlightRecommendations = {};
  final Map<int, _CachedEntry<List<RecommendedVideo>>> _subscriptionsCache = {};
  final Map<int, Future<List<RecommendedVideo>>> _inFlightSubscriptions = {};
  final Map<int, int> _subscriptionsEpoch = {};
  final Map<int, _CachedEntry<List<RecommendedVideo>>> _historyCache = {};
  final Map<int, Future<List<RecommendedVideo>>> _inFlightHistory = {};
  final Map<int, int> _historyEpoch = {};
  final Map<int, _CachedEntry<List<PlaylistSummary>>> _playlistsCache = {};
  final Map<int, Future<List<PlaylistSummary>>> _inFlightPlaylists = {};
  final Map<int, int> _playlistsEpoch = {};
  final Map<String, _CachedEntry<PlaylistVideosData>> _playlistVideosCache = {};
  final Map<String, Future<PlaylistVideosData>> _inFlightPlaylistVideos = {};
  final Map<String, int> _playlistVideosEpoch = {};
  final Map<String, _CachedEntry<ChannelVideosData>> _channelVideosCache = {};
  final Map<String, Future<ChannelVideosData>> _inFlightChannelVideos = {};
  final Map<String, _CachedEntry<SearchResultsData>> _searchCache = {};
  final Map<String, Future<SearchResultsData>> _inFlightSearch = {};
  final Map<String, int> _searchEpoch = {};
  final Map<String, _CachedEntry<List<RecommendedVideo>>> _relatedCache = {};
  final Map<String, Future<List<RecommendedVideo>>> _inFlightRelated = {};
  final Map<String, int> _relatedEpoch = {};

  final Map<String, _CachedEntry<Map<String, dynamic>>> _manifestCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlightManifests = {};
  final Map<String, _CachedEntry<String>> _streamUrlCache = {};
  final Map<String, int> _streamContentLengthCache = {};
  final List<String> _logs = [];

  Timer? _voiceContextRefreshTimer;
  Future<void>? _inFlightVoiceContextRefresh;
  Future<void>? _inFlightChannelFeedRefresh;
  bool _stopped = false;
  late final ChannelStatsStore _channelStats;
  List<String> _voiceVocabulary = const [];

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
      if (subscribedChannelsFetcher == null) {
        server._subscribedChannelDetailsFetcher ??= ({required int limit}) =>
            innertubeFetcher.fetchSubscribedChannelDetails(limit: limit);
      }
      server._subscribedChannelsFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchSubscribedChannels(limit: limit);
      if (historyFetcher == null) {
        server._historyWithStatusFetcher ??= ({required int limit}) =>
            innertubeFetcher.fetchHistoryWithStatus(limit: limit);
      }
      server._historyFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchHistory(limit: limit);
      server._playlistsFetcher ??= ({required int limit}) =>
          innertubeFetcher.fetchPlaylists(limit: limit);
      server._playlistVideosFetcher ??= (playlistId, {required int limit}) =>
          innertubeFetcher.fetchPlaylistVideos(playlistId, limit: limit);
    }
    if (ownsFeedChecker) {
      server._channelFeedChecker = ChannelFeedChecker(logger: server._log);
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
  }

  int get boundHttpPort => _httpServer?.port ?? httpPort;
  int get boundUdpPort => _udpSocket?.port ?? udpPort;

  Future<void> start() async {
    _stopped = false;
    _channelStats.load();
    _rebuildVoiceVocabulary();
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

    if (_shouldRefreshVoiceContext()) {
      unawaited(refreshVoiceContext());
      if (_voiceContextRefreshInterval > Duration.zero) {
        _voiceContextRefreshTimer = Timer.periodic(_voiceContextRefreshInterval, (_) {
          unawaited(refreshVoiceContext());
        });
      }
    }
  }

  Future<void> stop() async {
    _stopped = true;
    _voiceContextRefreshTimer?.cancel();
    _voiceContextRefreshTimer = null;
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
    _httpClient.close(force: true);
  }

  bool get _hasAnyChannelStatsFetcher =>
      _subscribedChannelDetailsFetcher != null ||
      _subscribedChannelsFetcher != null ||
      _subscriptionsFetcher != null ||
      _historyWithStatusFetcher != null ||
      _historyFetcher != null;

  bool get _isChannelTrackingActive =>
      _isVoiceVocabularyActive || _channelStats.storagePath != null;

  bool _shouldRefreshVoiceContext() =>
      _isChannelTrackingActive && _hasAnyChannelStatsFetcher;

  Future<void> refreshVoiceContext({bool refreshChannelFeeds = true}) {
    if (_stopped) return Future.value();
    final existing = _inFlightVoiceContextRefresh;
    if (existing != null) return existing;

    final future = _doRefreshVoiceContext(refreshChannelFeeds: refreshChannelFeeds).whenComplete(() {
      _inFlightVoiceContextRefresh = null;
    });
    _inFlightVoiceContextRefresh = future;
    return future;
  }

  Future<void> _doRefreshVoiceContext({required bool refreshChannelFeeds}) async {
    final sw = Stopwatch()..start();
    final isBackfill = !_channelStats.historyBackfillCompleted;
    final historyLimit = isBackfill ? _voiceHistoryBackfillLimit : _voiceHistoryIncrementalLimit;

    Future<List<ChannelSummary>> fetchSubscribed() async {
      final detailsFetcher = _subscribedChannelDetailsFetcher;
      if (detailsFetcher != null) {
        try {
          final channels = await detailsFetcher(limit: _voiceSubscribedChannelsLimit);
          if (channels.isNotEmpty) {
            return channels;
          }
          _log('[VOICE_CTX] Subscribed channel details returned empty; trying fallback');
        } catch (e) {
          _log('[VOICE_CTX] Subscribed channel details fetch failed ($e); trying fallback');
        }
      }
      final subChannelsFetcher = _subscribedChannelsFetcher;
      if (subChannelsFetcher != null) {
        try {
          final names = await subChannelsFetcher(limit: _voiceSubscribedChannelsLimit);
          if (names.isNotEmpty) {
            return names.map((name) => ChannelSummary(name: name, isSubscribed: true)).toList();
          }
          _log('[VOICE_CTX] Subscribed channels returned empty; trying subscriptions feed fallback');
        } catch (e) {
          _log('[VOICE_CTX] Subscribed channels fetch failed ($e); trying subscriptions feed fallback');
        }
      }
      final subsFetcher = _subscriptionsFetcher;
      if (subsFetcher != null) {
        try {
          final videos = await subsFetcher(limit: _voiceHistoryIncrementalLimit);
          return videos
              .map((v) => ChannelSummary(channelId: v.channelId, name: v.channel, isSubscribed: true))
              .toList();
        } catch (e) {
          _log('[VOICE_CTX] Subscriptions feed fallback failed ($e)');
        }
      }
      return const [];
    }

    Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistory() async {
      final statusFetcher = _historyWithStatusFetcher;
      if (statusFetcher != null) {
        try {
          return await statusFetcher(limit: historyLimit);
        } catch (e) {
          _log('[VOICE_CTX] Watch history fetch failed ($e)');
          return (videos: const <RecommendedVideo>[], isPartial: true);
        }
      }
      final historyFetcher = _historyFetcher;
      if (historyFetcher == null) {
        return (videos: const <RecommendedVideo>[], isPartial: false);
      }
      try {
        return (videos: await historyFetcher(limit: historyLimit), isPartial: false);
      } catch (e) {
        _log('[VOICE_CTX] Watch history fetch failed ($e)');
        return (videos: const <RecommendedVideo>[], isPartial: true);
      }
    }

    final results = await Future.wait([fetchSubscribed(), fetchHistory()]);
    if (_stopped) return;

    final subscribed = results[0] as List<ChannelSummary>;
    final historyResult = results[1] as ({List<RecommendedVideo> videos, bool isPartial});
    final history = historyResult.videos;
    var changed = false;
    if (subscribed.isNotEmpty) {
      _channelStats.recordSubscribedChannels(subscribed);
      changed = true;
    }
    if (history.isNotEmpty) {
      _channelStats.recordWatchHistory(
        history,
        markBackfillCompleted: isBackfill && !historyResult.isPartial,
      );
      changed = true;
    }
    if (changed) {
      _rebuildVoiceVocabulary();
      _channelStats.save();
    }
    _log(
      '[VOICE_CTX] Refreshed channels: ${_channelStats.length} tracked, '
      '${_voiceVocabulary.length} in voice vocab '
      '(backfill=$isBackfill, partial=${historyResult.isPartial}, historyFetched=${history.length}) '
      'in ${sw.elapsedMilliseconds}ms',
    );
    if (refreshChannelFeeds) {
      try {
        await _refreshChannelNewVideos();
      } catch (e) {
        _log('[CHANNEL_FEED] Refresh failed: $e');
      }
    }
  }

  Future<void> _refreshChannelNewVideos({bool forceRefresh = false}) {
    final checker = _channelFeedChecker;
    if (_stopped || checker == null) return Future.value();
    final existing = _inFlightChannelFeedRefresh;
    if (existing != null) return existing;

    final future = _doRefreshChannelNewVideos(checker, forceRefresh: forceRefresh).whenComplete(() {
      _inFlightChannelFeedRefresh = null;
    });
    _inFlightChannelFeedRefresh = future;
    return future;
  }

  Future<void> _doRefreshChannelNewVideos(
    ChannelFeedChecker checker, {
    required bool forceRefresh,
  }) async {
    final sw = Stopwatch()..start();
    final eligibleIds = _channelStats
        .orderedChannels(
          limit: _voiceSubscribedChannelsLimit,
          prioritizeNew: true,
          excludeHidden: true,
        )
        .where(
          (c) =>
              (c.isPinned || c.watchCount >= 2 || c.isSubscribed) &&
              ChannelFeedChecker.isValidChannelId(c.channelId),
        )
        .take(_channelFeedCheckLimit)
        .map((c) => c.channelId)
        .toList();

    if (eligibleIds.isEmpty) {
      return;
    }

    final feeds = await checker.fetchLatestUploads(eligibleIds, forceRefresh: forceRefresh);
    if (_stopped) return;
    for (final entry in feeds.entries) {
      _channelStats.recordRecentUploads(entry.key, entry.value);
    }
    _log(
      '[CHANNEL_FEED] Checked ${eligibleIds.length} channels, '
      'updated ${feeds.length} feeds (force=$forceRefresh) in ${sw.elapsedMilliseconds}ms',
    );
  }

  bool get _isVoiceVocabularyActive {
    final transcriber = _voiceTranscriber;
    return transcriber is VocabularyAwareVoiceTranscriber && transcriber.isConfigured;
  }

  void _recordPassiveChannels(
    Iterable<({String channelId, String name, String avatarUrl})> channels,
  ) {
    if (!_isChannelTrackingActive) return;
    _channelStats.recordPassiveChannels(channels);
    _rebuildVoiceVocabulary();
  }

  void _rebuildVoiceVocabulary() {
    if (_channelStats.isEmpty) {
      _voiceVocabulary = const [];
      return;
    }
    final rankedNames = _channelStats
        .orderedChannels(limit: _voiceVocabularyMaxTerms)
        .map((c) => c.name);
    _voiceVocabulary = List.unmodifiable(
      GeminiVoiceTranscriber.sanitizeCustomVocabulary(
        rankedNames,
        maxTerms: _voiceVocabularyMaxTerms,
      ),
    );
  }

  void _invalidateRecommendationsCache() {
    _browseCacheEpoch++;
    _recommendationsEpoch++;
    _inFlightRecommendations.clear();
    _recommendationsCache.clear();
    _relatedCache.clear();
    _historyCache.clear();
    _inFlightHistory.clear();
    _playlistVideosCache.clear();
    _inFlightPlaylistVideos.clear();
  }

  Map<String, dynamic> _discoveryPayload() => {
        'service': 'myou-stream-proxy',
        'hostname': Platform.localHostname,
        'http_port': boundHttpPort,
        'platform': Platform.operatingSystem,
        'has_updates': _updateCatalog.hasAnyApk(),
        'voice_transcribe': _voiceTranscriber?.isConfigured ?? false,
        'voice_vocabulary_count': _voiceVocabulary.length,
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
          inFlight: _inFlightSubscriptions,
          epochs: _subscriptionsEpoch,
          trackGlobalInvalidation: false,
        );
      } else if (path == '/api/history') {
        await _handleVideoBrowseFeed(
          req,
          label: 'HISTORY',
          fetcher: _historyFetcher,
          cache: _historyCache,
          inFlight: _inFlightHistory,
          epochs: _historyEpoch,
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
        await _handleStream(req, videoId, itag);
      } else if (path.startsWith('/hls/')) {
        await _handleHlsPlaylist(req, path);
      } else if (path == '/hls_proxy') {
        await _handleHlsProxy(req);
      } else {
        await _sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
      }
    } catch (e, stack) {
      _log('[ERROR] ${req.method} $path: $e');
      print('[MYOU_SERVER] Error handling ${req.method} $path: $e\n$stack');
      try {
        await _sendJson(req, HttpStatus.internalServerError, {'error': e.toString()});
      } catch (_) {}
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

    if (forceRefresh) {
      _recommendationsCache.remove(limit);
      _inFlightRecommendations.remove(limit);
      _recommendationsEpoch++;
    } else {
      final cached = _recommendationsCache[limit];
      if (cached != null && !cached.isExpired) {
        await _sendJson(req, HttpStatus.ok, {
          'videos': cached.value.map((v) => v.toJson()).toList(),
          'fetchedAt': cached.createdAt.toUtc().toIso8601String(),
          'cached': true,
        });
        return;
      }
    }

    var isCreator = false;
    late final Future<List<RecommendedVideo>> future;
    future = _inFlightRecommendations.putIfAbsent(limit, () {
      isCreator = true;
      return _fetchRecommendationsWithWatchProgress(limit: limit).whenComplete(() {
        if (identical(_inFlightRecommendations[limit], future)) {
          _inFlightRecommendations.remove(limit);
        }
      });
    });
    final expectedEpoch = _recommendationsEpoch;

    final videos = await future;
    final entry = _CachedEntry(videos, _recommendationsTtl);
    if (isCreator && _recommendationsEpoch == expectedEpoch) {
      _recommendationsCache[limit] = entry;
    }
    _recordPassiveChannels(
      videos.map((v) => (channelId: v.channelId, name: v.channel, avatarUrl: '')),
    );
    _log('[RECS] Fetched ${videos.length} recommendations (limit=$limit, refresh=$forceRefresh)');

    await _sendJson(req, HttpStatus.ok, {
      'videos': videos.map((v) => v.toJson()).toList(),
      'fetchedAt': entry.createdAt.toUtc().toIso8601String(),
      'cached': false,
    });
  }

  Future<({_CachedEntry<V> entry, bool cached})?> _fetchWithEpochCache<K, V>({
    required HttpRequest req,
    required K cacheKey,
    required bool forceRefresh,
    required Map<K, _CachedEntry<V>> cache,
    required Map<K, Future<V>> inFlight,
    required Map<K, int> epochs,
    required Future<V> Function() fetch,
    required bool trackGlobalInvalidation,
    bool Function(V value)? shouldCache,
    int maxEntries = 32,
  }) async {
    if (forceRefresh) {
      cache.remove(cacheKey);
      inFlight.remove(cacheKey);
      epochs[cacheKey] = (epochs[cacheKey] ?? 0) + 1;
    } else {
      final existing = cache[cacheKey];
      if (existing != null && !existing.isExpired) {
        return (entry: existing, cached: true);
      }
    }

    var isCreator = false;
    late final Future<V> future;
    future = inFlight.putIfAbsent(cacheKey, () {
      isCreator = true;
      return fetch().whenComplete(() {
        if (identical(inFlight[cacheKey], future)) {
          inFlight.remove(cacheKey);
        }
      });
    });
    final expectedEpoch = epochs[cacheKey] ?? 0;
    final expectedGlobalEpoch = _browseCacheEpoch;

    final V value;
    try {
      value = await future;
    } on StateError catch (e) {
      await _sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
      return null;
    } on HttpException catch (e) {
      await _sendJson(req, HttpStatus.badGateway, {'error': e.message});
      return null;
    }

    final entry = _CachedEntry(value, _recommendationsTtl);
    final globalValid = !trackGlobalInvalidation || _browseCacheEpoch == expectedGlobalEpoch;
    final cacheable = shouldCache == null || shouldCache(value);
    if (cacheable && isCreator && (epochs[cacheKey] ?? 0) == expectedEpoch && globalValid) {
      if (cache.length >= maxEntries) {
        cache.removeWhere((_, v) => v.isExpired);
        if (cache.length >= maxEntries) {
          cache.remove(cache.keys.first);
        }
      }
      cache[cacheKey] = entry;
    }
    return (entry: entry, cached: false);
  }

  Future<void> _handleVideoBrowseFeed(
    HttpRequest req, {
    required String label,
    required RecommendationsFetcher? fetcher,
    required Map<int, _CachedEntry<List<RecommendedVideo>>> cache,
    required Map<int, Future<List<RecommendedVideo>>> inFlight,
    required Map<int, int> epochs,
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
      inFlight: inFlight,
      epochs: epochs,
      fetch: () => fetcher(limit: limit),
      trackGlobalInvalidation: trackGlobalInvalidation,
      shouldCache: (videos) => videos.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      _recordPassiveChannels(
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
    final limit = (parsedLimit != null && parsedLimit > 0 && parsedLimit <= _voiceSubscribedChannelsLimit)
        ? parsedLimit
        : 100;
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    if ((forceRefresh || _channelStats.isEmpty) && _hasAnyChannelStatsFetcher) {
      await refreshVoiceContext(refreshChannelFeeds: false);
    }
    if (_channelFeedChecker != null) {
      await _refreshChannelNewVideos(forceRefresh: forceRefresh);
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
      inFlight: _inFlightPlaylists,
      epochs: _playlistsEpoch,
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
      inFlight: _inFlightPlaylistVideos,
      epochs: _playlistVideosEpoch,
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

    if (forceRefresh) {
      _searchCache.remove(cacheKey);
      _inFlightSearch.remove(cacheKey);
    } else {
      final cached = _searchCache[cacheKey];
      if (cached != null && !cached.isExpired) {
        await _sendJson(req, HttpStatus.ok, {
          'query': query,
          'channels': cached.value.channels.map((c) => c.toJson()).toList(),
          'videos': cached.value.videos.map((v) => v.toJson()).toList(),
          'fetchedAt': cached.createdAt.toUtc().toIso8601String(),
          'cached': true,
        });
        return;
      }
    }

    var isCreator = false;
    late final Future<SearchResultsData> future;
    future = _inFlightSearch.putIfAbsent(cacheKey, () {
      isCreator = true;
      final Future<SearchResultsData> fetchFuture = searchRunner is RichSearchRunner
          ? searchRunner.searchAll(query, limit: limit)
          : searchRunner
              .searchVideos(query, limit: limit)
              .then((videos) => SearchResultsData(videos: videos));
      return fetchFuture.whenComplete(() {
        if (identical(_inFlightSearch[cacheKey], future)) {
          _inFlightSearch.remove(cacheKey);
        }
      });
    });
    final expectedEpoch = isCreator
        ? (_searchEpoch[cacheKey] = (_searchEpoch[cacheKey] ?? 0) + 1)
        : (_searchEpoch[cacheKey] ?? 0);

    final results = await future;
    final entry = _CachedEntry(results, _recommendationsTtl);
    // Avoid overwriting newer forceRefresh entries when an older in-flight search finishes late.
    if (isCreator && (_searchEpoch[cacheKey] ?? 0) == expectedEpoch) {
      if (_searchCache.length >= 32) {
        _searchCache.removeWhere((_, v) => v.isExpired);
        if (_searchCache.length >= 32) {
          _searchCache.remove(_searchCache.keys.first);
        }
      }
      _searchCache[cacheKey] = entry;
      _log(
        '[SEARCH] "$query" -> ${results.channels.length} channels, '
        '${results.videos.length} videos (limit=$limit, refresh=$forceRefresh)',
      );
    }

    await _sendJson(req, HttpStatus.ok, {
      'query': query,
      'channels': results.channels.map((c) => c.toJson()).toList(),
      'videos': results.videos.map((v) => v.toJson()).toList(),
      'fetchedAt': entry.createdAt.toUtc().toIso8601String(),
      'cached': false,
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

    if (forceRefresh) {
      _channelVideosCache.remove(cacheKey);
      _inFlightChannelVideos.remove(cacheKey);
    } else {
      final cached = _channelVideosCache[cacheKey];
      if (cached != null && !cached.isExpired) {
        await _sendJson(req, HttpStatus.ok, cached.value.toJson());
        return;
      }
    }

    final future = _inFlightChannelVideos.putIfAbsent(
      cacheKey,
      () => channelRunner.fetchChannelVideos(channelId, limit: limit).whenComplete(() {
        _inFlightChannelVideos.remove(cacheKey);
      }),
    );

    final data = await future;
    if (_channelVideosCache.length > 32) {
      _channelVideosCache.removeWhere((_, v) => v.isExpired);
    }
    _channelVideosCache[cacheKey] = _CachedEntry(data, _recommendationsTtl);
    _recordPassiveChannels([
      (channelId: data.channelId, name: data.channelName, avatarUrl: data.avatarUrl),
    ]);
    _log('[CHANNEL] $channelId -> ${data.videos.length} videos (limit=$limit, refresh=$forceRefresh)');
    await _sendJson(req, HttpStatus.ok, data.toJson());
  }

  void _invalidateSubscriptionsCache() {
    final keys = <int>{..._subscriptionsCache.keys, ..._inFlightSubscriptions.keys};
    for (final key in keys) {
      _subscriptionsEpoch[key] = (_subscriptionsEpoch[key] ?? 0) + 1;
    }
    _subscriptionsCache.clear();
    _inFlightSubscriptions.clear();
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
      _rebuildVoiceVocabulary();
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
      _evictVideoCache(videoId);
    }

    final manifest = await _getOrExtractManifest(videoId);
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

    if (forceRefresh) {
      _relatedCache.remove(cacheKey);
      _inFlightRelated.remove(cacheKey);
    } else {
      final cached = _relatedCache[cacheKey];
      if (cached != null && !cached.isExpired) {
        await _sendJson(req, HttpStatus.ok, {
          'videoId': videoId,
          'videos': cached.value.map((v) => v.toJson()).toList(),
          'fetchedAt': cached.createdAt.toUtc().toIso8601String(),
          'cached': true,
        });
        return;
      }
    }

    var isCreator = false;
    late final Future<List<RecommendedVideo>> future;
    future = _inFlightRelated.putIfAbsent(cacheKey, () {
      isCreator = true;
      return relatedRunner.fetchRelatedVideos(videoId, limit: limit).whenComplete(() {
        if (identical(_inFlightRelated[cacheKey], future)) {
          _inFlightRelated.remove(cacheKey);
        }
      });
    });
    final expectedEpoch = isCreator
        ? (_relatedEpoch[cacheKey] = (_relatedEpoch[cacheKey] ?? 0) + 1)
        : (_relatedEpoch[cacheKey] ?? 0);

    final videos = await future;
    final entry = _CachedEntry(videos, _relatedTtl);
    if (isCreator && (_relatedEpoch[cacheKey] ?? 0) == expectedEpoch) {
      if (_relatedCache.length >= _maxRelatedCacheEntries) {
        _relatedCache.removeWhere((_, v) => v.isExpired);
        if (_relatedCache.length >= _maxRelatedCacheEntries) {
          final oldestKey = _relatedCache.keys.first;
          _relatedCache.remove(oldestKey);
          _relatedEpoch.remove(oldestKey);
        }
      }
      _relatedCache[cacheKey] = entry;
      _log('[RELATED] $videoId -> ${videos.length} videos (limit=$limit, refresh=$forceRefresh)');
    }

    await _sendJson(req, HttpStatus.ok, {
      'videoId': videoId,
      'videos': videos.map((v) => v.toJson()).toList(),
      'fetchedAt': entry.createdAt.toUtc().toIso8601String(),
      'cached': false,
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
    _recommendationsEpoch++;
    _inFlightRecommendations.clear();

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
          _recommendationsCache[entry.key] = _CachedEntry(filtered, remainingTtl);
        }
      }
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

  void _evictVideoCache(String videoId) {
    _manifestCache.remove(videoId);
    _streamUrlCache.removeWhere((k, _) => k.startsWith('$videoId:'));
    _streamContentLengthCache.removeWhere((k, _) => k.startsWith('$videoId:'));
  }

  Future<Map<String, dynamic>> _getOrExtractManifest(String videoId) async {
    final cached = _manifestCache[videoId];
    if (cached != null && !cached.isExpired) {
      return cached.value;
    }

    final future = _inFlightManifests.putIfAbsent(
      videoId,
      () => runner.extractVideoManifest(videoId).whenComplete(() {
        _inFlightManifests.remove(videoId);
      }),
    );

    final data = await future;
    final isLive = data['is_live'] == true || data['live_status'] == 'is_live';
    final ttl = isLive ? _liveManifestTtl : _manifestTtl;
    _manifestCache[videoId] = _CachedEntry(data, ttl);
    _cacheManifestFormats(videoId, data, ttl);
    return data;
  }

  void _cacheManifestFormats(String videoId, Map<String, dynamic> manifest, Duration ttl) {
    final rawFormats = (manifest['formats'] as List<dynamic>?) ?? const [];
    for (final f in rawFormats.whereType<Map<String, dynamic>>()) {
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (fId.isNotEmpty && url.isNotEmpty) {
        final key = '$videoId:$fId';
        _streamUrlCache[key] = _CachedEntry(url, ttl);
        final length = (f['filesize'] as num?)?.toInt() ??
            int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '') ??
            (f['filesize_approx'] as num?)?.toInt();
        if (length != null && length > 0) {
          _streamContentLengthCache[key] = length;
        }
      }
    }
  }

  Future<_CachedEntry<String>?> _resolveFormatEntry(String videoId, String itag) async {
    final cacheKey = '$videoId:$itag';
    final cached = _streamUrlCache[cacheKey];
    if (cached != null && !cached.isExpired) {
      return cached;
    }
    await _getOrExtractManifest(videoId);
    return _streamUrlCache[cacheKey];
  }

  static final RegExp _byteRangeRegex = RegExp(r'^bytes=(\d+)-(\d*)$');
  static final RegExp _contentRangeRegex = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$');

  static ({int start, int? end})? _parseByteRange(String? header) {
    if (header == null) return null;
    final match = _byteRangeRegex.firstMatch(header.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    if (start == null || start < 0) return null;
    final endGroup = match.group(2)!;
    if (endGroup.isEmpty) return (start: start, end: null);
    final end = int.tryParse(endGroup);
    if (end == null || end < start) return null;
    return (start: start, end: end);
  }

  static ({int start, int end, int total})? _parseContentRange(String? header) {
    if (header == null) return null;
    final match = _contentRangeRegex.firstMatch(header.trim());
    if (match == null) return null;
    final start = int.tryParse(match.group(1)!);
    final end = int.tryParse(match.group(2)!);
    final total = int.tryParse(match.group(3)!);
    if (start == null || end == null || total == null || start < 0 || end < start || total <= end) {
      return null;
    }
    return (start: start, end: end, total: total);
  }

  Future<HttpClientResponse> _openUpstream(
    String method,
    String url, {
    String? rangeHeader,
  }) async {
    HttpClientRequest? activeReq;
    var timedOut = false;
    final openFuture = () async {
      final req = await _httpClient.openUrl(method, Uri.parse(url));
      activeReq = req;
      if (timedOut) {
        req.abort();
        throw TimeoutException('Upstream connect timed out', upstreamConnectTimeout);
      }
      if (rangeHeader != null && rangeHeader.isNotEmpty) {
        req.headers.set('Range', rangeHeader);
      }
      req.headers.set('User-Agent', _desktopUserAgent);
      req.headers.set('Referer', 'https://www.youtube.com/');
      final resp = await req.close();
      if (timedOut) {
        unawaited(_drainQuietly(resp));
        throw TimeoutException('Upstream connect timed out', upstreamConnectTimeout);
      }
      return resp;
    }();
    return openFuture.timeout(
      upstreamConnectTimeout,
      onTimeout: () {
        timedOut = true;
        final err = TimeoutException('Upstream connect timed out', upstreamConnectTimeout);
        activeReq?.abort(err);
        throw err;
      },
    );
  }

  Future<void> _drainQuietly(HttpClientResponse resp) async {
    try {
      await resp.drain<void>();
    } catch (_) {}
  }

  Future<void> _pipeUpstreamResponse(
    HttpRequest req,
    HttpClientResponse upstreamResp, {
    bool sendBody = true,
  }) async {
    req.response.statusCode = upstreamResp.statusCode;
    for (final h in ['content-range', 'content-length', 'content-type', 'accept-ranges']) {
      final val = upstreamResp.headers.value(h);
      if (val != null && val.isNotEmpty) {
        req.response.headers.set(h, val);
      }
    }
    if (sendBody && req.method != 'HEAD') {
      try {
        await req.response.addStream(upstreamResp);
      } catch (_) {
        // Client closed connection mid-stream (e.g. seek or navigation).
      }
    } else {
      await _drainQuietly(upstreamResp);
    }
    try {
      await req.response.close();
    } catch (_) {}
  }

  Future<HttpClientResponse> _retryFresh403({
    required HttpClientResponse initialResp,
    required String method,
    required String url,
    required String? rangeHeader,
    required String videoId,
    required String itag,
    required String phase,
  }) async {
    var resp = initialResp;
    for (int attempt = 0; attempt < _transientMaxRetries; attempt++) {
      if (resp.statusCode != HttpStatus.forbidden) break;
      await _drainQuietly(resp);
      _log(
        '[STREAM] Transient 403 backoff ($phase) for $videoId:$itag '
        '(attempt ${attempt + 1}/$_transientMaxRetries, delay=${transientRetryDelay.inMilliseconds}ms)',
      );
      await Future.delayed(transientRetryDelay);
      resp = await _openUpstream(method, url, rangeHeader: rangeHeader);
      if (resp.statusCode != HttpStatus.forbidden) {
        _log(
          '[STREAM] Transient 403 recovered ($phase) for $videoId:$itag '
          '-> HTTP ${resp.statusCode} (attempt ${attempt + 1}/$_transientMaxRetries)',
        );
        break;
      }
    }
    return resp;
  }

  Future<({_CachedEntry<String>? entry, HttpClientResponse? resp})> _openStreamUpstreamWithRecovery({
    required String method,
    required String videoId,
    required String itag,
    required _CachedEntry<String> entry,
    required String? rangeHeader,
    bool logInitial = false,
  }) async {
    var activeEntry = entry;
    var upstreamResp = await _openUpstream(method, activeEntry.value, rangeHeader: rangeHeader);
    if (logInitial) {
      _log('[STREAM] $videoId:$itag ($method range=${rangeHeader ?? "none"}) -> HTTP ${upstreamResp.statusCode}');
    }

    // Transient 403 backoff on freshly extracted URLs.
    if (upstreamResp.statusCode == HttpStatus.forbidden &&
        DateTime.now().difference(activeEntry.createdAt) < _freshStreamWindow) {
      upstreamResp = await _retryFresh403(
        initialResp: upstreamResp,
        method: method,
        url: activeEntry.value,
        rangeHeader: rangeHeader,
        videoId: videoId,
        itag: itag,
        phase: 'fresh',
      );
    }

    // Persistent 403/410 self-healing: evict cache (if not already refreshed by another request), re-extract, retry with backoff.
    if (upstreamResp.statusCode == HttpStatus.forbidden ||
        upstreamResp.statusCode == HttpStatus.gone) {
      _log('[STREAM] Upstream ${upstreamResp.statusCode} for $videoId:$itag -> refreshing manifest');
      await _drainQuietly(upstreamResp);
      final currentCached = _streamUrlCache['$videoId:$itag'];
      if (currentCached != null && currentCached.value == activeEntry.value) {
        _evictVideoCache(videoId);
      }
      final refreshed = await _resolveFormatEntry(videoId, itag);
      if (refreshed == null || refreshed.value.isEmpty) {
        return (entry: null, resp: null);
      }
      activeEntry = refreshed;
      upstreamResp = await _openUpstream(method, activeEntry.value, rangeHeader: rangeHeader);
      _log('[STREAM] Retry after refresh for $videoId:$itag -> HTTP ${upstreamResp.statusCode}');
      if (upstreamResp.statusCode == HttpStatus.forbidden) {
        upstreamResp = await _retryFresh403(
          initialResp: upstreamResp,
          method: method,
          url: activeEntry.value,
          rangeHeader: rangeHeader,
          videoId: videoId,
          itag: itag,
          phase: 'post-refresh',
        );
      }
    }

    return (entry: activeEntry, resp: upstreamResp);
  }

  int _chunkEndFor(int start, int finalEnd) => math.min(finalEnd, start + streamChunkBytes - 1);

  Future<void> _streamByteChunks({
    required HttpRequest req,
    required String videoId,
    required String itag,
    required _CachedEntry<String> initialEntry,
    required HttpClientResponse initialResp,
    required int statusCode,
    required int start,
    required int finalEnd,
    required int initialChunkEnd,
    required int? totalLength,
    required bool allowRangeResume,
  }) async {
    req.response.bufferOutput = false;
    req.response.statusCode = statusCode;
    final contentType = initialResp.headers.value('content-type');
    if (contentType != null && contentType.isNotEmpty) {
      req.response.headers.set('content-type', contentType);
    }
    final acceptRanges = initialResp.headers.value('accept-ranges');
    if (statusCode == HttpStatus.partialContent && totalLength != null) {
      req.response.headers.set('content-range', 'bytes $start-$finalEnd/$totalLength');
      req.response.headers.set('accept-ranges', 'bytes');
    } else if (acceptRanges != null && acceptRanges.isNotEmpty) {
      req.response.headers.set('accept-ranges', acceptRanges);
    }
    req.response.contentLength = finalEnd - start + 1;

    var clientClosed = false;
    unawaited(
      req.response.done.then(
        (_) => clientClosed = true,
        onError: (_) => clientClosed = true,
      ),
    );

    var entry = initialEntry;
    var activeResp = initialResp;
    var cursor = start;
    var currentChunkEnd = initialChunkEnd;
    var chunkRetries = 0;

    while (cursor <= finalEnd && !clientClosed) {
      final iter = StreamIterator<List<int>>(activeResp);
      var readFailed = false;
      try {
        while (cursor <= finalEnd && !clientClosed) {
          final hasNext = await iter.moveNext().timeout(upstreamReadTimeout);
          if (!hasNext) break;
          final rawChunk = iter.current;
          if (rawChunk.isEmpty) continue;
          final remaining = finalEnd - cursor + 1;
          final slice = rawChunk.length > remaining ? rawChunk.sublist(0, remaining) : rawChunk;
          try {
            req.response.add(slice);
            // Flush before arming the next upstreamReadTimeout so client backpressure pauses cleanly.
            await req.response.flush();
          } catch (_) {
            clientClosed = true;
            break;
          }
          cursor += slice.length;
        }
      } catch (e) {
        readFailed = true;
        _log('[STREAM] Chunk stall/error for $videoId:$itag at byte=$cursor: $e');
      } finally {
        try {
          await iter.cancel();
        } catch (_) {}
      }

      if (clientClosed || cursor > finalEnd) break;
      if (!allowRangeResume) break;

      final isRecovery = readFailed || cursor <= currentChunkEnd;
      if (isRecovery) {
        if (chunkRetries >= maxStreamChunkRetries) {
          _log('[STREAM] Giving up on $videoId:$itag at byte=$cursor after $maxStreamChunkRetries retries');
          break;
        }
        chunkRetries++;
        _log(
          '[STREAM] Recovering $videoId:$itag at byte=$cursor '
          '(retry $chunkRetries/$maxStreamChunkRetries)',
        );
      } else {
        chunkRetries = 0;
      }

      var openedNext = false;
      while (!openedNext && !clientClosed) {
        final nextEnd = _chunkEndFor(cursor, finalEnd);
        final nextRange = 'bytes=$cursor-$nextEnd';
        try {
          final opened = await _openStreamUpstreamWithRecovery(
            method: 'GET',
            videoId: videoId,
            itag: itag,
            entry: entry,
            rangeHeader: nextRange,
          );
          final nextResp = opened.resp;
          final nextEntry = opened.entry;
          if (nextEntry == null || nextResp == null) {
            _log('[STREAM] Format $videoId:$itag unavailable while resuming byte=$cursor');
            break;
          }
          if (nextResp.statusCode == HttpStatus.forbidden ||
              nextResp.statusCode == HttpStatus.gone) {
            await _drainQuietly(nextResp);
            _log(
              '[STREAM] Persistent HTTP ${nextResp.statusCode} for $videoId:$itag '
              '($nextRange) after refresh; aborting chunk recovery',
            );
            break;
          }
          if (nextResp.statusCode != HttpStatus.partialContent) {
            await _drainQuietly(nextResp);
            throw HttpException('unexpected HTTP ${nextResp.statusCode} for $nextRange');
          }
          final cr = _parseContentRange(nextResp.headers.value('content-range'));
          if (cr == null ||
              cr.start != cursor ||
              (totalLength != null && cr.total != totalLength)) {
            await _drainQuietly(nextResp);
            throw HttpException('invalid content-range ${nextResp.headers.value('content-range')} for $nextRange');
          }
          entry = nextEntry;
          activeResp = nextResp;
          currentChunkEnd = math.min(cr.end, finalEnd);
          openedNext = true;
        } catch (e) {
          if (chunkRetries >= maxStreamChunkRetries) {
            _log(
              '[STREAM] Giving up opening next chunk for $videoId:$itag ($nextRange) '
              'after $maxStreamChunkRetries retries: $e',
            );
            break;
          }
          chunkRetries++;
          _log(
            '[STREAM] Next chunk open failed for $videoId:$itag ($nextRange, '
            'retry $chunkRetries/$maxStreamChunkRetries): $e',
          );
        }
      }

      if (!openedNext) break;
    }

    try {
      await req.response.close();
    } catch (_) {}
  }

  Future<void> _handleStream(HttpRequest req, String videoId, String itag) async {
    if (!_videoIdRegex.hasMatch(videoId) || itag.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId or missing itag'});
      return;
    }

    final initialEntry = await _resolveFormatEntry(videoId, itag);
    if (initialEntry == null || initialEntry.value.isEmpty) {
      await _sendJson(req, HttpStatus.notFound, {'error': 'format $itag not found'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamMethod = req.method == 'HEAD' ? 'HEAD' : 'GET';
    final parsedRange = upstreamMethod == 'GET' ? _parseByteRange(rangeHeader) : null;
    final knownTotal = _streamContentLengthCache['$videoId:$itag'];

    String? initialRangeHeader = rangeHeader;
    if (parsedRange != null && (knownTotal == null || parsedRange.start < knownTotal)) {
      final int cappedEnd;
      if (parsedRange.end != null) {
        final reqEnd = knownTotal != null ? math.min(parsedRange.end!, knownTotal - 1) : parsedRange.end!;
        cappedEnd = _chunkEndFor(parsedRange.start, reqEnd);
      } else {
        cappedEnd = knownTotal != null
            ? _chunkEndFor(parsedRange.start, knownTotal - 1)
            : parsedRange.start + streamChunkBytes - 1;
      }
      initialRangeHeader = 'bytes=${parsedRange.start}-$cappedEnd';
    }

    final opened = await _openStreamUpstreamWithRecovery(
      method: upstreamMethod,
      videoId: videoId,
      itag: itag,
      entry: initialEntry,
      rangeHeader: initialRangeHeader,
      logInitial: true,
    );
    final entry = opened.entry;
    final upstreamResp = opened.resp;
    if (entry == null || upstreamResp == null) {
      await _sendJson(req, HttpStatus.badGateway, {
        'error': 'format $itag unavailable after cache refresh',
      });
      return;
    }

    if (upstreamMethod == 'GET' && parsedRange != null && upstreamResp.statusCode == HttpStatus.partialContent) {
      final cr = _parseContentRange(upstreamResp.headers.value('content-range'));
      if (cr != null && cr.start == parsedRange.start) {
        _streamContentLengthCache['$videoId:$itag'] = cr.total;
        final finalEnd = parsedRange.end != null
            ? math.min(parsedRange.end!, cr.total - 1)
            : cr.total - 1;
        await _streamByteChunks(
          req: req,
          videoId: videoId,
          itag: itag,
          initialEntry: entry,
          initialResp: upstreamResp,
          statusCode: HttpStatus.partialContent,
          start: parsedRange.start,
          finalEnd: finalEnd,
          initialChunkEnd: math.min(cr.end, finalEnd),
          totalLength: cr.total,
          allowRangeResume: true,
        );
        return;
      }
    }

    if (upstreamMethod == 'GET' && rangeHeader == null && upstreamResp.statusCode == HttpStatus.ok) {
      final contentLength = upstreamResp.headers.contentLength;
      final acceptRanges = (upstreamResp.headers.value('accept-ranges') ?? '').toLowerCase();
      if (contentLength > 0 && acceptRanges == 'bytes') {
        _streamContentLengthCache['$videoId:$itag'] = contentLength;
        await _streamByteChunks(
          req: req,
          videoId: videoId,
          itag: itag,
          initialEntry: entry,
          initialResp: upstreamResp,
          statusCode: HttpStatus.ok,
          start: 0,
          finalEnd: contentLength - 1,
          initialChunkEnd: contentLength - 1,
          totalLength: contentLength,
          allowRangeResume: true,
        );
        return;
      }
    }

    await _pipeUpstreamResponse(req, upstreamResp);
  }

  Future<void> _handleHlsPlaylist(HttpRequest req, String path) async {
    final parts = path.substring('/hls/'.length).split('/');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid /hls/ path'});
      return;
    }
    final videoId = parts[0].trim();
    if (!_videoIdRegex.hasMatch(videoId)) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }
    final itag = parts[1].replaceAll(RegExp(r'\.m3u8$'), '').trim();
    var entry = await _resolveFormatEntry(videoId, itag);
    if (entry == null || entry.value.isEmpty) {
      await _sendJson(req, HttpStatus.notFound, {'error': 'HLS format $itag not found'});
      return;
    }

    var upstreamResp = await _openUpstream('GET', entry.value);
    _log('[HLS] $videoId:$itag playlist -> HTTP ${upstreamResp.statusCode}');
    if (upstreamResp.statusCode == HttpStatus.forbidden ||
        upstreamResp.statusCode == HttpStatus.gone) {
      _log('[HLS] Upstream ${upstreamResp.statusCode} for $videoId:$itag -> refreshing manifest');
      await _drainQuietly(upstreamResp);
      _evictVideoCache(videoId);
      entry = await _resolveFormatEntry(videoId, itag);
      if (entry == null || entry.value.isEmpty) {
        await _sendJson(req, HttpStatus.badGateway, {'error': 'HLS format unavailable'});
        return;
      }
      upstreamResp = await _openUpstream('GET', entry.value);
      _log('[HLS] Retry playlist $videoId:$itag -> HTTP ${upstreamResp.statusCode}');
    }

    if (upstreamResp.statusCode != HttpStatus.ok) {
      _log('[HLS] Non-200 playlist response ${upstreamResp.statusCode} for $videoId:$itag');
      await _pipeUpstreamResponse(req, upstreamResp);
      return;
    }

    final playlistText = await utf8.decodeStream(upstreamResp);
    final baseUpstreamUri = Uri.parse(entry.value);
    final baseUrl = _baseUrlFor(req);
    final rewritten = _rewriteHlsPlaylist(playlistText, baseUpstreamUri, baseUrl);

    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
    req.response.write(rewritten);
    await req.response.close();
  }

  String _rewriteHlsPlaylist(String playlist, Uri upstreamBaseUri, String proxyBaseUrl) {
    final out = StringBuffer();
    final uriAttrRegex = RegExp(r'URI="([^"]+)"');

    for (final rawLine in const LineSplitter().convert(playlist)) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        out.writeln();
        continue;
      }
      if (line.startsWith('#')) {
        final replaced = rawLine.replaceAllMapped(uriAttrRegex, (match) {
          final target = upstreamBaseUri.resolve(match.group(1)!).toString();
          final encoded = base64Url.encode(utf8.encode(target));
          return 'URI="$proxyBaseUrl/hls_proxy?u=$encoded"';
        });
        out.writeln(replaced);
        continue;
      }
      final target = upstreamBaseUri.resolve(line).toString();
      final encoded = base64Url.encode(utf8.encode(target));
      out.writeln('$proxyBaseUrl/hls_proxy?u=$encoded');
    }

    return out.toString();
  }

  bool _isAllowedUpstreamHost(String host) {
    final lower = host.toLowerCase();
    if (extraAllowedUpstreamHosts.contains(lower)) return true;
    return lower == 'youtube.com' ||
        lower.endsWith('.youtube.com') ||
        lower == 'googlevideo.com' ||
        lower.endsWith('.googlevideo.com') ||
        lower == 'ytimg.com' ||
        lower.endsWith('.ytimg.com');
  }

  Future<void> _handleHlsProxy(HttpRequest req) async {
    final encoded = req.uri.queryParameters['u'] ?? '';
    if (encoded.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'missing u parameter'});
      return;
    }

    final Uri targetUri;
    try {
      final decodedUrl = utf8.decode(base64Url.decode(encoded));
      targetUri = Uri.parse(decodedUrl);
      if ((targetUri.scheme != 'http' && targetUri.scheme != 'https') ||
          targetUri.host.isEmpty) {
        await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid target URL'});
        return;
      }
    } catch (_) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'malformed u parameter'});
      return;
    }

    if (!_isAllowedUpstreamHost(targetUri.host)) {
      _log('[HLS_PROXY] Blocked disallowed host ${targetUri.host}');
      await _sendJson(req, HttpStatus.forbidden, {'error': 'disallowed upstream host'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamResp = await _openUpstream('GET', targetUri.toString(), rangeHeader: rangeHeader);
    if (upstreamResp.statusCode >= 400) {
      _log('[HLS_PROXY] ${targetUri.host} -> HTTP ${upstreamResp.statusCode}');
    }
    final contentType = (upstreamResp.headers.value('content-type') ?? '').toLowerCase();
    if (upstreamResp.statusCode == HttpStatus.ok &&
        (contentType.contains('mpegurl') || targetUri.path.endsWith('.m3u8'))) {
      final nestedPlaylist = await utf8.decodeStream(upstreamResp);
      final rewritten = _rewriteHlsPlaylist(nestedPlaylist, targetUri, _baseUrlFor(req));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
      req.response.write(rewritten);
      await req.response.close();
      return;
    }

    await _pipeUpstreamResponse(req, upstreamResp);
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
    final vocabulary = _voiceVocabulary;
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
      } catch (_) {}
    }
    try {
      await req.response.close();
    } catch (_) {}
  }
}
