import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import 'http_client_utils.dart';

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
    try {
      final resp = await sendHttpRequestWithTimeout(
        _httpClient,
        'POST',
        uri,
        timeout: remainingUntil(
          deadline,
          message: '$provider request timed out',
          totalTimeout: timeout,
        ),
        timeoutMessage: '$provider request timed out',
        configure: (req) {
          req.followRedirects = false;
          req.headers.set(HttpHeaders.contentTypeHeader, contentType);
          req.contentLength = bodyBytes.length;
          req.add(bodyBytes);
        },
      );
      final body = await readUtf8StreamWithTimeout(
        resp,
        timeout,
        deadline: deadline,
        timeoutMessage: '$provider request timed out',
        maxBytes: _maxUpstreamResponseBytes,
        truncateOnOverflow: true,
      );

      if (resp.statusCode >= 200 && resp.statusCode < 300) {
        final url = parseValidHttpUrl(body);
        if (url != null) return url;
        throw LogUploadException(
          HttpStatus.badGateway,
          'Invalid URL response from $provider (${formatHttpError(resp.statusCode, body)})',
        );
      }
      throw LogUploadException(HttpStatus.badGateway, formatHttpError(resp.statusCode, body));
    } on LogUploadException {
      rethrow;
    } on TimeoutException {
      throw LogUploadException(HttpStatus.badGateway, '$provider timed out');
    } on IOException catch (e) {
      throw LogUploadException(
        HttpStatus.badGateway,
        '$provider network error: ${formatSafeUpstreamError(e)}',
      );
    } on FormatException catch (e) {
      throw LogUploadException(HttpStatus.badGateway, '$provider invalid response: ${e.message}');
    }
  }

  @override
  void close() {
    _httpClient.close(force: true);
  }
}
