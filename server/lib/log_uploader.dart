import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class LogUploadException implements Exception {
  final int statusCode;
  final String message;

  const LogUploadException(this.statusCode, this.message);

  @override
  String toString() => 'LogUploadException($statusCode): $message';
}

abstract class LogUploader {
  Future<String> upload(String content);
  void close() {}
}

/// Uploads diagnostic logs to `dpaste.org` from the proxy server's residential IP,
/// falling back to `paste.rs` if `dpaste.org` rejects or fails.
class DpasteLogUploader implements LogUploader {
  static final Uri defaultDpasteUri = Uri.parse('https://dpaste.org/api/');
  static final Uri defaultFallbackPasteRsUri = Uri.parse('https://paste.rs/');
  static const Duration defaultTimeout = Duration(seconds: 12);
  static const int _maxUpstreamResponseBytes = 256 * 1024;

  final Uri dpasteUri;
  final Uri? fallbackPasteRsUri;
  final Duration timeout;
  final HttpClient _httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  DpasteLogUploader({
    Uri? dpasteUri,
    Uri? fallbackPasteRsUri,
    bool useDefaultFallback = true,
    this.timeout = defaultTimeout,
  })  : dpasteUri = dpasteUri ?? defaultDpasteUri,
        fallbackPasteRsUri =
            fallbackPasteRsUri ?? (useDefaultFallback ? defaultFallbackPasteRsUri : null);

  @override
  Future<String> upload(String content) async {
    if (content.trim().isEmpty) {
      throw const LogUploadException(HttpStatus.badRequest, 'Log content is empty');
    }

    final formBody = Uri(
      queryParameters: {
        'content': content,
        'format': 'url',
        'expires': '604800',
        'lexer': '_text',
      },
    ).query;

    String dpasteError;
    try {
      return await _postPaste(
        provider: 'dpaste.org',
        uri: dpasteUri,
        contentType: 'application/x-www-form-urlencoded; charset=utf-8',
        bodyBytes: utf8.encode(formBody),
      );
    } on LogUploadException catch (e) {
      dpasteError = e.message;
    }

    final fallbackUri = fallbackPasteRsUri;
    if (fallbackUri != null) {
      try {
        return await _postPaste(
          provider: 'paste.rs',
          uri: fallbackUri,
          contentType: 'text/plain; charset=utf-8',
          bodyBytes: utf8.encode(content),
        );
      } on LogUploadException catch (e) {
        throw LogUploadException(
          HttpStatus.badGateway,
          'dpaste.org failed ($dpasteError); paste.rs failed (${e.message})',
        );
      }
    }

    throw LogUploadException(HttpStatus.badGateway, dpasteError);
  }

  Future<String> _postPaste({
    required String provider,
    required Uri uri,
    required String contentType,
    required List<int> bodyBytes,
  }) async {
    final deadline = DateTime.now().add(timeout);
    Duration remaining() {
      final left = deadline.difference(DateTime.now());
      if (left <= Duration.zero) {
        throw TimeoutException('$provider request timed out');
      }
      return left;
    }

    try {
      final req = await _httpClient.postUrl(uri).timeout(remaining());
      req.headers.set(HttpHeaders.contentTypeHeader, contentType);
      req.contentLength = bodyBytes.length;
      req.add(bodyBytes);

      final resp = await req.close().timeout(remaining());
      final body = await _readBoundedUtf8(resp, remaining);

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final url = _parseValidHttpUrl(body);
        if (url != null) return url;
        throw LogUploadException(
          HttpStatus.badGateway,
          'Invalid URL response from $provider (${_summarizeError(resp.statusCode, body)})',
        );
      }
      throw LogUploadException(HttpStatus.badGateway, _summarizeError(resp.statusCode, body));
    } on LogUploadException {
      rethrow;
    } on TimeoutException {
      throw LogUploadException(HttpStatus.badGateway, '$provider timed out');
    } on IOException catch (e) {
      throw LogUploadException(HttpStatus.badGateway, '$provider network error: $e');
    } on FormatException catch (e) {
      throw LogUploadException(HttpStatus.badGateway, '$provider invalid response: ${e.message}');
    }
  }

  Future<String> _readBoundedUtf8(
    HttpClientResponse resp,
    Duration Function() remaining,
  ) async {
    final builder = BytesBuilder(copy: false);
    final iter = StreamIterator<List<int>>(resp);
    try {
      while (await iter.moveNext().timeout(remaining())) {
        final chunk = iter.current;
        final room = _maxUpstreamResponseBytes - builder.length;
        if (room <= 0) break;
        if (chunk.length <= room) {
          builder.add(chunk);
        } else {
          builder.add(chunk.sublist(0, room));
          break;
        }
      }
    } finally {
      await iter.cancel();
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  static String? _parseValidHttpUrl(String raw) {
    final cleaned = raw.trim().replaceAll(RegExp(r'''^["']+|["']+$'''), '').trim();
    if (cleaned.isEmpty || RegExp(r'\s').hasMatch(cleaned)) return null;
    final parsed = Uri.tryParse(cleaned);
    if (parsed == null) return null;
    if ((parsed.scheme != 'http' && parsed.scheme != 'https') || parsed.host.isEmpty) {
      return null;
    }
    return cleaned;
  }

  static String _summarizeError(int statusCode, String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return 'HTTP $statusCode';

    final lower = trimmed.toLowerCase();
    if (lower.startsWith('<!doctype') ||
        lower.startsWith('<html') ||
        lower.contains('<head') ||
        lower.contains('<body')) {
      final match = RegExp(
        r'<title[^>]*>(.*?)</title>',
        caseSensitive: false,
        dotAll: true,
      ).firstMatch(trimmed);
      final title = (match?.group(1) ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
      if (title.isNotEmpty) {
        final capped = title.length > 80 ? '${title.substring(0, 77)}...' : title;
        return 'HTTP $statusCode ($capped)';
      }
      return 'HTTP $statusCode (HTML error response)';
    }

    final collapsed = trimmed.replaceAll(RegExp(r'\s+'), ' ');
    final capped = collapsed.length > 160 ? '${collapsed.substring(0, 157)}...' : collapsed;
    return 'HTTP $statusCode: $capped';
  }

  @override
  void close() {
    _httpClient.close(force: true);
  }
}
