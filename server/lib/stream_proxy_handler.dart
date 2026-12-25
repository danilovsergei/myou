import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'browse_cache.dart';
import 'hls_proxy_handler.dart';
import 'http_client_utils.dart';
import 'myou_server_config.dart';
import 'ytdlp_runner.dart';

typedef JsonResponder = Future<void> Function(
  HttpRequest req,
  int statusCode,
  Map<String, dynamic> payload,
);

typedef _ByteRangeSpec = ({
  int statusCode,
  int start,
  int finalEnd,
  int initialChunkEnd,
  int? totalLength,
});

class StreamProxyHandler {
  static const Duration _manifestTtl = Duration(hours: 5);
  static const Duration _liveManifestTtl = Duration(minutes: 15);
  static const Duration _freshStreamWindow = Duration(seconds: 15);
  static const int _transientMaxRetries = 2;
  static const int maxManifestCacheEntries = 100;
  static const int maxStreamCacheEntries = 400;

  static final RegExp _byteRangeRegex = RegExp(r'^bytes=(\d+)-(\d*)$');
  static final RegExp _contentRangeRegex = RegExp(r'^bytes\s+(\d+)-(\d+)/(\d+)$');

  final YtDlpRunner runner;
  final StreamProxyConfig config;
  final RegExp videoIdRegex;
  final void Function(String) log;
  final JsonResponder sendJson;
  final String Function(HttpRequest) baseUrlFor;

  late final HttpClient _httpClient = HttpClient()
    ..idleTimeout = const Duration(seconds: 30)
    ..connectionTimeout = config.upstreamConnectTimeout;
  final EpochTtlCache<String, Map<String, dynamic>> _manifestCache =
      EpochTtlCache(defaultTtl: _manifestTtl, maxEntries: maxManifestCacheEntries);
  final BoundedTtlMap<String, String> _streamUrlCache =
      BoundedTtlMap(maxEntries: maxStreamCacheEntries);
  final BoundedTtlMap<String, int> _streamContentLengthCache =
      BoundedTtlMap(maxEntries: maxStreamCacheEntries);
  late final HlsProxyHandler hls = HlsProxyHandler(this);

  bool hasCachedStreamUrl(String videoId, String itag) =>
      _streamUrlCache.getFresh('$videoId:$itag') != null;

  StreamProxyHandler({
    required this.runner,
    required this.config,
    required this.videoIdRegex,
    required this.log,
    required this.sendJson,
    required this.baseUrlFor,
  });

  void close() {
    _httpClient.close(force: true);
  }

  void evictVideoCache(String videoId) {
    _manifestCache.invalidateKey(videoId);
    _streamUrlCache.removeWhere((k, _) => k.startsWith('$videoId:'));
    _streamContentLengthCache.removeWhere((k, _) => k.startsWith('$videoId:'));
  }

  Duration _ttlForManifest(Map<String, dynamic> data) {
    final isLive = data['is_live'] == true || data['live_status'] == 'is_live';
    return isLive ? _liveManifestTtl : _manifestTtl;
  }

  Future<CachedEntry<Map<String, dynamic>>> _extractManifestEntry(String videoId) async {
    final result = await _manifestCache.getOrFetch(
      key: videoId,
      forceRefresh: false,
      fetch: () => runner.extractVideoManifest(videoId),
      ttlForValue: _ttlForManifest,
      onStored: (entry) => _cacheManifestFormats(
        videoId,
        entry.value,
        entry.createdAt,
        entry.expiresAt,
      ),
    );
    return result.entry;
  }

  Future<Map<String, dynamic>> getOrExtractManifest(String videoId) async =>
      (await _extractManifestEntry(videoId)).value;

  int? _extractFormatLength(Map<String, dynamic> f, String url) {
    final length = (f['filesize'] as num?)?.toInt() ??
        int.tryParse(Uri.tryParse(url)?.queryParameters['clen'] ?? '') ??
        (f['filesize_approx'] as num?)?.toInt();
    return (length != null && length > 0) ? length : null;
  }

  void _cacheFormatEntry(
    String videoId,
    String fId,
    String url,
    Map<String, dynamic> f,
    DateTime createdAt,
    DateTime expiresAt,
  ) {
    final key = '$videoId:$fId';
    _streamUrlCache.putEntry(
      key,
      CachedEntry.withBounds(url, createdAt: createdAt, expiresAt: expiresAt),
    );
    final length = _extractFormatLength(f, url);
    if (length != null) {
      _streamContentLengthCache.putEntry(
        key,
        CachedEntry.withBounds(length, createdAt: createdAt, expiresAt: expiresAt),
      );
    }
  }

  void _cacheManifestFormats(
    String videoId,
    Map<String, dynamic> manifest,
    DateTime createdAt,
    DateTime expiresAt,
  ) {
    final rawFormats = (manifest['formats'] as List<dynamic>?) ?? const [];
    for (final f in rawFormats.whereType<Map<String, dynamic>>()) {
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (fId.isNotEmpty && url.isNotEmpty) {
        _cacheFormatEntry(videoId, fId, url, f, createdAt, expiresAt);
      }
    }
  }

  Future<CachedEntry<String>?> resolveFormatEntry(String videoId, String itag) async {
    final cacheKey = '$videoId:$itag';
    final cached = _streamUrlCache.getFresh(cacheKey);
    if (cached != null) {
      return cached;
    }
    final extractedEntry = await _extractManifestEntry(videoId);
    final fresh = _streamUrlCache.getFresh(cacheKey);
    if (fresh != null) {
      return fresh;
    }
    // Repopulate only the requested format if the manifest is still cached; otherwise
    // return an uncached entry from this extraction so concurrent evictions stay clean.
    final cachedManifest = _manifestCache.getFresh(videoId);
    final sourceEntry = cachedManifest ?? extractedEntry;
    final rawFormats = (sourceEntry.value['formats'] as List<dynamic>?) ?? const [];
    for (final f in rawFormats.whereType<Map<String, dynamic>>()) {
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (fId == itag && url.isNotEmpty) {
        if (cachedManifest != null) {
          _cacheFormatEntry(
            videoId,
            fId,
            url,
            f,
            cachedManifest.createdAt,
            cachedManifest.expiresAt,
          );
          return _streamUrlCache.getFresh(cacheKey);
        }
        return CachedEntry.withBounds(
          url,
          createdAt: sourceEntry.createdAt,
          expiresAt: sourceEntry.expiresAt,
        );
      }
    }
    return null;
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

  Future<HttpClientResponse> openUpstream(
    String method,
    String url, {
    String? rangeHeader,
    bool followRedirects = false,
  }) =>
      sendHttpRequestWithTimeout(
        _httpClient,
        method,
        Uri.parse(url),
        timeout: config.upstreamConnectTimeout,
        timeoutMessage: 'Upstream connect timed out',
        configure: (req) {
          req.followRedirects = followRedirects;
          if (rangeHeader != null && rangeHeader.isNotEmpty) {
            req.headers.set('Range', rangeHeader);
          }
          // Request uncompressed bytes so Content-Length matches the byte ranges we relay.
          req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
          req.headers.set('User-Agent', kDesktopUserAgent);
          req.headers.set('Referer', 'https://www.youtube.com/');
        },
      );

  Future<HttpClientResponse> _openValidatedStream(
    String method,
    String url, {
    String? rangeHeader,
  }) async {
    final opened = await openValidatedUpstreamWithRedirects(
      initialUri: Uri.parse(url),
      extraAllowedHosts: config.extraAllowedUpstreamHosts,
      open: (target) => openUpstream(
        method,
        target.toString(),
        rangeHeader: rangeHeader,
        followRedirects: false,
      ),
    );
    return opened.resp;
  }

  Future<void> pipeUpstreamResponse(
    HttpRequest req,
    HttpClientResponse upstreamResp,
  ) async {
    req.response.statusCode = upstreamResp.statusCode;
    final isDecompressed =
        upstreamResp.compressionState == HttpClientResponseCompressionState.decompressed;
    for (final h in ['content-range', 'content-length', 'content-type', 'accept-ranges']) {
      if (isDecompressed && (h == 'content-length' || h == 'content-range')) continue;
      final val = upstreamResp.headers.value(h);
      if (val != null && val.isNotEmpty) {
        req.response.headers.set(h, val);
      }
    }
    if (req.method != 'HEAD') {
      final iter = StreamIterator<List<int>>(upstreamResp);
      try {
        while (true) {
          final hasNext = await iter.moveNext().timeout(
                config.upstreamReadTimeout,
                onTimeout: () => throw TimeoutException(
                  'Upstream pipe read timed out',
                  config.upstreamReadTimeout,
                ),
              );
          if (!hasNext) break;
          req.response.add(iter.current);
          await req.response.flush();
        }
      } catch (e) {
        log('[STREAM] Pipe interrupted: ${e.runtimeType}: ${formatSafeUpstreamError(e)}');
      } finally {
        try {
          await iter.cancel();
        } catch (_) {
          // Upstream socket may already be closed after timeout or disconnect.
        }
      }
    } else {
      await cancelHttpResponse(upstreamResp);
    }
    try {
      await req.response.close();
    } catch (_) {
      // Response sink may already be closed after client disconnect.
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
      await cancelHttpResponse(resp);
      final delay = config.transientRetryDelay * (1 << attempt);
      log(
        '[STREAM] Transient 403 backoff ($phase) for $videoId:$itag '
        '(attempt ${attempt + 1}/$_transientMaxRetries, delay=${delay.inMilliseconds}ms)',
      );
      await Future.delayed(delay);
      resp = await _openValidatedStream(method, url, rangeHeader: rangeHeader);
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

  Future<CachedEntry<String>?> refreshFormatOnExpiredUpstream({
    required HttpClientResponse staleResp,
    required String videoId,
    required String itag,
    required CachedEntry<String> staleEntry,
    required String logTag,
  }) async {
    log('[$logTag] Upstream ${staleResp.statusCode} for $videoId:$itag -> refreshing manifest');
    await cancelHttpResponse(staleResp);
    final currentCached = _streamUrlCache.getFresh('$videoId:$itag');
    final shouldEvict = (currentCached != null && currentCached.value == staleEntry.value) ||
        (currentCached == null && !_manifestCache.hasInFlight(videoId));
    if (shouldEvict) {
      evictVideoCache(videoId);
    }
    final refreshed = await resolveFormatEntry(videoId, itag);
    return (refreshed == null || refreshed.value.isEmpty) ? null : refreshed;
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
    var upstreamResp =
        await _openValidatedStream(method, activeEntry.value, rangeHeader: rangeHeader);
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
      final refreshed = await refreshFormatOnExpiredUpstream(
        staleResp: upstreamResp,
        videoId: videoId,
        itag: itag,
        staleEntry: activeEntry,
        logTag: 'STREAM',
      );
      if (refreshed == null) {
        return (entry: null, resp: null);
      }
      activeEntry = refreshed;
      upstreamResp =
          await _openValidatedStream(method, activeEntry.value, rangeHeader: rangeHeader);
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

  int _chunkEndFor(int start, int finalEnd) =>
      math.min(finalEnd, start + config.streamChunkBytes - 1);

  Future<void> _streamByteChunks({
    required HttpRequest req,
    required String videoId,
    required String itag,
    required CachedEntry<String> initialEntry,
    required HttpClientResponse initialResp,
    required _ByteRangeSpec range,
  }) async {
    final statusCode = range.statusCode;
    final start = range.start;
    final finalEnd = range.finalEnd;
    final initialChunkEnd = range.initialChunkEnd;
    final totalLength = range.totalLength;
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
    var activeRespConsumed = false;
    var cursor = start;
    var currentChunkEnd = initialChunkEnd;
    var chunkRetries = 0;

    try {
      while (cursor <= finalEnd && !clientClosed) {
        final iter = StreamIterator<List<int>>(activeResp);
        activeRespConsumed = true;
        var readFailed = false;
        try {
          while (cursor <= finalEnd && !clientClosed) {
            final hasNext = await iter.moveNext().timeout(config.upstreamReadTimeout);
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
          log('[STREAM] Chunk stall/error for $videoId:$itag at byte=$cursor: '
              '${e.runtimeType}: ${formatSafeUpstreamError(e)}');
        } finally {
          try {
            await iter.cancel();
          } catch (_) {
            // Upstream iterator may already be terminated after error or client disconnect.
          }
        }

        if (clientClosed || cursor > finalEnd) break;

        final isRecovery = readFailed || cursor <= currentChunkEnd;
        var pendingRecoveryCount = isRecovery;
        if (isRecovery) {
          if (chunkRetries >= config.maxStreamChunkRetries) {
            log('[STREAM] Giving up on $videoId:$itag at byte=$cursor after ${config.maxStreamChunkRetries} retries');
            break;
          }
          log(
            '[STREAM] Recovering $videoId:$itag at byte=$cursor '
            '(retry ${chunkRetries + 1}/${config.maxStreamChunkRetries})',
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
            if (clientClosed) {
              await cancelHttpResponse(nextResp);
              break;
            }
            if (nextResp.statusCode == HttpStatus.forbidden ||
                nextResp.statusCode == HttpStatus.gone ||
                (nextResp.statusCode >= 400 &&
                    nextResp.statusCode < 500 &&
                    nextResp.statusCode != HttpStatus.requestTimeout &&
                    nextResp.statusCode != HttpStatus.tooManyRequests)) {
              await cancelHttpResponse(nextResp);
              log(
                '[STREAM] Persistent HTTP ${nextResp.statusCode} for $videoId:$itag '
                '($nextRange); aborting chunk recovery',
              );
              break;
            }
            if (nextResp.statusCode != HttpStatus.partialContent ||
                nextResp.compressionState == HttpClientResponseCompressionState.decompressed) {
              await cancelHttpResponse(nextResp);
              throw HttpException(
                nextResp.statusCode != HttpStatus.partialContent
                    ? 'unexpected HTTP ${nextResp.statusCode} for $nextRange'
                    : 'decompressed 206 response rejected for $nextRange',
              );
            }
            final cr = _parseContentRange(nextResp.headers.value('content-range'));
            if (cr == null ||
                cr.start != cursor ||
                (totalLength != null && cr.total != totalLength)) {
              await cancelHttpResponse(nextResp);
              throw HttpException(
                  'invalid content-range ${nextResp.headers.value('content-range')} for $nextRange');
            }
            entry = nextEntry;
            activeResp = nextResp;
            activeRespConsumed = false;
            currentChunkEnd = math.min(cr.end, finalEnd);
            if (pendingRecoveryCount) {
              chunkRetries++;
              pendingRecoveryCount = false;
            }
            openedNext = true;
          } on DisallowedUpstreamUriException catch (e) {
            log(
              '[STREAM] Disallowed upstream URI for $videoId:$itag ($nextRange); '
              'aborting chunk recovery: ${formatSafeUpstreamError(e)}',
            );
            break;
          } on ProcessException catch (e) {
            log(
              '[STREAM] Extractor failed for $videoId:$itag ($nextRange); '
              'aborting chunk recovery: ${formatSafeUpstreamError(e)}',
            );
            break;
          } catch (e) {
            pendingRecoveryCount = false;
            if (chunkRetries >= config.maxStreamChunkRetries) {
              log(
                '[STREAM] Giving up opening next chunk for $videoId:$itag ($nextRange) '
                'after ${config.maxStreamChunkRetries} retries: '
                '${e.runtimeType}: ${formatSafeUpstreamError(e)}',
              );
              break;
            }
            chunkRetries++;
            log(
              '[STREAM] Next chunk open failed for $videoId:$itag ($nextRange, '
              'retry $chunkRetries/${config.maxStreamChunkRetries}): '
              '${e.runtimeType}: ${formatSafeUpstreamError(e)}',
            );
            if (config.chunkRetryDelay > Duration.zero) {
              await Future<void>.delayed(config.chunkRetryDelay * chunkRetries);
            }
          }
        }

        if (!openedNext) break;
      }
    } finally {
      if (!activeRespConsumed) {
        await cancelHttpResponse(activeResp);
      }
    }

    try {
      await req.response.close();
    } catch (_) {
      // Client may have disconnected before final response close.
    }
  }

  Future<void> handleStream(HttpRequest req, String videoId, String itag) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['GET', 'HEAD'],
      sendJson: sendJson,
    )) {
      return;
    }
    if (!videoIdRegex.hasMatch(videoId) || itag.isEmpty) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId or missing itag'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final upstreamMethod = req.method == 'HEAD' ? 'HEAD' : 'GET';
    final parsedRange = upstreamMethod == 'GET' ? _parseByteRange(rangeHeader) : null;
    final cachedLen = _streamContentLengthCache.getFresh('$videoId:$itag');
    final knownTotal = cachedLen?.value;

    String? initialRangeHeader = rangeHeader;
    if (parsedRange != null && (knownTotal == null || parsedRange.start < knownTotal)) {
      final int cappedEnd;
      if (parsedRange.end != null) {
        final reqEnd =
            knownTotal != null ? math.min(parsedRange.end!, knownTotal - 1) : parsedRange.end!;
        cappedEnd = _chunkEndFor(parsedRange.start, reqEnd);
      } else {
        cappedEnd = knownTotal != null
            ? _chunkEndFor(parsedRange.start, knownTotal - 1)
            : parsedRange.start + config.streamChunkBytes - 1;
      }
      initialRangeHeader = 'bytes=${parsedRange.start}-$cappedEnd';
    }

    final opened = await runUpstreamMapped<
        ({bool notFound, CachedEntry<String>? entry, HttpClientResponse? resp})>(
      req,
      () async {
        final initialEntry = await resolveFormatEntry(videoId, itag);
        if (initialEntry == null || initialEntry.value.isEmpty) {
          return (notFound: true, entry: null, resp: null);
        }
        final res = await _openStreamUpstreamWithRecovery(
          method: upstreamMethod,
          videoId: videoId,
          itag: itag,
          entry: initialEntry,
          rangeHeader: initialRangeHeader,
          logInitial: true,
        );
        return (notFound: false, entry: res.entry, resp: res.resp);
      },
      sendJson: sendJson,
      log: log,
      logPrefix: '[STREAM] $videoId:$itag',
      mapDisallowedUriTo403: true,
    );
    if (opened == null) return;
    if (opened.notFound) {
      await sendJson(req, HttpStatus.notFound, {'error': 'format $itag not found'});
      return;
    }
    final entry = opened.entry;
    final upstreamResp = opened.resp;
    if (entry == null || upstreamResp == null) {
      await sendJson(req, HttpStatus.badGateway, {
        'error': 'format $itag unavailable after cache refresh',
      });
      return;
    }

    if (upstreamMethod == 'GET' &&
        parsedRange != null &&
        upstreamResp.statusCode == HttpStatus.partialContent) {
      if (upstreamResp.compressionState == HttpClientResponseCompressionState.decompressed) {
        log('[STREAM] Rejecting decompressed 206 response for $videoId:$itag');
        await cancelHttpResponse(upstreamResp);
        await sendJson(req, HttpStatus.badGateway, {'error': 'decompressed upstream 206 response'});
        return;
      }
      final cr = _parseContentRange(upstreamResp.headers.value('content-range'));
      if (cr != null && cr.start == parsedRange.start) {
        if (_streamUrlCache.getFresh('$videoId:$itag')?.value == entry.value) {
          _streamContentLengthCache.putEntry(
            '$videoId:$itag',
            CachedEntry.withBounds(cr.total,
                createdAt: entry.createdAt, expiresAt: entry.expiresAt),
          );
        }
        final finalEnd =
            parsedRange.end != null ? math.min(parsedRange.end!, cr.total - 1) : cr.total - 1;
        await _streamByteChunks(
          req: req,
          videoId: videoId,
          itag: itag,
          initialEntry: entry,
          initialResp: upstreamResp,
          range: (
            statusCode: HttpStatus.partialContent,
            start: parsedRange.start,
            finalEnd: finalEnd,
            initialChunkEnd: math.min(cr.end, finalEnd),
            totalLength: cr.total,
          ),
        );
        return;
      }
      if (initialRangeHeader != rangeHeader) {
        log('[STREAM] Rejecting invalid/mismatched 206 Content-Range for $videoId:$itag '
            '(${upstreamResp.headers.value('content-range') ?? 'missing'})');
        await cancelHttpResponse(upstreamResp);
        await sendJson(req, HttpStatus.badGateway, {'error': 'invalid upstream Content-Range'});
        return;
      }
    }

    if (upstreamMethod == 'GET' &&
        rangeHeader == null &&
        upstreamResp.statusCode == HttpStatus.ok &&
        upstreamResp.compressionState != HttpClientResponseCompressionState.decompressed) {
      final contentLength = upstreamResp.headers.contentLength;
      final acceptRanges = (upstreamResp.headers.value('accept-ranges') ?? '').toLowerCase();
      if (contentLength > 0 && acceptRanges == 'bytes') {
        if (_streamUrlCache.getFresh('$videoId:$itag')?.value == entry.value) {
          _streamContentLengthCache.putEntry(
            '$videoId:$itag',
            CachedEntry.withBounds(
              contentLength,
              createdAt: entry.createdAt,
              expiresAt: entry.expiresAt,
            ),
          );
        }
        await _streamByteChunks(
          req: req,
          videoId: videoId,
          itag: itag,
          initialEntry: entry,
          initialResp: upstreamResp,
          range: (
            statusCode: HttpStatus.ok,
            start: 0,
            finalEnd: contentLength - 1,
            initialChunkEnd: contentLength - 1,
            totalLength: contentLength,
          ),
        );
        return;
      }
    }

    await pipeUpstreamResponse(req, upstreamResp);
  }
}
