import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'format_selector.dart';
import 'models.dart';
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

class MyouProxyServer {
  static const String _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const Duration _recommendationsTtl = Duration(minutes: 2);
  static const Duration _manifestTtl = Duration(hours: 5);
  static const Duration _liveManifestTtl = Duration(minutes: 15);
  static const Duration _freshStreamWindow = Duration(seconds: 15);

  final int httpPort;
  final int udpPort;
  final int defaultRecommendationsLimit;
  final YtDlpRunner runner;
  final Duration transientRetryDelay;
  final Set<String> extraAllowedUpstreamHosts;

  HttpServer? _httpServer;
  RawDatagramSocket? _udpSocket;
  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);
  static final RegExp _videoIdRegex = RegExp(r'^[A-Za-z0-9_-]{3,32}$');

  final Map<int, _CachedEntry<List<RecommendedVideo>>> _recommendationsCache = {};
  final Map<int, Future<List<RecommendedVideo>>> _inFlightRecommendations = {};

  final Map<String, _CachedEntry<Map<String, dynamic>>> _manifestCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlightManifests = {};
  final Map<String, _CachedEntry<String>> _streamUrlCache = {};

  MyouProxyServer({
    this.httpPort = 8090,
    this.udpPort = 8091,
    this.defaultRecommendationsLimit = 30,
    YtDlpRunner? runner,
    this.transientRetryDelay = const Duration(milliseconds: 500),
    this.extraAllowedUpstreamHosts = const {},
  }) : runner = runner ?? ProcessYtDlpRunner();

  int get boundHttpPort => _httpServer?.port ?? httpPort;
  int get boundUdpPort => _udpSocket?.port ?? udpPort;

  Future<void> start() async {
    _httpServer = await HttpServer.bind(InternetAddress.anyIPv4, httpPort, shared: true);
    _httpServer!.listen(_handleHttpRequest);
    print('[MYOU_SERVER] HTTP proxy listening on http://0.0.0.0:$boundHttpPort');

    try {
      _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, udpPort);
      _udpSocket!.broadcastEnabled = true;
      _udpSocket!.listen(_handleUdpPacket);
      print('[MYOU_SERVER] UDP discovery active on port $boundUdpPort');
    } catch (e) {
      print('[MYOU_SERVER] Warning: failed to bind UDP discovery port $udpPort: $e');
    }
  }

  Future<void> stop() async {
    _udpSocket?.close();
    await _httpServer?.close(force: true);
    _httpClient.close(force: true);
  }

  Map<String, dynamic> _discoveryPayload() => {
        'service': 'myou-stream-proxy',
        'hostname': Platform.localHostname,
        'http_port': boundHttpPort,
        'platform': Platform.operatingSystem,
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
    req.response.headers.set('Access-Control-Allow-Methods', 'GET, HEAD, OPTIONS');
    req.response.headers.set('Access-Control-Allow-Headers', 'Range, Content-Type, Accept');

    if (req.method == 'OPTIONS') {
      req.response.statusCode = HttpStatus.ok;
      await req.response.close();
      return;
    }

    final path = req.uri.path;
    try {
      if (path == '/health') {
        await _sendJson(req, HttpStatus.ok, {
          'status': 'ok',
          'version': '1.0.0',
          ..._discoveryPayload(),
        });
      } else if (path == '/api/recommendations') {
        await _handleRecommendations(req);
      } else if (path.startsWith('/api/resolve/')) {
        final videoId = path.substring('/api/resolve/'.length).trim();
        await _handleResolve(req, videoId);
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

    final cached = _recommendationsCache[limit];
    if (!forceRefresh && cached != null && !cached.isExpired) {
      await _sendJson(req, HttpStatus.ok, {
        'videos': cached.value.map((v) => v.toJson()).toList(),
        'fetchedAt': cached.createdAt.toUtc().toIso8601String(),
        'cached': true,
      });
      return;
    }

    final future = _inFlightRecommendations.putIfAbsent(
      limit,
      () => runner.fetchRecommendations(limit: limit).whenComplete(() {
        _inFlightRecommendations.remove(limit);
      }),
    );

    final videos = await future;
    final entry = _CachedEntry(videos, _recommendationsTtl);
    _recommendationsCache[limit] = entry;

    await _sendJson(req, HttpStatus.ok, {
      'videos': videos.map((v) => v.toJson()).toList(),
      'fetchedAt': entry.createdAt.toUtc().toIso8601String(),
      'cached': false,
    });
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
    await _sendJson(req, HttpStatus.ok, resolved.toJson());
  }

  void _evictVideoCache(String videoId) {
    _manifestCache.remove(videoId);
    _streamUrlCache.removeWhere((k, _) => k.startsWith('$videoId:'));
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
        _streamUrlCache['$videoId:$fId'] = _CachedEntry(url, ttl);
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

  Future<HttpClientResponse> _openUpstream(
    String method,
    String url, {
    String? rangeHeader,
  }) async {
    final upstreamReq = await _httpClient.openUrl(method, Uri.parse(url));
    if (rangeHeader != null && rangeHeader.isNotEmpty) {
      upstreamReq.headers.set('Range', rangeHeader);
    }
    upstreamReq.headers.set('User-Agent', _desktopUserAgent);
    upstreamReq.headers.set('Referer', 'https://www.youtube.com/');
    return upstreamReq.close();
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

  Future<void> _handleStream(HttpRequest req, String videoId, String itag) async {
    if (!_videoIdRegex.hasMatch(videoId) || itag.isEmpty) {
      await _sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId or missing itag'});
      return;
    }

    var entry = await _resolveFormatEntry(videoId, itag);
    if (entry == null || entry.value.isEmpty) {
      await _sendJson(req, HttpStatus.notFound, {'error': 'format $itag not found'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamMethod = req.method == 'HEAD' ? 'HEAD' : 'GET';
    var upstreamResp = await _openUpstream(upstreamMethod, entry.value, rangeHeader: rangeHeader);

    // Transient 403 backoff on freshly extracted URLs.
    if (upstreamResp.statusCode == HttpStatus.forbidden &&
        DateTime.now().difference(entry.createdAt) < _freshStreamWindow) {
      for (int attempt = 0; attempt < 2; attempt++) {
        await _drainQuietly(upstreamResp);
        await Future.delayed(transientRetryDelay);
        upstreamResp = await _openUpstream(upstreamMethod, entry.value, rangeHeader: rangeHeader);
        if (upstreamResp.statusCode != HttpStatus.forbidden) break;
      }
    }

    // Persistent 403/410 self-healing: evict cache (if not already refreshed by another request), re-extract, retry once.
    if (upstreamResp.statusCode == HttpStatus.forbidden ||
        upstreamResp.statusCode == HttpStatus.gone) {
      await _drainQuietly(upstreamResp);
      final currentCached = _streamUrlCache['$videoId:$itag'];
      if (currentCached != null && currentCached.value == entry.value) {
        _evictVideoCache(videoId);
      }
      entry = await _resolveFormatEntry(videoId, itag);
      if (entry == null || entry.value.isEmpty) {
        await _sendJson(req, HttpStatus.badGateway, {
          'error': 'format $itag unavailable after cache refresh',
        });
        return;
      }
      upstreamResp = await _openUpstream(upstreamMethod, entry.value, rangeHeader: rangeHeader);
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
    if (upstreamResp.statusCode == HttpStatus.forbidden ||
        upstreamResp.statusCode == HttpStatus.gone) {
      await _drainQuietly(upstreamResp);
      _evictVideoCache(videoId);
      entry = await _resolveFormatEntry(videoId, itag);
      if (entry == null || entry.value.isEmpty) {
        await _sendJson(req, HttpStatus.badGateway, {'error': 'HLS format unavailable'});
        return;
      }
      upstreamResp = await _openUpstream('GET', entry.value);
    }

    if (upstreamResp.statusCode != HttpStatus.ok) {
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
      await _sendJson(req, HttpStatus.forbidden, {'error': 'disallowed upstream host'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamResp = await _openUpstream('GET', targetUri.toString(), rangeHeader: rangeHeader);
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
}
