import 'dart:convert';
import 'dart:io';

Never throwTestError(Object err) {
  if (err is Exception) throw err;
  if (err is Error) throw err;
  throw StateError(err.toString());
}

typedef JsonHttpResponse = ({int statusCode, Map<String, dynamic> json, String? allow});

/// Sends an HTTP request and decodes a JSON object response body.
///
/// Creates and force-closes its own [HttpClient] when [client] is omitted.
/// Encodes [Map] bodies as JSON, and writes [List<int>] or [String] bodies raw.
Future<JsonHttpResponse> requestJson(
  String method,
  Uri uri, {
  Object? body,
  String? contentType,
  HttpClient? client,
}) async {
  final ownedClient = client == null ? HttpClient() : null;
  final activeClient = client ?? ownedClient!;
  try {
    final req = await activeClient.openUrl(method, uri);
    if (contentType != null) {
      req.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (body is Map) {
      if (contentType == null) {
        req.headers.contentType = ContentType.json;
      }
      final bytes = utf8.encode(jsonEncode(body));
      req.contentLength = bytes.length;
      req.add(bytes);
    } else if (body is List<int>) {
      req.add(body);
    } else if (body is String) {
      final bytes = utf8.encode(body);
      req.contentLength = bytes.length;
      req.add(bytes);
    } else if (body != null) {
      throw ArgumentError.value(body, 'body', 'Expected Map, List<int>, String, or null');
    }
    final resp = await req.close();
    final text = await utf8.decodeStream(resp);
    final decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException(
        'Expected JSON object for HTTP ${resp.statusCode} $method $uri, got: $text',
      );
    }
    return (
      statusCode: resp.statusCode,
      json: decoded,
      allow: resp.headers.value(HttpHeaders.allowHeader),
    );
  } finally {
    ownedClient?.close(force: true);
  }
}

/// Sends a GET request to `http://127.0.0.1:<port><pathAndQuery>` and decodes JSON.
Future<JsonHttpResponse> getJson(
  int port,
  String pathAndQuery, {
  HttpClient? client,
}) =>
    requestJson('GET', Uri.parse('http://127.0.0.1:$port$pathAndQuery'), client: client);
