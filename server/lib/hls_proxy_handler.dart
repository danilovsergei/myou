import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'http_client_utils.dart';
import 'stream_proxy_handler.dart';

export 'http_client_utils.dart'
    show DisallowedUpstreamUriException, isAllowedHlsUpstreamHost, isAllowedHlsUpstreamUri;

final RegExp _hlsUriAttrRegex = RegExp(r'URI="([^"]+)"');

class HlsProxyHandler {
  static const int _maxHlsPlaylistBytes = 2 * 1024 * 1024;
  static const int _maxRedirects = 5;

  final StreamProxyHandler _streamProxy;

  HlsProxyHandler(this._streamProxy);

  Future<bool> _ensureGetOrHead(HttpRequest req) => ensureHttpMethod(
        req,
        allowedMethods: const ['GET', 'HEAD'],
        sendJson: _streamProxy.sendJson,
      );

  Future<T?> _runUpstream<T>(HttpRequest req, String tag, Future<T> Function() action) =>
      runUpstreamMapped(
        req,
        action,
        sendJson: _streamProxy.sendJson,
        log: _streamProxy.log,
        logPrefix: '[$tag] Upstream error',
        mapDisallowedUriTo403: true,
      );

  Future<void> _sendM3u8(HttpRequest req, String body) async {
    final bytes = utf8.encode(body);
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.set('content-type', 'application/vnd.apple.mpegurl; charset=utf-8');
    req.response.contentLength = bytes.length;
    if (req.method != 'HEAD') {
      req.response.add(bytes);
    }
    await req.response.close();
  }

  Future<({HttpClientResponse resp, Uri effectiveUri})> _openValidatedHls(
    String rawUrl, {
    String method = 'GET',
    String? rangeHeader,
  }) async {
    final uri = Uri.parse(rawUrl);
    return openValidatedUpstreamWithRedirects(
      initialUri: uri,
      extraAllowedHosts: _streamProxy.config.extraAllowedUpstreamHosts,
      maxRedirects: _maxRedirects,
      open: (target) => _streamProxy.openUpstream(
        method,
        target.toString(),
        rangeHeader: rangeHeader,
        followRedirects: false,
      ),
    );
  }

  Future<void> handleHlsPlaylist(HttpRequest req, String path) async {
    if (!await _ensureGetOrHead(req)) return;
    final parts = path.substring('/hls/'.length).split('/');
    if (parts.length != 2 || parts[0].isEmpty || parts[1].isEmpty) {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'invalid /hls/ path'});
      return;
    }
    final videoId = parts[0].trim();
    if (!_streamProxy.videoIdRegex.hasMatch(videoId)) {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
      return;
    }
    final String rawItag;
    try {
      rawItag = Uri.decodeComponent(parts[1]);
    } on ArgumentError {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'invalid itag'});
      return;
    }
    final itag = rawItag.replaceAll(RegExp(r'\.m3u8$'), '').trim();
    if (itag.isEmpty) {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'invalid itag'});
      return;
    }

    await _runUpstream<void>(req, 'HLS', () async {
      var entry = await _streamProxy.resolveFormatEntry(videoId, itag);
      if (entry == null || entry.value.isEmpty) {
        await _streamProxy.sendJson(
          req,
          HttpStatus.notFound,
          {'error': 'HLS format $itag not found'},
        );
        return;
      }

      var opened = await _openValidatedHls(entry.value);
      _streamProxy.log('[HLS] $videoId:$itag playlist -> HTTP ${opened.resp.statusCode}');
      if (opened.resp.statusCode == HttpStatus.forbidden ||
          opened.resp.statusCode == HttpStatus.gone) {
        entry = await _streamProxy.refreshFormatOnExpiredUpstream(
          staleResp: opened.resp,
          videoId: videoId,
          itag: itag,
          staleEntry: entry,
          logTag: 'HLS',
        );
        if (entry == null) {
          await _streamProxy.sendJson(
            req,
            HttpStatus.badGateway,
            {'error': 'HLS format unavailable'},
          );
          return;
        }
        opened = await _openValidatedHls(entry.value);
        _streamProxy.log('[HLS] Retry playlist $videoId:$itag -> HTTP ${opened.resp.statusCode}');
      }

      if (opened.resp.statusCode != HttpStatus.ok) {
        _streamProxy
            .log('[HLS] Non-200 playlist response ${opened.resp.statusCode} for $videoId:$itag');
        await _streamProxy.pipeUpstreamResponse(req, opened.resp);
        return;
      }

      final playlistText = await readUtf8StreamWithTimeout(
        opened.resp,
        _streamProxy.config.upstreamReadTimeout,
        deadline: DateTime.now().add(_streamProxy.config.upstreamReadTimeout),
        timeoutMessage: 'HLS playlist read timed out',
        maxBytes: _maxHlsPlaylistBytes,
      );
      final baseUrl = _streamProxy.baseUrlFor(req);
      final rewritten = rewriteHlsPlaylist(playlistText, opened.effectiveUri, baseUrl);
      await _sendM3u8(req, rewritten);
    });
  }

  Future<void> handleHlsProxy(HttpRequest req) async {
    if (!await _ensureGetOrHead(req)) return;
    final encoded = req.uri.queryParameters['u'] ?? '';
    if (encoded.isEmpty) {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'missing u parameter'});
      return;
    }

    final Uri targetUri;
    try {
      final decodedUrl = utf8.decode(base64Url.decode(base64Url.normalize(encoded)));
      targetUri = Uri.parse(decodedUrl);
      if ((targetUri.scheme != 'http' && targetUri.scheme != 'https') || targetUri.host.isEmpty) {
        await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'invalid target URL'});
        return;
      }
    } catch (_) {
      await _streamProxy.sendJson(req, HttpStatus.badRequest, {'error': 'malformed u parameter'});
      return;
    }

    final rangeHeader = req.headers.value('range');
    final isPlaylistTarget = targetUri.path.toLowerCase().endsWith('.m3u8');
    final upstreamMethod = req.method == 'HEAD' && !isPlaylistTarget ? 'HEAD' : 'GET';
    final opened = await _runUpstream(
      req,
      'HLS_PROXY',
      () => _openValidatedHls(
        targetUri.toString(),
        method: upstreamMethod,
        rangeHeader: rangeHeader,
      ),
    );
    if (opened == null) return;

    final upstreamResp = opened.resp;
    final effectiveUri = opened.effectiveUri;
    if (upstreamResp.statusCode >= 400) {
      _streamProxy.log('[HLS_PROXY] ${effectiveUri.host} -> HTTP ${upstreamResp.statusCode}');
    }
    final contentType = (upstreamResp.headers.value('content-type') ?? '').toLowerCase();
    if (upstreamResp.statusCode == HttpStatus.ok &&
        (req.method != 'HEAD' || isPlaylistTarget) &&
        (contentType.contains('mpegurl') || effectiveUri.path.toLowerCase().endsWith('.m3u8'))) {
      await _runUpstream<void>(req, 'HLS_PROXY', () async {
        final nestedPlaylist = await readUtf8StreamWithTimeout(
          upstreamResp,
          _streamProxy.config.upstreamReadTimeout,
          deadline: DateTime.now().add(_streamProxy.config.upstreamReadTimeout),
          timeoutMessage: 'HLS playlist read timed out',
          maxBytes: _maxHlsPlaylistBytes,
        );
        final rewritten =
            rewriteHlsPlaylist(nestedPlaylist, effectiveUri, _streamProxy.baseUrlFor(req));
        await _sendM3u8(req, rewritten);
      });
      return;
    }

    await _streamProxy.pipeUpstreamResponse(req, upstreamResp);
  }
}

/// Rewrites segment and nested playlist URIs in an HLS manifest to route
/// through `$proxyBaseUrl/hls_proxy?u=...`.
String rewriteHlsPlaylist(String playlist, Uri upstreamBaseUri, String proxyBaseUrl) {
  final out = StringBuffer();
  for (final rawLine in const LineSplitter().convert(playlist)) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      out.writeln();
      continue;
    }
    if (line.startsWith('#')) {
      final replaced = rawLine.replaceAllMapped(_hlsUriAttrRegex, (match) {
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
