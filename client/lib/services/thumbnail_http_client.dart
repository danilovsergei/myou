import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cronet_http/cronet_http.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart'
    show NetworkImageLoadException, debugNetworkImageHttpClientProvider;
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import 'log_service.dart';

/// Shared HTTP transport for thumbnail fetches.
///
/// Uses Chromium's Cronet stack (HTTP/3 QUIC, HTTP/2 multiplexing, 50 MB disk
/// cache) on Android when available, and falls back to `dart:io` [HttpClient]
/// with bounded per-attempt timeouts and dedicated fresh-socket retries.
class ThumbnailHttpClient {
  static final ThumbnailHttpClient instance = ThumbnailHttpClient();

  static const int maxDiskCacheBytes = 50 * 1024 * 1024;
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');
  static final HttpClient _sharedDartIoClient = HttpClient()
    ..autoUncompress = true
    ..idleTimeout = const Duration(seconds: 10)
    ..connectionTimeout = const Duration(seconds: 5);

  http.Client? _httpClient;
  bool _initialized = false;

  ThumbnailHttpClient({http.Client? httpClient}) : _httpClient = httpClient;

  bool get usesCronet => _httpClient != null;

  Future<String> _resolveCacheDirPath() async {
    try {
      final path = await _deviceChannel.invokeMethod<String>('getCacheDir');
      if (path != null && path.isNotEmpty) return path;
    } catch (e) {
      LogService.instance.log('[IMG] getCacheDir failed ($e); using temp dir');
    }
    return Directory.systemTemp.path;
  }

  /// Initializes Cronet with a bounded on-disk cache on Android.
  ///
  /// Safe to call multiple times; falls back silently to `dart:io` if Play
  /// Services Cronet is unavailable.
  Future<void> initialize({String? cacheDirectoryPath}) async {
    if (_initialized || _httpClient != null) return;
    _initialized = true;
    if (kIsWeb || !Platform.isAndroid) return;

    try {
      final baseDir = cacheDirectoryPath ?? await _resolveCacheDirPath();
      final cacheDir = Directory('$baseDir/thumbnail_cronet_cache');
      if (!cacheDir.existsSync()) {
        cacheDir.createSync(recursive: true);
      }
      final engine = CronetEngine.build(
        enableQuic: true,
        enableHttp2: true,
        enableBrotli: true,
        cacheMode: CacheMode.disk,
        cacheMaxSize: maxDiskCacheBytes,
        storagePath: cacheDir.path,
        quicHints: const <(String, int, int)>[
          ('i.ytimg.com', 443, 443),
          ('yt3.ggpht.com', 443, 443),
        ],
      );
      _httpClient = CronetClient.fromCronetEngine(engine, closeEngine: true);
      LogService.instance.log('[IMG] Thumbnail HTTP client: Cronet (QUIC+H2, 50MB disk cache)');
    } catch (e) {
      LogService.instance.log('[IMG] Cronet unavailable ($e); using dart:io HttpClient');
    }
  }

  Future<Uint8List> fetchBytes(
    Uri uri, {
    required Duration timeout,
    required bool freshConnection,
    void Function(int cumulative, int? total)? onProgress,
  }) {
    HttpClient? overridden;
    assert(() {
      if (debugNetworkImageHttpClientProvider != null) {
        overridden = debugNetworkImageHttpClientProvider!();
      }
      return true;
    }());
    if (overridden != null) {
      return _fetchWithDartIo(
        uri,
        client: overridden!,
        owned: false,
        timeout: timeout,
        freshConnection: freshConnection,
        onProgress: onProgress,
      );
    }

    final client = _httpClient;
    if (client != null) {
      return _fetchWithHttpClient(client, uri, timeout: timeout, onProgress: onProgress);
    }

    if (freshConnection) {
      // Dedicated client bypasses _sharedDartIoClient's idle keep-alive pool.
      final retryClient = HttpClient()
        ..autoUncompress = true
        ..idleTimeout = Duration.zero
        ..connectionTimeout = timeout;
      return _fetchWithDartIo(
        uri,
        client: retryClient,
        owned: true,
        timeout: timeout,
        freshConnection: true,
        onProgress: onProgress,
      );
    }

    return _fetchWithDartIo(
      uri,
      client: _sharedDartIoClient,
      owned: false,
      timeout: timeout,
      freshConnection: false,
      onProgress: onProgress,
    );
  }

  Future<Uint8List> _fetchWithHttpClient(
    http.Client client,
    Uri uri, {
    required Duration timeout,
    void Function(int cumulative, int? total)? onProgress,
  }) async {
    final abortTrigger = Completer<void>();
    StreamIterator<List<int>>? iterator;
    final guard = _AttemptTimeout(
      timeout,
      onExpire: (_) {
        if (!abortTrigger.isCompleted) abortTrigger.complete();
        if (iterator != null) {
          unawaited(iterator.cancel().catchError((_) {}));
        }
      },
    );

    try {
      final request = http.AbortableRequest('GET', uri, abortTrigger: abortTrigger.future);
      final response = await guard.race(client.send(request));
      if (response.statusCode != HttpStatus.ok) {
        unawaited(response.stream.drain<void>().catchError((_) {}));
        throw NetworkImageLoadException(statusCode: response.statusCode, uri: uri);
      }

      iterator = StreamIterator<List<int>>(response.stream);
      final bytes = await _readAllBytes(
        iterator,
        guard: guard,
        expectedTotal: response.contentLength,
        onProgress: onProgress,
      );
      guard.cancel();
      if (bytes.isEmpty) {
        throw Exception('NetworkImage is an empty file: $uri');
      }
      return bytes;
    } finally {
      guard.cancel();
      if (!guard.timedOut && iterator != null) {
        try {
          await iterator.cancel();
        } catch (_) {
          // Stream may already be closed or aborted on error.
        }
      }
    }
  }

  Future<Uint8List> _fetchWithDartIo(
    Uri uri, {
    required HttpClient client,
    required bool owned,
    required Duration timeout,
    required bool freshConnection,
    void Function(int cumulative, int? total)? onProgress,
  }) async {
    HttpClientRequest? request;
    StreamIterator<List<int>>? iterator;
    var failed = false;
    final guard = _AttemptTimeout(
      timeout,
      onExpire: (timeoutError) {
        // abort() only tears down before response headers arrive; iterator.cancel()
        // handles stalled mid-body reads.
        request?.abort(timeoutError);
        if (iterator != null) {
          unawaited(iterator.cancel().catchError((_) {}));
        }
      },
    );

    try {
      final requestFuture = client.getUrl(uri);
      unawaited(
        requestFuture
            .then<void>((req) {
              if (guard.timedOut) req.abort(guard.error);
            })
            .catchError((_) {}),
      );
      final req = await guard.race(requestFuture);
      request = req;
      if (freshConnection) {
        req.persistentConnection = false;
        req.headers.set(HttpHeaders.connectionHeader, 'close');
      }
      final response = await guard.race(req.close());
      if (response.statusCode != HttpStatus.ok) {
        unawaited(response.drain<void>().catchError((_) {}));
        throw NetworkImageLoadException(statusCode: response.statusCode, uri: uri);
      }

      iterator = StreamIterator<List<int>>(response);
      final expectedTotal = response.contentLength >= 0 ? response.contentLength : null;
      final bytes = await _readAllBytes(
        iterator,
        guard: guard,
        expectedTotal: expectedTotal,
        onProgress: onProgress,
      );
      guard.cancel();
      if (bytes.isEmpty) {
        throw Exception('NetworkImage is an empty file: $uri');
      }
      return bytes;
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      guard.cancel();
      if (!guard.timedOut && iterator != null) {
        try {
          await iterator.cancel();
        } catch (_) {
          // Stream may already be closed or aborted on error.
        }
      }
      if (owned) {
        client.close(force: guard.timedOut || failed);
      }
    }
  }

  Future<Uint8List> _readAllBytes(
    StreamIterator<List<int>> iterator, {
    required _AttemptTimeout guard,
    required int? expectedTotal,
    void Function(int cumulative, int? total)? onProgress,
  }) async {
    final builder = BytesBuilder(copy: false);
    var cumulative = 0;
    while (await guard.race(iterator.moveNext())) {
      if (guard.timedOut) throw guard.error;
      final chunk = iterator.current;
      builder.add(chunk);
      cumulative += chunk.length;
      onProgress?.call(cumulative, expectedTotal);
    }
    if (guard.timedOut) throw guard.error;
    return builder.takeBytes();
  }
}

/// Enforces a single per-attempt deadline without allocating per-chunk listeners.
class _AttemptTimeout {
  final TimeoutException error;
  bool timedOut = false;
  VoidCallback? _onWaiterTimeout;
  late final Timer _timer;

  _AttemptTimeout(Duration timeout, {required void Function(TimeoutException error) onExpire})
    : error = TimeoutException(
        'Thumbnail request timed out after ${timeout.inMilliseconds}ms',
        timeout,
      ) {
    _timer = Timer(timeout, () {
      timedOut = true;
      final cb = _onWaiterTimeout;
      _onWaiterTimeout = null;
      cb?.call();
      onExpire(error);
    });
  }

  Future<T> race<T>(Future<T> future) {
    if (timedOut) {
      unawaited(future.then<void>((_) {}).catchError((_) {}));
      return Future<T>.error(error);
    }
    final completer = Completer<T>();
    _onWaiterTimeout = () {
      if (!completer.isCompleted) completer.completeError(error);
    };
    future.then(
      (value) {
        _onWaiterTimeout = null;
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object err, StackTrace stack) {
        _onWaiterTimeout = null;
        if (!completer.isCompleted) completer.completeError(err, stack);
      },
    );
    return completer.future;
  }

  void cancel() {
    _timer.cancel();
    _onWaiterTimeout = null;
  }
}
