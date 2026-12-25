import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'log_service.dart';

typedef HttpClientFactory = http.Client Function();

class ProxyHttpException implements Exception {
  final int statusCode;
  final String message;

  const ProxyHttpException(this.statusCode, this.message);

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class ProxyHttpTransport {
  static const String defaultBaseUrl = 'http://127.0.0.1:8090';

  final HttpClientFactory? _httpClientFactory;
  final Duration initialRequestTimeout;
  final Duration retryRequestTimeout;
  final Duration retryDelay;
  final int maxRetries;
  late http.Client _httpClient;
  bool _disposed = false;

  ProxyHttpTransport({
    http.Client? httpClient,
    required this.initialRequestTimeout,
    required this.retryRequestTimeout,
    required this.retryDelay,
    required this.maxRetries,
  }) : assert(maxRetries >= 0, 'maxRetries must be non-negative'),
       _httpClientFactory = httpClient != null ? null : _createDefaultHttpClient {
    _httpClient = httpClient ?? _httpClientFactory!();
  }

  ProxyHttpTransport.withClientFactory({
    required HttpClientFactory httpClientFactory,
    required this.initialRequestTimeout,
    required this.retryRequestTimeout,
    required this.retryDelay,
    required this.maxRetries,
  }) : assert(maxRetries >= 0, 'maxRetries must be non-negative'),
       _httpClientFactory = httpClientFactory {
    _httpClient = _httpClientFactory!();
  }

  http.Client get client => _httpClient;

  static final Expando<HttpClient> _rawIoClients = Expando<HttpClient>('proxyRawIoClients');

  static http.Client _createDefaultHttpClient() {
    final ioHttp = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..idleTimeout = const Duration(seconds: 5);
    final client = IOClient(ioHttp);
    _rawIoClients[client] = ioHttp;
    return client;
  }

  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultBaseUrl;
    final lower = trimmed.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      final pathStart = trimmed.indexOf(RegExp(r'[/?#]'));
      final authority = pathStart >= 0 ? trimmed.substring(0, pathStart) : trimmed;
      final suffix = pathStart >= 0 ? trimmed.substring(pathStart) : '';
      if (!authority.startsWith('[') && ':'.allMatches(authority).length >= 2) {
        trimmed = '[$authority]$suffix';
      }
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/') && !trimmed.endsWith('://')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && parsed.host.isNotEmpty && !parsed.hasPort && parsed.scheme == 'http') {
      return parsed.replace(port: 8090).toString();
    }
    return trimmed;
  }

  /// Returns a user-facing error message if [raw] is not a valid HTTP(S) proxy URL.
  static String? validateBaseUrl(String raw) {
    final normalized = normalizeBaseUrl(raw);
    final parsed = Uri.tryParse(normalized);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty) {
      return 'Invalid proxy URL. Use host:port or http://host:port.';
    }
    if (parsed.hasPort && (parsed.port < 1 || parsed.port > 65535)) {
      return 'Port must be between 1 and 65535.';
    }
    if (parsed.userInfo.isNotEmpty || parsed.hasQuery || parsed.hasFragment) {
      return 'Proxy URL must not include credentials, query parameters, or fragments.';
    }
    return null;
  }

  static bool isRetryableTransportError(Object error) {
    return error is TimeoutException ||
        error is SocketException ||
        error is http.ClientException ||
        error is HttpException ||
        error is HandshakeException;
  }

  void resetClient({http.Client? ifSameAs}) {
    if (_httpClientFactory == null || _disposed) return;
    if (ifSameAs != null && !identical(_httpClient, ifSameAs)) return;
    final old = _httpClient;
    _httpClient = _httpClientFactory();
    final raw = _rawIoClients[old];
    if (raw != null) {
      // Allow unrelated concurrent requests on the previous default client to finish cleanly.
      raw.close(force: false);
    } else {
      old.close();
    }
  }

  Future<http.Response> getWithFreshSocketRetry(
    Uri uri, {
    required String label,
    Duration? initialTimeout,
    Duration? retryTimeout,
    int? maxRetries,
    bool Function()? isAborted,
    void Function()? onExhausted,
  }) async {
    final firstTimeout = initialTimeout ?? initialRequestTimeout;
    final secondTimeout = retryTimeout ?? retryRequestTimeout;
    final effectiveMaxRetries = maxRetries ?? this.maxRetries;

    for (var attempt = 0; attempt <= effectiveMaxRetries; attempt++) {
      final attemptClient = _httpClient;
      final timeout = attempt == 0 ? firstTimeout : secondTimeout;
      try {
        return await attemptClient.get(uri).timeout(timeout);
      } catch (e) {
        final aborted = _disposed || (isAborted?.call() ?? false);
        if (!isRetryableTransportError(e) || aborted || attempt >= effectiveMaxRetries) {
          if (isRetryableTransportError(e) && !aborted && attempt >= effectiveMaxRetries) {
            onExhausted?.call();
          }
          rethrow;
        }

        final delay = retryDelay * (1 << attempt);
        LogService.instance.log(
          '[PROXY] $label transport error (${_safeTransportError(e)}) -> '
          'resetting HTTP pool and retrying '
          '(${attempt + 1}/$effectiveMaxRetries, delay=${delay.inMilliseconds}ms)',
        );
        resetClient(ifSameAs: attemptClient);

        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (_disposed || (isAborted?.call() ?? false)) rethrow;
        }
      }
    }
    throw StateError('Unreachable retry state for $label');
  }

  Future<http.Response> postJson(Uri uri, Map<String, dynamic> body, {Duration? timeout}) {
    return _httpClient
        .post(uri, headers: const {'Content-Type': 'application/json'}, body: jsonEncode(body))
        .timeout(timeout ?? initialRequestTimeout);
  }

  String _safeTransportError(Object error) {
    if (error is http.ClientException) {
      return 'ClientException: ${error.message}';
    }
    return error.toString();
  }

  void dispose() {
    _disposed = true;
    if (_httpClientFactory != null) {
      _httpClient.close();
    }
  }
}
