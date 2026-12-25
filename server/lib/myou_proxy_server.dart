import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'channel_feed_checker.dart';
import 'channel_stats_store.dart';
import 'http_client_utils.dart';
import 'innertube_auth.dart';
import 'innertube_client.dart';
import 'log_uploader.dart';
import 'myou_server_config.dart';
import 'routes/browse_routes.dart';
import 'routes/channel_routes.dart';
import 'routes/ops_routes.dart';
import 'routes/server_route_context.dart';
import 'routes/video_routes.dart';
import 'stream_proxy_handler.dart';
import 'subtitle_service.dart';
import 'update_catalog.dart';
import 'voice_context_coordinator.dart';
import 'voice_transcriber.dart';
import 'watch_progress_reporter.dart';
import 'ytdlp_runner.dart';

export 'myou_server_config.dart';

/// Runs every cleanup callback even if an earlier one throws, rethrowing the first error.
void runCleanupCallbacks(
  Iterable<void Function()> callbacks, {
  void Function(Object error, StackTrace stackTrace)? onError,
}) {
  Object? firstError;
  StackTrace? firstStackTrace;
  for (final callback in callbacks) {
    try {
      callback();
    } catch (e, st) {
      onError?.call(e, st);
      firstError ??= e;
      firstStackTrace ??= st;
    }
  }
  if (firstError != null) {
    Error.throwWithStackTrace(firstError, firstStackTrace!);
  }
}

class MyouProxyServer {
  final MyouServerConfig config;
  late final YtDlpRunner runner;
  final LogUploader _logUploader;
  final VoiceTranscriber? _voiceTranscriber;
  final UpdateCatalog _updateCatalog;
  final ServerCaches _caches = ServerCaches();
  final List<String> _logs = [];
  final List<void Function()> _closers = [];

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;

  late final ChannelStatsStore _channelStats;
  late final VoiceContextCoordinator _voiceContext;
  late final StreamProxyHandler _streamProxy;
  late final SubtitleService _subtitleService;
  late final ServerRouteContext _routeCtx;
  late final BrowseRoutes _browseRoutes;
  late final ChannelRoutes _channelRoutes;
  late final VideoRoutes _videoRoutes;
  late final OpsRoutes _opsRoutes;
  late final Map<String, Future<void> Function(HttpRequest)> _exactRoutes;

  int get boundHttpPort => _httpServer?.port ?? config.httpPort;
  int get boundUdpPort => _udpSocket?.port ?? config.udpPort;

  static final RegExp _controlCharsRegex = RegExp(r'[\x00-\x1f\x7f]');

  void _log(String msg) {
    final now = DateTime.now().toIso8601String().substring(11, 23);
    final sanitized = msg.replaceAll(_controlCharsRegex, ' ');
    final entry = '[$now] $sanitized';
    _logs.add(entry);
    if (_logs.length > 200) _logs.removeAt(0);
    stdout.writeln(entry);
  }

  /// Builds a production server wired to [ProcessYtDlpRunner], [InnertubeClient],
  /// [ChannelFeedChecker], and [WatchProgressReporter].
  factory MyouProxyServer({
    MyouServerConfig config = const MyouServerConfig(),
    String browser = 'chrome',
    String? ytdlpPath,
    VoiceTranscriber? voiceTranscriber,
  }) =>
      MyouProxyServer._(
        config: config,
        deps: MyouServerDeps(voiceTranscriber: voiceTranscriber),
        defaultBrowser: browser,
        defaultYtdlpPath: ytdlpPath,
        enableLiveIntegrations: true,
      );

  /// Builds an isolated server with explicit test doubles and no live integrations.
  factory MyouProxyServer.forTesting({
    MyouServerConfig config = const MyouServerConfig(),
    MyouServerDeps deps = const MyouServerDeps(),
  }) =>
      MyouProxyServer._(
        config: config,
        deps: deps,
        enableLiveIntegrations: false,
      );

  MyouProxyServer._({
    this.config = const MyouServerConfig(),
    MyouServerDeps deps = const MyouServerDeps(),
    String defaultBrowser = 'chrome',
    String? defaultYtdlpPath,
    required bool enableLiveIntegrations,
  })  : _logUploader = deps.logUploader ?? DpasteLogUploader(),
        _voiceTranscriber = deps.voiceTranscriber,
        _updateCatalog = UpdateCatalog(
          binDirs: config.binDirs ?? UpdateCatalog.defaultBinDirs,
        ) {
    if (deps.logUploader == null) {
      _closers.add(_logUploader.close);
    }
    runner = deps.runner ??
        ProcessYtDlpRunner(
          browser: defaultBrowser,
          ytdlpPath: defaultYtdlpPath,
          logger: _log,
        );

    final channel =
        deps.channel ?? (runner is ChannelVideosRunner ? runner as ChannelVideosRunner : null);
    final search =
        deps.search ?? (runner is SearchVideosRunner ? runner as SearchVideosRunner : null);
    var related = deps.related;
    var videoLike = deps.videoLike;
    var videoFeedback = deps.videoFeedback;
    var channelSubscription = deps.channelSubscription;
    var browse = deps.browse;
    var feedChecker = deps.channelFeedChecker;
    var watchReporter = deps.watchProgressReporter;
    VoiceHistoryFetcher? voiceHistoryFetcher;
    VoiceSubscribedChannelDetailsFetcher? voiceSubscribedDetailsFetcher;
    ProcessYouTubeCookieProvider? cookieProvider;

    if (enableLiveIntegrations) {
      cookieProvider = ProcessYouTubeCookieProvider(
        browser: defaultBrowser,
        ytdlpPath: defaultYtdlpPath,
        logger: _log,
      );
      final innertube = InnertubeClient(
        cookieProvider: cookieProvider,
        logger: _log,
      );
      _closers.add(innertube.close);
      related ??= innertube;
      videoLike ??= innertube;
      videoFeedback ??= innertube;
      channelSubscription ??= innertube;
      browse = MyouBrowseFetchers(
        recommendations: browse.recommendations ?? innertube.browse.fetchRecommendations,
        subscriptions: browse.subscriptions ??
            ({required int limit}) => innertube.browse.fetchSubscriptions(limit: limit),
        subscribedChannels: browse.subscribedChannels ??
            ({required int limit}) => innertube.browse.fetchSubscribedChannels(limit: limit),
        subscribedChannelDetails: browse.subscribedChannelDetails,
        history:
            browse.history ?? ({required int limit}) => innertube.browse.fetchHistory(limit: limit),
        playlists: browse.playlists ??
            ({required int limit}) => innertube.browse.fetchPlaylists(limit: limit),
        playlistVideos: browse.playlistVideos ??
            (playlistId, {required int limit}) =>
                innertube.browse.fetchPlaylistVideos(playlistId, limit: limit),
      );
      if (deps.browse.history == null) {
        voiceHistoryFetcher =
            ({required int limit}) => innertube.browse.fetchHistoryWithStatus(limit: limit);
      }
      if (deps.browse.subscribedChannelDetails == null && deps.browse.subscribedChannels == null) {
        voiceSubscribedDetailsFetcher = ({required int limit}) =>
            innertube.browse.fetchSubscribedChannelDetailsWithStatus(limit: limit);
      }
    }
    voiceHistoryFetcher ??= deps.browse.history == null
        ? null
        : ({required int limit}) async =>
            (videos: await deps.browse.history!(limit: limit), isPartial: false);
    voiceSubscribedDetailsFetcher ??= deps.browse.subscribedChannelDetails;
    if (enableLiveIntegrations && deps.channelFeedChecker == null) {
      final owned = ChannelFeedChecker(logger: _log);
      _closers.add(owned.close);
      feedChecker = owned;
    }
    if (watchReporter != null) {
      watchReporter.setOnReportedIfUnset(_invalidateRecommendationsCache);
    } else if (enableLiveIntegrations) {
      final extractor = ProcessWatchSessionExtractor(
        browser: defaultBrowser,
        ytdlpPath: defaultYtdlpPath,
        logger: _log,
      );
      final owned = WatchProgressReporter(
        extractor: extractor,
        onReported: _invalidateRecommendationsCache,
        logger: _log,
      );
      _closers.add(owned.close);
      watchReporter = owned;
    }

    _channelStats = ChannelStatsStore(
      storagePath: config.channelStatsPath,
      logger: _log,
    );
    _voiceContext = VoiceContextCoordinator(
      channelStats: _channelStats,
      voiceTranscriber: _voiceTranscriber,
      refreshInterval: config.voiceContextRefreshInterval,
      log: _log,
      subscriptionsFetcher: browse.subscriptions,
      subscribedChannelsFetcher: browse.subscribedChannels,
      subscribedChannelDetailsFetcher: voiceSubscribedDetailsFetcher,
      historyFetcher: voiceHistoryFetcher,
      channelFeedChecker: feedChecker,
    );
    _routeCtx = ServerRouteContext(
      config: config,
      caches: _caches,
      log: _log,
      baseUrlFor: _baseUrlFor,
    );
    _streamProxy = StreamProxyHandler(
      runner: runner,
      config: config.stream,
      videoIdRegex: ServerRouteContext.videoIdRegex,
      log: _log,
      sendJson: _routeCtx.sendJson,
      baseUrlFor: _baseUrlFor,
    );
    _subtitleService = SubtitleService(cookieProvider: cookieProvider, log: _log);
    _closers.add(_subtitleService.close);
    _browseRoutes = BrowseRoutes(
      ctx: _routeCtx,
      runner: runner,
      browse: browse,
      searchRunner: search,
      voiceContext: _voiceContext,
    );
    _channelRoutes = ChannelRoutes(
      ctx: _routeCtx,
      channelStats: _channelStats,
      voiceContext: _voiceContext,
      channelFeedChecker: feedChecker,
      channelRunner: channel,
      subscriptionRunner: channelSubscription,
    );
    _videoRoutes = VideoRoutes(
      ctx: _routeCtx,
      streamProxy: _streamProxy,
      subtitleService: _subtitleService,
      channelStats: _channelStats,
      relatedRunner: related,
      likeRunner: videoLike,
      feedbackRunner: videoFeedback,
      watchProgressReporter: watchReporter,
    );
    _opsRoutes = OpsRoutes(
      ctx: _routeCtx,
      logUploader: _logUploader,
      voiceTranscriber: _voiceTranscriber,
      voiceContext: _voiceContext,
      updateCatalog: _updateCatalog,
    );

    _exactRoutes = {
      '/health': (req) async {
        if (!await _routeCtx.ensureGet(req, allowHead: true)) return;
        await _routeCtx.sendJson(req, HttpStatus.ok, {
          'status': 'ok',
          'version': '1.0.0',
          ..._discoveryPayload(),
        });
      },
      '/api/logs': (req) async {
        if (!await _routeCtx.ensureGet(req)) return;
        await _routeCtx.sendJson(req, HttpStatus.ok, {'logs': List<String>.from(_logs)});
      },
      '/api/logs/upload': _opsRoutes.handleLogUpload,
      '/api/recommendations': _browseRoutes.handleRecommendations,
      '/api/subscriptions': (req) => _browseRoutes.handleVideoBrowseFeed(
            req,
            label: 'SUBS',
            fetcher: browse.subscriptions,
            cache: _caches.subscriptions,
          ),
      '/api/history': (req) => _browseRoutes.handleVideoBrowseFeed(
            req,
            label: 'HISTORY',
            fetcher: browse.history,
            cache: _caches.history,
          ),
      '/api/channels': _channelRoutes.handleChannels,
      '/api/channels/hide': _channelRoutes.handleHideChannel,
      '/api/channels/order': _channelRoutes.handleChannelsOrder,
      '/api/playlists': _browseRoutes.handlePlaylists,
      '/api/search': _browseRoutes.handleSearch,
      '/api/transcribe': _opsRoutes.handleTranscribe,
      '/api/updates/latest': _opsRoutes.handleUpdatesLatest,
      '/hls_proxy': _streamProxy.hls.handleHlsProxy,
    };
  }

  Future<void> start() async {
    _channelStats.load();
    _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, config.httpPort);
    _httpServer!.listen(_handleHttpRequest);
    _log('[MYOU_SERVER] HTTP proxy listening on http://0.0.0.0:$boundHttpPort');

    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, config.udpPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen(
        _handleUdpPacket,
        onError: (Object error, StackTrace _) {
          _log('[MYOU_SERVER] UDP discovery socket error: $error');
        },
      );
      _log('[MYOU_SERVER] UDP discovery active on port $boundUdpPort');
    } catch (e) {
      _log('[MYOU_SERVER] Warning: failed to bind UDP discovery port ${config.udpPort}: $e');
    }

    _voiceContext.start();
  }

  Future<void> stop() async {
    Object? httpError;
    StackTrace? httpStack;
    try {
      await _httpServer?.close(force: true);
    } catch (e, st) {
      _log('[MYOU_SERVER] Error closing HTTP server: $e');
      httpError = e;
      httpStack = st;
    }
    Object? cleanupError;
    StackTrace? cleanupStack;
    try {
      runCleanupCallbacks(
        [
          _voiceContext.stop,
          () => _udpSocket?.close(),
          ..._closers,
          _streamProxy.close,
        ],
        onError: (e, _) => _log('[MYOU_SERVER] Error during shutdown cleanup: $e'),
      );
    } catch (e, st) {
      cleanupError = e;
      cleanupStack = st;
    }
    if (httpError != null) {
      Error.throwWithStackTrace(httpError, httpStack!);
    }
    if (cleanupError != null) {
      Error.throwWithStackTrace(cleanupError, cleanupStack!);
    }
  }

  Future<void> refreshVoiceContext({bool refreshChannelFeeds = true}) =>
      _voiceContext.refresh(refreshChannelFeeds: refreshChannelFeeds);

  bool hasCachedStreamUrl(String videoId, String itag) =>
      _streamProxy.hasCachedStreamUrl(videoId, itag);

  void _invalidateRecommendationsCache() {
    _caches.recommendations.invalidateAll();
    _caches.related.invalidateAll();
    _caches.history.invalidateAll();
    _caches.playlistVideos.invalidateAll();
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

  static final RegExp _validHostHeaderRegex = RegExp(
      r'^(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*|\[[0-9a-fA-F:]+\])(?::(\d{1,5}))?$');

  String _baseUrlFor(HttpRequest req) {
    final hostValues = req.headers['host'];
    if (hostValues != null && hostValues.length == 1) {
      final rawHost = hostValues.single.trim();
      final match = _validHostHeaderRegex.firstMatch(rawHost);
      if (match != null) {
        final portStr = match.group(1);
        final portOk =
            portStr == null || ((int.tryParse(portStr) ?? 0) >= 1 && int.parse(portStr) <= 65535);
        if (portOk) {
          return 'http://$rawHost';
        }
      }
    }
    return 'http://127.0.0.1:$boundHttpPort';
  }

  void _handleUdpPacket(RawSocketEvent event) {
    final socket = _udpSocket;
    if (event != RawSocketEvent.read || socket == null) return;
    while (true) {
      final dg = socket.receive();
      if (dg == null) break;
      final message = utf8.decode(dg.data, allowMalformed: true).trim();
      if (message == 'MYOU_PROXY_DISCOVERY_PING') {
        try {
          socket.send(utf8.encode(jsonEncode(_discoveryPayload())), dg.address, dg.port);
        } catch (e) {
          _log('[MYOU_SERVER] UDP discovery send failed: $e');
        }
      }
    }
  }

  Future<void> _handleHttpRequest(HttpRequest req) async {
    if (req.method == 'OPTIONS') {
      req.response.headers.set('Access-Control-Allow-Methods', 'GET, POST, HEAD, OPTIONS');
      req.response.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type, Accept');
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    final remoteIp = req.connectionInfo?.remoteAddress.address ?? 'unknown';
    if (path != '/api/logs') {
      String loggedQuery;
      if (path == '/hls_proxy' && req.uri.queryParameters.containsKey('u')) {
        loggedQuery = '?u=[redacted]';
      } else if (req.uri.hasQuery) {
        const safeLogQueryKeys = {'limit', 'refresh', 'itag', 'format', 'target', 'abi', 'id'};
        final safeParams = req.uri.queryParametersAll.entries.expand((e) {
          final encodedKey = Uri.encodeQueryComponent(e.key);
          return safeLogQueryKeys.contains(e.key)
              ? e.value.map((v) => '$encodedKey=${Uri.encodeQueryComponent(v)}')
              : ['$encodedKey=[redacted]'];
        }).join('&');
        loggedQuery = '?$safeParams';
      } else {
        loggedQuery = '';
      }
      _log('[HTTP] ${req.method} ${req.uri.path}$loggedQuery from $remoteIp');
    }
    try {
      final exact = _exactRoutes[path];
      if (exact != null) {
        await exact(req);
      } else {
        await _dispatchPrefixRoute(req, path);
      }
    } catch (e, stack) {
      final safeError = '${e.runtimeType}: ${formatSafeUpstreamError(e)}';
      _log('[ERROR] ${req.method} $path: $safeError');
      final safePath = path.replaceAll(_controlCharsRegex, ' ');
      stderr.writeln('[MYOU_SERVER] Error handling ${req.method} $safePath: $safeError\n$stack');
      try {
        await _routeCtx
            .sendJson(req, HttpStatus.internalServerError, {'error': 'internal server error'});
      } catch (_) {
        // Response headers/socket may already be committed or disconnected.
      }
    }
  }

  Future<void> _dispatchPrefixRoute(HttpRequest req, String path) async {
    if (path.startsWith('/api/playlists/')) {
      final rest = path.substring('/api/playlists/'.length).split('/');
      if (rest.length == 2 && rest[1] == 'videos') {
        final id = await _routeCtx.decodePathSegmentOr400(req, rest[0], 'malformed playlistId');
        if (id != null) await _browseRoutes.handlePlaylistVideos(req, id);
        return;
      }
    } else if (path.startsWith('/download/')) {
      final filename = await _routeCtx.decodePathSegmentOr400(
        req,
        path.substring('/download/'.length),
        'malformed download filename',
        trim: false,
      );
      if (filename != null) await _opsRoutes.handleDownload(req, filename);
      return;
    } else if (path.startsWith('/api/resolve/')) {
      await _videoRoutes.handleResolve(req, path.substring('/api/resolve/'.length).trim());
      return;
    } else if (path.startsWith('/api/subtitles/')) {
      await _videoRoutes.handleSubtitles(req, path.substring('/api/subtitles/'.length).trim());
      return;
    } else if (path.startsWith('/api/related/')) {
      await _videoRoutes.handleRelatedVideos(req, path.substring('/api/related/'.length).trim());
      return;
    } else if (path.startsWith('/api/watch-progress/')) {
      await _videoRoutes.handleWatchProgress(
        req,
        path.substring('/api/watch-progress/'.length).trim(),
      );
      return;
    } else if (path.startsWith('/api/video/')) {
      final rest = path.substring('/api/video/'.length).split('/');
      if (rest.length == 2 && rest[1] == 'like') {
        await _videoRoutes.handleVideoLike(req, rest[0].trim());
        return;
      }
      if (rest.length == 2 && rest[1] == 'feedback') {
        await _videoRoutes.handleVideoFeedback(req, rest[0].trim());
        return;
      }
    } else if (path.startsWith('/api/channel/')) {
      final rest = path.substring('/api/channel/'.length).split('/');
      if (rest.length == 2 && (rest[1] == 'videos' || rest[1] == 'subscription')) {
        final channelId =
            await _routeCtx.decodePathSegmentOr400(req, rest[0], 'malformed channelId');
        if (channelId == null) return;
        if (rest[1] == 'videos') {
          await _channelRoutes.handleChannelVideos(req, channelId);
        } else {
          await _channelRoutes.handleChannelSubscription(req, channelId);
        }
        return;
      }
    } else if (path.startsWith('/stream/')) {
      final videoId = path.substring('/stream/'.length).trim();
      final itag =
          (req.uri.queryParameters['itag'] ?? req.uri.queryParameters['format'] ?? '').trim();
      await _streamProxy.handleStream(req, videoId, itag);
      return;
    } else if (path.startsWith('/hls/')) {
      await _streamProxy.hls.handleHlsPlaylist(req, path);
      return;
    }
    await _routeCtx.sendJson(req, HttpStatus.notFound, {'error': 'Not Found'});
  }
}
