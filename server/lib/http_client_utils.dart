import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Returns the remaining duration before [deadline], throwing [TimeoutException]
/// once expired.
Duration remainingUntil(
  DateTime deadline, {
  String message = 'HTTP request timed out',
  Duration? totalTimeout,
}) {
  final left = deadline.difference(DateTime.now());
  if (left <= Duration.zero) {
    throw TimeoutException(message, totalTimeout);
  }
  return left;
}

/// Cancels an unused [HttpClientResponse] subscription without draining an
/// unbounded upstream body.
Future<void> cancelHttpResponse(HttpClientResponse resp) async {
  try {
    final sub = resp.listen((_) {}, onError: (_) {}, onDone: () {});
    await sub.cancel();
  } catch (_) {
    // Upstream socket may already be aborted or closed on timeout/disconnect.
  }
}

/// Reads an HTTP response stream as UTF-8 while cancelling the underlying
/// subscription on timeout, error, or [maxBytes] overflow.
///
/// When [deadline] is provided, every chunk checks the remaining time against
/// that total deadline so slow-drip upstreams cannot extend reads indefinitely.
Future<String> readUtf8StreamWithTimeout(
  HttpClientResponse resp,
  Duration timeout, {
  DateTime? deadline,
  String timeoutMessage = 'HTTP response timed out',
  int? maxBytes,
  bool truncateOnOverflow = false,
}) async {
  final iter = StreamIterator<List<int>>(resp);
  final bytes = BytesBuilder(copy: false);
  var started = false;
  try {
    while (true) {
      final stepTimeout = deadline != null
          ? remainingUntil(deadline, message: timeoutMessage, totalTimeout: timeout)
          : timeout;
      started = true;
      final hasNext = await iter.moveNext().timeout(
            stepTimeout,
            onTimeout: () => throw TimeoutException(timeoutMessage, timeout),
          );
      if (!hasNext) break;
      final chunk = iter.current;
      if (chunk.isEmpty) continue;
      if (maxBytes != null) {
        final room = maxBytes - bytes.length;
        if (room <= 0) {
          if (truncateOnOverflow) break;
          throw HttpException('Upstream response exceeded $maxBytes bytes');
        }
        if (chunk.length > room) {
          if (truncateOnOverflow) {
            bytes.add(chunk.sublist(0, room));
            break;
          }
          throw HttpException('Upstream response exceeded $maxBytes bytes');
        }
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  } finally {
    if (started) {
      try {
        await iter.cancel();
      } catch (_) {
        // Upstream stream may already be aborted after timeout or disconnect.
      }
    } else {
      await cancelHttpResponse(resp);
    }
  }
}

/// Thrown when an upstream URL or redirect target fails SSRF host/scheme checks.
class DisallowedUpstreamUriException implements Exception {
  final String message;
  const DisallowedUpstreamUriException(this.message);

  @override
  String toString() => message;
}

/// Formats an upstream/transport error without leaking signed URIs or secrets.
String formatSafeUpstreamError(Object error) {
  if (error is TimeoutException) return error.message ?? 'upstream timeout';
  if (error is HttpException) return error.message;
  if (error is SocketException) return error.message;
  if (error is TlsException) return error.message;
  if (error is ProcessException) return error.message;
  if (error is FormatException) return error.message;
  if (error is StateError) return error.message;
  return error.runtimeType.toString();
}

/// Validates that [req.method] is in [allowedMethods]; otherwise sends `405`
/// with an `Allow` header including `OPTIONS`.
Future<bool> ensureHttpMethod(
  HttpRequest req, {
  required List<String> allowedMethods,
  required Future<void> Function(HttpRequest, int, Map<String, dynamic>) sendJson,
}) async {
  if (allowedMethods.contains(req.method)) return true;
  req.response.headers.set('Allow', '${allowedMethods.join(', ')}, OPTIONS');
  await sendJson(
    req,
    HttpStatus.methodNotAllowed,
    {'error': '${allowedMethods.join(' or ')} required'},
  );
  return false;
}

/// Runs [action] and maps upstream transport/process/format errors to `502`
/// (and optionally [DisallowedUpstreamUriException] to `403`, [StateError] to
/// `503`), always logging and returning redacted messages.
Future<T?> runUpstreamMapped<T>(
  HttpRequest req,
  Future<T> Function() action, {
  required Future<void> Function(HttpRequest, int, Map<String, dynamic>) sendJson,
  required void Function(String) log,
  String? logPrefix,
  bool mapDisallowedUriTo403 = false,
  bool mapStateErrorTo503 = false,
}) async {
  void record(Object error) {
    if (logPrefix != null) {
      log('$logPrefix: ${error.runtimeType}: ${formatSafeUpstreamError(error)}');
    }
  }

  try {
    return await action();
  } on DisallowedUpstreamUriException catch (e) {
    if (!mapDisallowedUriTo403) rethrow;
    record(e);
    await sendJson(req, HttpStatus.forbidden, {'error': e.message});
    return null;
  } on StateError catch (e) {
    if (!mapStateErrorTo503) rethrow;
    record(e);
    await sendJson(req, HttpStatus.serviceUnavailable, {'error': e.message});
    return null;
  } on ProcessException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  } on TimeoutException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  } on HttpException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  } on SocketException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  } on TlsException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  } on FormatException catch (e) {
    record(e);
    await sendJson(req, HttpStatus.badGateway, {'error': formatSafeUpstreamError(e)});
    return null;
  }
}

/// Returns true when [host] is allowed for upstream proxy SSRF protection.
bool isAllowedHlsUpstreamHost(String host, Set<String> extraAllowedHosts) {
  final lower = host.toLowerCase();
  if (extraAllowedHosts.any((h) => h.toLowerCase() == lower)) return true;
  return lower == 'youtube.com' ||
      lower.endsWith('.youtube.com') ||
      lower == 'googlevideo.com' ||
      lower.endsWith('.googlevideo.com') ||
      lower == 'ytimg.com' ||
      lower.endsWith('.ytimg.com');
}

/// Returns true when [uri] satisfies upstream proxy scheme, port, userInfo, and host checks.
bool isAllowedHlsUpstreamUri(Uri uri, Set<String> extraAllowedHosts) {
  if (uri.userInfo.isNotEmpty || uri.host.isEmpty) return false;
  final lowerHost = uri.host.toLowerCase();
  final isExtra = extraAllowedHosts.any((h) => h.toLowerCase() == lowerHost);
  if (!isExtra && !isAllowedHlsUpstreamHost(lowerHost, const {})) return false;
  if (isExtra) {
    return uri.scheme == 'http' || uri.scheme == 'https';
  }
  return uri.scheme == 'https' && (!uri.hasPort || uri.port == 443);
}

/// Opens [initialUri] using [open] with manual bounded redirect handling,
/// validating the initial URI and every `Location` target via [isAllowedHlsUpstreamUri].
Future<({HttpClientResponse resp, Uri effectiveUri})> openValidatedUpstreamWithRedirects({
  required Uri initialUri,
  required Set<String> extraAllowedHosts,
  required Future<HttpClientResponse> Function(Uri uri) open,
  int maxRedirects = 5,
}) async {
  if (!isAllowedHlsUpstreamUri(initialUri, extraAllowedHosts)) {
    throw DisallowedUpstreamUriException('disallowed upstream host: ${initialUri.host}');
  }
  var currentUri = initialUri;
  for (var hop = 0; hop <= maxRedirects; hop++) {
    final resp = await open(currentUri);
    final isRedirect = resp.statusCode == HttpStatus.movedPermanently ||
        resp.statusCode == HttpStatus.found ||
        resp.statusCode == HttpStatus.seeOther ||
        resp.statusCode == HttpStatus.temporaryRedirect ||
        resp.statusCode == HttpStatus.permanentRedirect;
    if (!isRedirect) {
      return (resp: resp, effectiveUri: currentUri);
    }
    final location = resp.headers.value(HttpHeaders.locationHeader);
    await cancelHttpResponse(resp);
    if (location == null || location.isEmpty) {
      throw const HttpException('upstream redirect missing Location header');
    }
    final Uri nextUri;
    try {
      nextUri = currentUri.resolve(location);
    } on FormatException {
      throw const HttpException('invalid redirect Location URL');
    }
    if (!isAllowedHlsUpstreamUri(nextUri, extraAllowedHosts)) {
      throw DisallowedUpstreamUriException('disallowed redirect host: ${nextUri.host}');
    }
    currentUri = nextUri;
  }
  throw const HttpException('too many redirects');
}

/// Opens, configures, and sends an HTTP request under a single [timeout],
/// aborting the in-flight request and cancelling late responses on timeout.
Future<HttpClientResponse> sendHttpRequestWithTimeout(
  HttpClient client,
  String method,
  Uri uri, {
  required Duration timeout,
  String timeoutMessage = 'HTTP request timed out',
  void Function(HttpClientRequest req)? configure,
}) async {
  HttpClientRequest? activeReq;
  var timedOut = false;
  final openFuture = () async {
    final req = await client.openUrl(method, uri);
    activeReq = req;
    if (timedOut) {
      req.abort();
      throw TimeoutException(timeoutMessage, timeout);
    }
    try {
      configure?.call(req);
    } catch (e, st) {
      req.abort(e, st);
      rethrow;
    }
    final resp = await req.close();
    if (timedOut) {
      unawaited(cancelHttpResponse(resp));
      throw TimeoutException(timeoutMessage, timeout);
    }
    return resp;
  }();
  return openFuture.timeout(
    timeout,
    onTimeout: () {
      timedOut = true;
      final err = TimeoutException(timeoutMessage, timeout);
      activeReq?.abort(err);
      throw err;
    },
  );
}
