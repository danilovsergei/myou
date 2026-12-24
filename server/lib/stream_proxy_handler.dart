import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'browse_cache.dart';
import 'ytdlp_runner.dart';

typedef JsonResponder = Future<void> Function(
  HttpRequest req,
  int statusCode,
  Map<String, dynamic> payload,
);

/// Handles video manifest caching, chunked byte-range upstream streaming with
/// stall/403 recovery, and HLS playlist rewriting/proxying.
class StreamProxyHandler {
  static const String _desktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';
  static const Duration _manifestTtl = Duration(hours: 5);
  static const Duration _liveManifestTtl = Duration(minutes: 15);
  static const Duration _freshStreamWindow = Duration(seconds: 15);
  static const int _transientMaxRetries = 2;

  static final RegExp _byteRangeRegex = RegExp(r'^bytes=(\d+)-(\d*)$');
  static final RegExp _contentRangeRegex = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$');

  final YtDlpRunner runner;
  final Duration transientRetryDelay;
  final Set<String> extraAllowedUpstreamHosts;
  final int streamChunkBytes;
  final Duration upstreamConnectTimeout;
  final Duration upstreamReadTimeout;
  final int maxStreamChunkRetries;
  final RegExp videoIdRegex;
  final void Function(String) log;
  final JsonResponder sendJson;
  final String Function(HttpRequest) baseUrlFor;

  final HttpClient _httpClient = HttpClient()..idleTimeout = const Duration(seconds: 30);
  final Map<String, CachedEntry<Map<String, dynamic>>> _manifestCache = {};
  final Map<String, Future<Map<String, dynamic>>> _inFlightManifests = {};
  final Map<String, CachedEntry<String>> _streamUrlCache = {};
  final Map<String, int> _streamContentLengthCache = {};

  StreamProxyHandler({
    required this.runner,
    required this.transientRetryDelay,
    required this.extraAllowedUpstreamHosts,
    required this.streamChunkBytes,
    required this.upstreamConnectTimeout,
    required this.upstreamReadTimeout,
    required this.maxStreamChunkRetries,
    required this.videoIdRegex,
    required this.log,
    required this.sendJson,
    required this.baseUrlFor,
  });

  void close() {
    _httpClient.close(force: true);
  }

  void evictVideoCache(String videoId) {
    _manifestCache.remove(videoId);
    _streamUrlCache.removeWhere((k, _) => k.startsWith('$videoId:'));
    _streamContentLengthCache.removeWhere((k, _) => k.startsWith('$videoId:'));
  }

  Future<Map<String, dynamic>> getOrExtractManifest(String videoId) async {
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
    _manifestCache[videoId] = CachedEntry(data, ttl);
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
        _streamUrlCache[key] = CachedEntry(url, ttl);
        final length = (f['filesize'] as num?)?.toInt() ??
            int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '') ??
            (f['filesize_approx'] as num?)?.toInt();
        if (length != null && length > 0) {
          _streamContentLengthCache[key] = length;
        }
      }
    }
  }

  Future<CachedEntry<String>?> _resolveFormatEntry(String videoId, String itag) async {
    final cacheKey = '$videoId:$itag';
    final cached = _streamUrlCache[cacheKey];
    if (cached != null && !cached.isExpired) {
      return cached;
    }
    await getOrExtractManifest(videoId);
    return _streamUrlCache[cacheKey];
  }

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
    } catch (_) {
      // Best-effort drain when discarding an aborted upstream response.
    }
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
    } catch (_) {
      // Best-effort close if the client already disconnected.
    }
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
      log(
        '[STREAM] Transient 403 backoff ($phase) for $videoId:$itag '
        '(attempt ${attempt + 1}/$_transientMaxRetries, delay=${transientRetryDelay.inMilliseconds}ms)',
      );
      await Future.delayed(transientRetryDelay);
      resp = await _openUpstream(method, url, rangeHeader: rangeHeader);
      if (resp.statusCode != HttpStatus.forbidden) {
        log(
          '[STREAM] Transient 403 recovered ($phase) for $videoId:$itag '
          '-> HTTP ${resp.statusCode} (attempt ${attempt + 1}/$_transientMaxRetries)',
        );
        break;
      }
    }
    return resp;
  }

  Future<({CachedEntry<String>? entry, HttpClientResponse? resp})> _openStreamUpstreamWithRecovery({
    required String method,
    required String videoId,
    required String itag,
    required CachedEntry<String> entry,
    required String? rangeHeader,
    bool logInitial = false,
  }) async {
    var activeEntry = entry;
    var upstreamResp = await _openUpstream(method, activeEntry.value, rangeHeader: rangeHeader);
    if (logInitial) {
      log('[STREAM] $videoId:$itag ($method range=${rangeHeader ?? "none"}) -> HTTP ${upstreamResp.statusCode}');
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
      log('[STREAM] Upstream ${upstreamResp.statusCode} for $videoId:$itag -> refreshing manifest');
      await _drainQuietly(upstreamResp);
      final currentCached = _streamUrlCache['$videoId:$itag'];
      if (currentCached != null && currentCached.value == activeEntry.value) {
        evictVideoCache(videoId);
      }
      final refreshed = await _resolveFormatEntry(videoId, itag);
      if (refreshed == null || refreshed.value.isEmpty) {
        return (entry: null, resp: null);
      }
      activeEntry = refreshed;
      upstreamResp = await _openUpstream(method, activeEntry.value, rangeHeader: rangeHeader);
      log('[STREAM] Retry after refresh for $videoId:$itag -> HTTP ${upstreamResp.statusCode}');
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
    required CachedEntry<String> initialEntry,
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
        log('[STREAM] Chunk stall/error for $videoId:$itag at byte=$cursor: $e');
      } finally {
        try {
          await iter.cancel();
        } catch (_) {
          // Best-effort iterator cancel after upstream error or client disconnect.
        }
      }

      if (clientClosed || cursor > finalEnd) break;
      if (!allowRangeResume) break;

      final isRecovery = readFailed || cursor <= currentChunkEnd;
      if (isRecovery) {
        if (chunkRetries >= maxStreamChunkRetries) {
          log('[STREAM] Giving up on $videoId:$itag at byte=$cursor after $maxStreamChunkRetries retries');
          break;
        }
        chunkRetries++;
        log(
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
            log('[STREAM] Format $videoId:$itag unavailable while resuming byte=$cursor');
            break;
          }
          if (nextResp.statusCode == HttpStatus.forbidden ||
              nextResp.statusCode == HttpStatus.gone) {
            await _drainQuietly(nextResp);
            log(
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
            log(
              '[STREAM] Giving up opening next chunk for $videoId:$itag ($nextRange) '
              'after $maxStreamChunkRetries retries: $e',
            );
            break;
          }
          chunkRetries++;
          log(
            '[STREAM] Next chunk open failed for $videoId:$itag ($nextRange, '
            'retry $chunkRetries/$maxStreamChunkRetries): $e',
          );
        }
      }

      if (!openedNext) break;
    }

    try {
      await req.response.close();
    } catch (_) {
      // Best-effort close after chunked stream completes or disconnects.
    }
  }

  Future<void> handleStream(HttpRequest req, String videoId, String itag) async {
    if (!videoIdRegex.hasMatch(videoId) || itag.isEmpty) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId or missing itag'});
      return;
    }

    final initialEntry = await _resolveFormatEntry(videoId, itag);
    if (initialEntry == null || initialEntry.value.isEmpty) {
      await sendJson(req, HttpStatus.notFound, {'error': 'format $itag not found'});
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
      await sendJson(req, HttpStatus.badGateway, {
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

  Future<void> handleHlsPlaylist(HttpRequest req, String path) async {
    final parts = path.substring('/hls/'.length).split('/');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'invalid /hls/ path'});
      return;
    }
    final videoId = parts[0].trim();
    if (!videoIdRegex.hasMatch(videoId)) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }
    final itag = parts[1].replaceAll(RegExp(r'\.m3u8$'), '').trim();
    var entry = await _resolveFormatEntry(videoId, itag);
    if (entry == null || entry.value.isEmpty) {
      await sendJson(req, HttpStatus.notFound, {'error': 'HLS format $itag not found'});
      return;
    }

    var upstreamResp = await _openUpstream('GET', entry.value);
    log('[HLS] $videoId:$itag playlist -> HTTP ${upstreamResp.statusCode}');
    if (upstreamResp.statusCode == HttpStatus.forbidden ||
        upstreamResp.statusCode == HttpStatus.gone) {
      log('[HLS] Upstream ${upstreamResp.statusCode} for $videoId:$itag -> refreshing manifest');
      await _drainQuietly(upstreamResp);
      evictVideoCache(videoId);
      entry = await _resolveFormatEntry(videoId, itag);
      if (entry == null || entry.value.isEmpty) {
        await sendJson(req, HttpStatus.badGateway, {'error': 'HLS format unavailable'});
        return;
      }
      upstreamResp = await _openUpstream('GET', entry.value);
      log('[HLS] Retry playlist $videoId:$itag -> HTTP ${upstreamResp.statusCode}');
    }

    if (upstreamResp.statusCode != HttpStatus.ok) {
      log('[HLS] Non-200 playlist response ${upstreamResp.statusCode} for $videoId:$itag');
      await _pipeUpstreamResponse(req, upstreamResp);
      return;
    }

    final playlistText = await utf8.decodeStream(upstreamResp);
    final baseUpstreamUri = Uri.parse(entry.value);
    final baseUrl = baseUrlFor(req);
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

  Future<void> handleHlsProxy(HttpRequest req) async {
    final encoded = req.uri.queryParameters['u'] ?? '';
    if (encoded.isEmpty) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'missing u parameter'});
      return;
    }

    final Uri targetUri;
    try {
      final decodedUrl = utf8.decode(base64Url.decode(encoded));
      targetUri = Uri.parse(decodedUrl);
      if ((targetUri.scheme != 'http' && targetUri.scheme != 'https') ||
          targetUri.host.isEmpty) {
        await sendJson(req, HttpStatus.badRequest, {'error': 'invalid target URL'});
        return;
      }
    } catch (_) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'malformed u parameter'});
      return;
    }

    if (!_isAllowedUpstreamHost(targetUri.host)) {
      log('[HLS_PROXY] Blocked disallowed host ${targetUri.host}');
      await sendJson(req, HttpStatus.forbidden, {'error': 'disallowed upstream host'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamResp = await _openUpstream('GET', targetUri.toString(), rangeHeader: rangeHeader);
    if (upstreamResp.statusCode >= 400) {
      log('[HLS_PROXY] ${targetUri.host} -> HTTP ${upstreamResp.statusCode}');
    }
    final contentType = (upstreamResp.headers.value('content-type') ?? '').toLowerCase();
    if (upstreamResp.statusCode == HttpStatus.ok &&
        (contentType.contains('mpegurl') || targetUri.path.endsWith('.m3u8'))) {
      final nestedPlaylist = await utf8.decodeStream(upstreamResp);
      final rewritten = _rewriteHlsPlaylist(nestedPlaylist, targetUri, baseUrlFor(req));
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
      req.response.write(rewritten);
      await req.response.close();
      return;
    }

    await _pipeUpstreamResponse(req, upstreamResp);
  }
}
