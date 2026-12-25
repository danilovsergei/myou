import 'package:http/http.dart' as http;

/// Shared [http.BaseClient] test double tracking request count and [close] calls.
class TrackingHttpClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) handler;
  bool closed = false;
  int requestsSent = 0;

  TrackingHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestsSent++;
    final resp = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}
