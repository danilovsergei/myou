import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/painting.dart' show debugNetworkImageHttpClientProvider;
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/services/log_service.dart';
import 'package:myou_client/ui/resilient_network_image.dart';

// Valid 1x1 transparent PNG.
final List<int> _kPng1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

typedef _MockResponseSpec = ({
  int statusCode,
  Object? error,
  List<int>? bytes,
  HttpClientResponse? response,
  Future<HttpClientResponse>? pendingResponse,
  Future<HttpClientRequest>? pendingRequest,
});

_MockResponseSpec _okPng() => (
  statusCode: 200,
  error: null,
  bytes: _kPng1x1,
  response: null,
  pendingResponse: null,
  pendingRequest: null,
);

_MockResponseSpec _httpStatus(int code) => (
  statusCode: code,
  error: null,
  bytes: const <int>[],
  response: null,
  pendingResponse: null,
  pendingRequest: null,
);

_MockResponseSpec _socketReset() => (
  statusCode: 0,
  error: const SocketException('Connection reset by peer'),
  bytes: null,
  response: null,
  pendingResponse: null,
  pendingRequest: null,
);

class _FakeHttpClient implements HttpClient {
  final _MockResponseSpec Function(Uri uri, int attemptIndex) _handler;
  final List<Uri> requests = <Uri>[];
  final List<_FakeHttpClientRequest> recordedRequests = <_FakeHttpClientRequest>[];
  final Map<String, int> _counts = <String, int>{};

  @override
  bool autoUncompress = true;
  @override
  Duration? connectionTimeout;
  @override
  Duration idleTimeout = const Duration(seconds: 15);
  @override
  int? maxConnectionsPerHost;
  @override
  String? userAgent;

  _FakeHttpClient(this._handler);

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url);
    final key = url.toString();
    final idx = _counts[key] ?? 0;
    _counts[key] = idx + 1;
    final spec = _handler(url, idx);
    if (spec.pendingRequest != null) {
      return spec.pendingRequest!;
    }
    final req = _FakeHttpClientRequest(url, spec);
    recordedRequests.add(req);
    return Future<HttpClientRequest>.value(req);
  }

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpHeaders implements HttpHeaders {
  final Map<String, String> values = <String, String>{};

  @override
  void add(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    values[name.toLowerCase()] = value.toString();
  }

  @override
  String? value(String name) => values[name.toLowerCase()];

  @override
  List<String>? operator [](String name) {
    final v = values[name.toLowerCase()];
    return v == null ? null : <String>[v];
  }

  @override
  void forEach(void Function(String name, List<String> values) action) {
    values.forEach((key, value) => action(key, <String>[value]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  @override
  final Uri uri;
  final _MockResponseSpec? _spec;
  final _FakeHttpHeaders recordedHeaders = _FakeHttpHeaders();
  bool aborted = false;
  @override
  bool followRedirects = true;
  @override
  int maxRedirects = 5;
  @override
  int contentLength = -1;
  @override
  bool persistentConnection = true;

  _FakeHttpClientRequest(this.uri, [this._spec]);

  @override
  HttpHeaders get headers => recordedHeaders;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    aborted = true;
  }

  @override
  Future<HttpClientResponse> close() async {
    final spec = _spec;
    if (spec == null) {
      return Completer<HttpClientResponse>().future;
    }
    if (spec.pendingResponse != null) {
      return spec.pendingResponse!;
    }
    if (spec.error != null) {
      throw spec.error!;
    }
    return spec.response ?? _FakeHttpClientResponse(spec.statusCode, spec.bytes ?? _kPng1x1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse extends Stream<List<int>> implements HttpClientResponse {
  @override
  final int statusCode;
  final StreamController<List<int>>? _stallingController;
  final List<int> _bytes;
  bool streamCancelled = false;
  @override
  final HttpHeaders headers = _FakeHttpHeaders();

  _FakeHttpClientResponse(this.statusCode, this._bytes) : _stallingController = null;

  _FakeHttpClientResponse.stalling()
    : statusCode = HttpStatus.ok,
      _bytes = const <int>[],
      _stallingController = StreamController<List<int>>() {
    _stallingController?.onCancel = () {
      streamCancelled = true;
    };
  }

  @override
  int get contentLength => _stallingController != null ? -1 : _bytes.length;
  @override
  HttpClientResponseCompressionState get compressionState =>
      HttpClientResponseCompressionState.notCompressed;
  @override
  bool get isRedirect => false;
  @override
  bool get persistentConnection => false;
  @override
  String get reasonPhrase => statusCode == 200 ? 'OK' : 'Error';
  @override
  List<RedirectInfo> get redirects => const <RedirectInfo>[];

  Future<void> dispose() async {
    final controller = _stallingController;
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) {
    final stream = _stallingController?.stream ?? Stream<List<int>>.value(_bytes);
    return stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _pumpFrames(WidgetTester tester, {int count = 4}) async {
  for (var i = 0; i < count; i++) {
    await tester.pump();
  }
}

Future<void> _withMockImageHttp(
  _MockResponseSpec Function(Uri uri, int attemptIndex) handler,
  Future<void> Function(_FakeHttpClient client) body,
) async {
  final client = _FakeHttpClient(handler);
  debugNetworkImageHttpClientProvider = () => client;
  try {
    await body(client);
  } finally {
    debugNetworkImageHttpClientProvider = null;
  }
}

void main() {
  setUp(() {
    LogService.instance.resetForTesting();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  tearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  group('youtubeFallbackThumbnailUrl', () {
    test('derives hqdefault.jpg from standard i.ytimg.com thumbnail URL with query params', () {
      expect(
        youtubeFallbackThumbnailUrl(
          'https://i.ytimg.com/vi/rprFzw9jhhc/hq720.jpg?sqp=-oaymwEcCNAFEJQDSFXyq4qpAw4IARUAAIhCGAFwAcABBg==',
        ),
        'https://i.ytimg.com/vi/rprFzw9jhhc/hqdefault.jpg',
      );
    });

    test('derives hqdefault.jpg from vi_lc localized thumbnail URL', () {
      expect(
        youtubeFallbackThumbnailUrl(
          'https://i.ytimg.com/vi_lc/dQw4w9WgXcQ/hq720_en.jpg?sqp=abc&rs=xyz',
        ),
        'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
      );
    });

    test('derives hqdefault.jpg from vi_webp thumbnail URL', () {
      expect(
        youtubeFallbackThumbnailUrl(
          'https://i.ytimg.com/vi_webp/dQw4w9WgXcQ/sddefault.webp?sqp=abc',
        ),
        'https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg',
      );
    });

    test('uses explicit videoId when URL is non-YouTube', () {
      expect(
        youtubeFallbackThumbnailUrl('https://example.com/custom-thumb.jpg', videoId: 'rprFzw9jhhc'),
        'https://i.ytimg.com/vi/rprFzw9jhhc/hqdefault.jpg',
      );
    });

    test('returns null when URL is already hqdefault.jpg or non-YouTube without videoId', () {
      expect(
        youtubeFallbackThumbnailUrl('https://i.ytimg.com/vi/rprFzw9jhhc/hqdefault.jpg'),
        isNull,
      );
      expect(youtubeFallbackThumbnailUrl('https://yt3.ggpht.com/avatar=s88-c'), isNull);
      expect(youtubeFallbackThumbnailUrl(''), isNull);
    });
  });

  group('isTransientImageError', () {
    test('classifies permanent HTTP and URL errors as non-transient and others as transient', () {
      final dummyUri = Uri.parse('https://i.ytimg.com/vi/abc12345678/hq720.jpg');
      for (final code in const <int>[400, 401, 403, 404, 410]) {
        expect(
          isTransientImageError(NetworkImageLoadException(statusCode: code, uri: dummyUri)),
          isFalse,
          reason: 'HTTP $code should not trigger retries',
        );
      }
      expect(isTransientImageError(ArgumentError('invalid url')), isFalse);
      expect(isTransientImageError(UnsupportedError('unsupported scheme')), isFalse);
      for (final code in const <int>[408, 429, 500, 502, 503, 504]) {
        expect(
          isTransientImageError(NetworkImageLoadException(statusCode: code, uri: dummyUri)),
          isTrue,
          reason: 'HTTP $code should trigger retries',
        );
      }
      expect(isTransientImageError(const SocketException('Connection reset by peer')), isTrue);
      expect(isTransientImageError(TimeoutException('timed out')), isTrue);
      expect(isTransientImageError(const HttpException('broken pipe')), isTrue);
    });
  });

  group('ResilientNetworkImage', () {
    testWidgets('retries transient socket resets with backoff, logs [IMG], and loads image', (
      tester,
    ) async {
      const url = 'https://i.ytimg.com/vi/rprFzw9jhhc/hq720.jpg?sqp=secret';
      await _withMockImageHttp((uri, idx) => idx < 2 ? _socketReset() : _okPng(), (client) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: url,
              fallbackUrl: youtubeFallbackThumbnailUrl(url),
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
        expect(client.requests.length, 1);
        expect(find.byKey(const Key('fallback')), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 399));
        expect(client.requests.length, 1);

        await tester.pump(const Duration(milliseconds: 1));
        await _pumpFrames(tester);
        expect(client.requests.length, 2);

        await tester.pump(ResilientNetworkImage.defaultRetryDelays[1]);
        await _pumpFrames(tester);
        expect(client.requests.length, 3);
        expect(find.byKey(const Key('fallback')), findsNothing);
        expect(find.byType(Image), findsOneWidget);
      });

      final logs = LogService.instance.logs.map((e) => e.message).toList();
      expect(logs.any((m) => m.startsWith('[IMG]')), isTrue);
      expect(logs.any((m) => m.contains('sqp=secret')), isFalse);
    });

    testWidgets('switches immediately to hqdefault.jpg on HTTP 404 without retrying', (
      tester,
    ) async {
      const primary = 'https://i.ytimg.com/vi/rprFzw9jhhc/hq720.jpg?sqp=abc';
      const fallback = 'https://i.ytimg.com/vi/rprFzw9jhhc/hqdefault.jpg';
      await _withMockImageHttp(
        (uri, idx) => uri.toString() == primary ? _httpStatus(404) : _okPng(),
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: primary,
                fallbackUrl: fallback,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester, count: 6);
          expect(client.requests.map((u) => u.toString()).toList(), <String>[primary, fallback]);
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);
        },
      );
    });

    testWidgets('renders fallback immediately on HTTP 400 and never retries', (tester) async {
      const url = 'https://yt3.ggpht.com/avatar=s88';
      await _withMockImageHttp((uri, idx) => _httpStatus(400), (client) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: url,
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
        expect(client.requests.length, 1);
        expect(find.byKey(const Key('fallback')), findsOneWidget);

        await tester.pump(const Duration(seconds: 5));
        expect(client.requests.length, 1);
      });
    });

    testWidgets('gives up after retry exhaustion, logs [IMG] Giving up, and renders fallback', (
      tester,
    ) async {
      const url = 'https://yt3.ggpht.com/avatar-fail=s88';
      await _withMockImageHttp((uri, idx) => _socketReset(), (client) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: url,
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
        for (final delay in ResilientNetworkImage.defaultRetryDelays) {
          await tester.pump(delay);
          await _pumpFrames(tester);
        }

        expect(client.requests.length, 1 + ResilientNetworkImage.defaultRetryDelays.length);
        expect(find.byKey(const Key('fallback')), findsOneWidget);
      });

      final logs = LogService.instance.logs.map((e) => e.message).toList();
      expect(logs.any((m) => m.startsWith('[IMG] Giving up')), isTrue);
    });

    testWidgets('cancels pending retry timer cleanly on dispose', (tester) async {
      const url = 'https://i.ytimg.com/vi/dispose12345/hq720.jpg';
      await _withMockImageHttp((uri, idx) => _socketReset(), (client) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: url,
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
        expect(client.requests.length, 1);

        await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
        await tester.pump(const Duration(seconds: 5));
        expect(client.requests.length, 1);
      });
    });

    testWidgets('resets state and cancels pending retry when URL changes', (tester) async {
      const firstUrl = 'https://i.ytimg.com/vi/first123456/hq720.jpg';
      const secondUrl = 'https://i.ytimg.com/vi/second12345/hq720.jpg';
      await _withMockImageHttp(
        (uri, idx) => uri.toString() == firstUrl ? _socketReset() : _okPng(),
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: firstUrl,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester);
          expect(client.requests.length, 1);

          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: secondUrl,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester);
          expect(client.requests.map((u) => u.toString()).toList(), <String>[firstUrl, secondUrl]);
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);

          await tester.pump(const Duration(seconds: 5));
          expect(client.requests.length, 2);
        },
      );
    });

    testWidgets('does not evict sibling cached image when delayed retry timer fires', (
      tester,
    ) async {
      const sharedUrl = 'https://yt3.ggpht.com/shared-avatar=s88';
      await _withMockImageHttp((uri, idx) => idx < 2 ? _socketReset() : _okPng(), (client) async {
        Widget buildPair({required bool includeSecond}) {
          return MaterialApp(
            home: Row(
              children: <Widget>[
                ResilientNetworkImage(
                  key: const Key('first'),
                  url: sharedUrl,
                  fallbackBuilder: (_) => const Text('F1', key: Key('f1')),
                ),
                if (includeSecond)
                  ResilientNetworkImage(
                    key: const Key('second'),
                    url: sharedUrl,
                    fallbackBuilder: (_) => const Text('F2', key: Key('f2')),
                  ),
              ],
            ),
          );
        }

        await tester.pumpWidget(buildPair(includeSecond: false));
        await _pumpFrames(tester);
        expect(client.requests.length, 1);

        await tester.pump(const Duration(milliseconds: 100));
        await tester.pumpWidget(buildPair(includeSecond: true));
        await _pumpFrames(tester);
        expect(client.requests.length, 2);

        await tester.pump(const Duration(milliseconds: 300));
        await _pumpFrames(tester);
        expect(client.requests.length, 3);
        expect(find.byKey(const Key('f1')), findsNothing);

        await tester.pump(const Duration(milliseconds: 100));
        await _pumpFrames(tester);
        expect(client.requests.length, 3);
        expect(find.byKey(const Key('f2')), findsNothing);
        expect(find.byType(Image), findsNWidgets(2));
      });
    });

    testWidgets('exhausts primary retries, switches to fallback, and retries fallback to give-up', (
      tester,
    ) async {
      const primary = 'https://i.ytimg.com/vi/exhaust12345/hq720.jpg?sqp=secret';
      const fallback = 'https://i.ytimg.com/vi/exhaust12345/hqdefault.jpg';
      await _withMockImageHttp((uri, idx) => _socketReset(), (client) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: primary,
              fallbackUrl: fallback,
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
        for (final delay in ResilientNetworkImage.defaultRetryDelays) {
          await tester.pump(delay);
          await _pumpFrames(tester);
        }
        for (final delay in ResilientNetworkImage.defaultRetryDelays) {
          await tester.pump(delay);
          await _pumpFrames(tester);
        }

        final primaryCount = client.requests.where((u) => u.toString() == primary).length;
        final fallbackCount = client.requests.where((u) => u.toString() == fallback).length;
        expect(primaryCount, 1 + ResilientNetworkImage.defaultRetryDelays.length);
        expect(fallbackCount, 1 + ResilientNetworkImage.defaultRetryDelays.length);
        expect(find.byKey(const Key('fallback')), findsOneWidget);
      });

      final logs = LogService.instance.logs.map((e) => e.message).toList();
      expect(logs.any((m) => m.contains('falling back to $fallback')), isTrue);
      expect(logs.any((m) => m.startsWith('[IMG] Giving up')), isTrue);
      expect(logs.any((m) => m.contains('sqp=secret')), isFalse);
      expect(logs.length, 4);
    });

    testWidgets('sanitizes scheme-relative URLs in [IMG] logs', (tester) async {
      const malformedUrl = '//i.ytimg.com/vi/bad12345678/hq720.jpg?sqp=leak';
      await _withMockImageHttp((uri, idx) => _httpStatus(400), (_) async {
        await tester.pumpWidget(
          MaterialApp(
            home: ResilientNetworkImage(
              url: malformedUrl,
              fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
            ),
          ),
        );

        await _pumpFrames(tester);
      });

      final logs = LogService.instance.logs.map((e) => e.message).toList();
      expect(logs.any((m) => m.contains('<invalid-url>')), isTrue);
      expect(logs.any((m) => m.contains('sqp=leak')), isFalse);
    });

    testWidgets('retries when fallbackUrl arrives after primary was exhausted', (tester) async {
      const primary = 'https://i.ytimg.com/vi/latefb12345/hq720.jpg';
      const fallback = 'https://i.ytimg.com/vi/latefb12345/hqdefault.jpg';
      await _withMockImageHttp(
        (uri, idx) => uri.toString() == primary ? _httpStatus(404) : _okPng(),
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: primary,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );
          await _pumpFrames(tester);
          expect(find.byKey(const Key('fallback')), findsOneWidget);

          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: primary,
                fallbackUrl: fallback,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );
          await _pumpFrames(tester);
          expect(client.requests.map((u) => u.toString()).toList(), <String>[primary, fallback]);
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);
        },
      );
    });

    testWidgets('times out hung request.close() fast and retries immediately on fresh socket', (
      tester,
    ) async {
      const url = 'https://i.ytimg.com/vi/JUx1scg8UfY/hq720.jpg';
      await _withMockImageHttp(
        (uri, idx) => idx == 0
            ? (
                statusCode: 0,
                error: null,
                bytes: null,
                response: null,
                pendingResponse: Completer<HttpClientResponse>().future,
                pendingRequest: null,
              )
            : _okPng(),
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: url,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester);
          expect(client.recordedRequests.length, 1);
          expect(client.recordedRequests[0].aborted, isFalse);

          await tester.pump(ResilientNetworkImage.attemptTimeouts[0]);
          await tester.pump(Duration.zero);
          await _pumpFrames(tester);

          expect(client.recordedRequests[0].aborted, isTrue);
          expect(client.recordedRequests.length, 2);
          expect(client.recordedRequests[1].persistentConnection, isFalse);
          expect(
            client.recordedRequests[1].recordedHeaders.values[HttpHeaders.connectionHeader],
            'close',
          );
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);
        },
      );

      final logs = LogService.instance.logs.map((e) => e.message).toList();
      expect(logs.any((m) => m.contains('[IMG] Transient error (TimeoutException)')), isTrue);
      expect(logs.any((m) => m.contains('immediately')), isTrue);
    });

    testWidgets('times out stalled response body stream, cancels stream, and retries fresh', (
      tester,
    ) async {
      const url = 'https://i.ytimg.com/vi/stalledbody1/hq720.jpg';
      final stalledResponse = _FakeHttpClientResponse.stalling();
      try {
        await _withMockImageHttp(
          (uri, idx) => idx == 0
              ? (
                  statusCode: 200,
                  error: null,
                  bytes: null,
                  response: stalledResponse,
                  pendingResponse: null,
                  pendingRequest: null,
                )
              : _okPng(),
          (client) async {
            await tester.pumpWidget(
              MaterialApp(
                home: ResilientNetworkImage(
                  url: url,
                  fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
                ),
              ),
            );

            await _pumpFrames(tester);
            expect(client.recordedRequests.length, 1);
            expect(stalledResponse.streamCancelled, isFalse);

            await tester.pump(ResilientNetworkImage.attemptTimeouts[0]);
            await _pumpFrames(tester);
            await tester.pump(Duration.zero);
            await _pumpFrames(tester);

            expect(stalledResponse.streamCancelled, isTrue);
            expect(client.recordedRequests.length, 2);
            expect(client.recordedRequests[1].persistentConnection, isFalse);
            expect(find.byKey(const Key('fallback')), findsNothing);
            expect(find.byType(Image), findsOneWidget);
          },
        );
      } finally {
        unawaited(stalledResponse.dispose());
      }
    });

    testWidgets('escalates timeout on retry so a slower 1800ms mobile load succeeds', (
      tester,
    ) async {
      const url = 'https://i.ytimg.com/vi/slowmobile12/hq720.jpg';
      await _withMockImageHttp(
        (uri, idx) {
          if (idx == 0) {
            return (
              statusCode: 0,
              error: null,
              bytes: null,
              response: null,
              pendingResponse: Completer<HttpClientResponse>().future,
              pendingRequest: null,
            );
          }
          final completer = Completer<HttpClientResponse>();
          Timer(const Duration(milliseconds: 1800), () {
            if (!completer.isCompleted) {
              completer.complete(_FakeHttpClientResponse(200, _kPng1x1));
            }
          });
          return (
            statusCode: 0,
            error: null,
            bytes: null,
            response: null,
            pendingResponse: completer.future,
            pendingRequest: null,
          );
        },
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: url,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester);
          expect(client.recordedRequests.length, 1);

          await tester.pump(ResilientNetworkImage.attemptTimeouts[0]);
          await tester.pump(Duration.zero);
          await _pumpFrames(tester);
          expect(client.recordedRequests.length, 2);
          expect(find.byType(Image), findsOneWidget);

          await tester.pump(const Duration(milliseconds: 1800));
          await _pumpFrames(tester);
          expect(client.recordedRequests.length, 2);
          expect(client.recordedRequests[1].aborted, isFalse);
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);
        },
      );
    });

    testWidgets('aborts late-resolving hung getUrl() request and retries immediately', (
      tester,
    ) async {
      const url = 'https://i.ytimg.com/vi/hunggeturl12/hq720.jpg';
      final lateGetUrl = Completer<HttpClientRequest>();
      final lateRequest = _FakeHttpClientRequest(Uri.parse(url));
      await _withMockImageHttp(
        (uri, idx) => idx == 0
            ? (
                statusCode: 0,
                error: null,
                bytes: null,
                response: null,
                pendingResponse: null,
                pendingRequest: lateGetUrl.future,
              )
            : _okPng(),
        (client) async {
          await tester.pumpWidget(
            MaterialApp(
              home: ResilientNetworkImage(
                url: url,
                fallbackBuilder: (_) => const Text('FALLBACK', key: Key('fallback')),
              ),
            ),
          );

          await _pumpFrames(tester);
          expect(client.requests.length, 1);

          await tester.pump(ResilientNetworkImage.attemptTimeouts[0]);
          await tester.pump(Duration.zero);
          await _pumpFrames(tester);
          expect(client.requests.length, 2);
          expect(lateRequest.aborted, isFalse);

          lateGetUrl.complete(lateRequest);
          await _pumpFrames(tester);
          expect(lateRequest.aborted, isTrue);
          expect(find.byKey(const Key('fallback')), findsNothing);
          expect(find.byType(Image), findsOneWidget);
        },
      );
    });
  });
}
