import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'http_client_utils.dart';
import 'innertube_auth.dart';
import 'innertube_parsers.dart';
import 'myou_server_config.dart';

/// Shared HTTP transport, SAPISID auth headers, and single-shot cookie refresh
/// retry logic for [InnertubeClient].
class InnertubeTransport {
  static const String origin = 'https://www.youtube.com';
  static const String browseUrl = 'https://www.youtube.com/youtubei/v1/browse?prettyPrint=false';
  static const String clientVersion = '2.20261201.00.00';
  static const int _maxResponseBytes = 16 * 1024 * 1024;

  static const Map<String, dynamic> clientContext = {
    'client': {
      'clientName': 'WEB',
      'clientVersion': clientVersion,
      'hl': 'en',
      'gl': 'US',
    },
  };

  final YouTubeCookieProvider? cookieProvider;
  final InnertubePostTransport? _transport;
  final HttpClient? _httpClient;
  final bool _ownsHttpClient;
  final void Function(String)? logger;
  final Duration timeout;

  InnertubeTransport({
    this.cookieProvider,
    InnertubePostTransport? transport,
    HttpClient? httpClient,
    this.logger,
    this.timeout = const Duration(seconds: 10),
  })  : _transport = transport,
        _ownsHttpClient = transport == null && httpClient == null,
        _httpClient =
            transport == null ? (httpClient ?? (HttpClient()..connectionTimeout = timeout)) : null;

  Map<String, String> buildHeaders({
    required String referer,
    YouTubeCookieSnapshot? cookies,
  }) {
    return <String, String>{
      'Content-Type': 'application/json; charset=utf-8',
      'Origin': origin,
      'Referer': referer,
      'User-Agent':
          (cookies != null && cookies.userAgent.isNotEmpty) ? cookies.userAgent : kDesktopUserAgent,
      if (cookies != null && cookies.cookieHeader.isNotEmpty) 'Cookie': cookies.cookieHeader,
      if (cookies != null && cookies.sapisid.isNotEmpty)
        'Authorization': buildSapisidHash(cookies.sapisid, origin: origin),
    };
  }

  Future<({int statusCode, String body})> postJson(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    final transport = _transport;
    if (transport != null) {
      return transport(uri, headers, body);
    }
    final client = _httpClient!;
    final deadline = DateTime.now().add(timeout);
    final resp = await sendHttpRequestWithTimeout(
      client,
      'POST',
      uri,
      timeout: remainingUntil(deadline, message: 'Innertube POST timed out', totalTimeout: timeout),
      timeoutMessage: 'Innertube POST timed out',
      configure: (req) {
        req.followRedirects = false;
        headers.forEach(req.headers.set);
        final bytes = utf8.encode(body);
        req.contentLength = bytes.length;
        req.add(bytes);
      },
    );
    if (resp.statusCode != HttpStatus.ok) {
      await cancelHttpResponse(resp);
      return (statusCode: resp.statusCode, body: '');
    }
    final text = await readUtf8StreamWithTimeout(
      resp,
      timeout,
      deadline: deadline,
      timeoutMessage: 'Innertube POST timed out',
      maxBytes: _maxResponseBytes,
    );
    return (statusCode: resp.statusCode, body: text);
  }

  Future<YouTubeCookieSnapshot> requireCookies(String label) async {
    final provider = cookieProvider;
    if (provider == null) {
      throw StateError('$label requires a YouTube cookie provider');
    }
    final snapshot = await provider.getCookies();
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      throw StateError('$label requires authenticated YouTube cookies');
    }
    return snapshot;
  }

  /// Sends a JSON POST to an Innertube endpoint, validating HTTP status,
  /// JSON object shape, and optional `logged_in=0` auth state.
  Future<Map<String, dynamic>?> postEndpointJson({
    required Uri uri,
    required Map<String, String> headers,
    required Map<String, dynamic> payload,
    required String logTag,
    required String contextLabel,
    bool checkAuth = true,
    bool allowNonJsonOnOk = false,
  }) async {
    final resp = await postJson(uri, headers, jsonEncode(payload));
    if (checkAuth &&
        (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden)) {
      final msg = '$contextLabel HTTP ${resp.statusCode}';
      logger?.call('[$logTag] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = '$contextLabel HTTP ${resp.statusCode}';
      logger?.call('[$logTag] $msg');
      throw HttpException(msg);
    }
    if (allowNonJsonOnOk && resp.body.trim().isEmpty) {
      return null;
    }
    final dynamic decoded;
    try {
      decoded = jsonDecode(resp.body);
    } on FormatException {
      if (allowNonJsonOnOk) return null;
      rethrow;
    }
    if (decoded is! Map<String, dynamic>) {
      if (allowNonJsonOnOk) return null;
      throw FormatException('$contextLabel returned non-object JSON');
    }
    if (checkAuth && InnertubeParsers.isUnauthenticatedResponse(decoded)) {
      throw InnertubeAuthException('$contextLabel returned unauthenticated session (logged_in=0)');
    }
    return decoded;
  }

  Future<Map<String, dynamic>> postBrowsePage({
    required String browseId,
    required Map<String, String> headers,
    required String logTag,
    required int page,
    String? continuationToken,
  }) async {
    final payload = <String, dynamic>{
      if (continuationToken == null) 'browseId': browseId else 'continuation': continuationToken,
      'context': clientContext,
    };
    final decoded = await postEndpointJson(
      uri: Uri.parse(browseUrl),
      headers: headers,
      payload: payload,
      logTag: logTag,
      contextLabel: 'Innertube /browse ($browseId, page=$page)',
    );
    return decoded!;
  }

  /// Runs [action] with [cookies], refreshing cookies and retrying once on
  /// [InnertubeAuthException] when the provider supports rotation.
  Future<T> withAuthRetry<T>({
    required String logTag,
    required YouTubeCookieSnapshot cookies,
    required Future<T> Function(YouTubeCookieSnapshot snapshot) action,
    bool logMissingRefresh = false,
    Future<T> Function(InnertubeAuthException error)? onAuthFailure,
  }) async {
    try {
      return await action(cookies);
    } on InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[$logTag] Stale session ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: cookies);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            return await action(refreshed);
          } on InnertubeAuthException catch (retryErr) {
            if (onAuthFailure != null) {
              return onAuthFailure(retryErr);
            }
            throwPublicAuthError(logTag, retryErr);
          }
        } else if (logMissingRefresh) {
          logger?.call('[$logTag] Cookie refresh returned no usable cookies; skipping retry');
        }
      }
      if (onAuthFailure != null) {
        return onAuthFailure(e);
      }
      throwPublicAuthError(logTag, e);
    }
  }

  Never throwPublicAuthError(String logTag, InnertubeAuthException err) {
    if (err.statusCode != null) {
      throw HttpException(err.message);
    }
    throw StateError('[$logTag] YouTube session is not logged in (refresh Chrome login)');
  }

  void close() {
    if (_ownsHttpClient) {
      _httpClient?.close(force: true);
    }
  }
}
