import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart' show NetworkImageLoadException;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:myou_client/services/thumbnail_http_client.dart';

final List<int> _kPng1x1 = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

class _FakeHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) _handler;
  http.BaseRequest? lastRequest;

  _FakeHttpClient(this._handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    lastRequest = request;
    return _handler(request);
  }
}

void main() {
  group('ThumbnailHttpClient (http.Client / Cronet path)', () {
    test('returns response bytes and reports download progress', () async {
      final chunkA = _kPng1x1.sublist(0, 10);
      final chunkB = _kPng1x1.sublist(10);
      final client = ThumbnailHttpClient(
        httpClient: _FakeHttpClient((request) async {
          return http.StreamedResponse(
            Stream<List<int>>.fromIterable(<List<int>>[chunkA, chunkB]),
            HttpStatus.ok,
            contentLength: _kPng1x1.length,
          );
        }),
      );

      final progress = <(int, int?)>[];
      final bytes = await client.fetchBytes(
        Uri.parse('https://i.ytimg.com/vi/abc12345678/hqdefault.jpg'),
        timeout: const Duration(seconds: 2),
        freshConnection: false,
        onProgress: (cumulative, total) => progress.add((cumulative, total)),
      );

      expect(client.usesCronet, isTrue);
      expect(bytes, equals(_kPng1x1));
      expect(progress, <(int, int?)>[(10, _kPng1x1.length), (_kPng1x1.length, _kPng1x1.length)]);
    });

    test('drains stream and throws NetworkImageLoadException on non-200 status', () async {
      final controller = StreamController<List<int>>();
      final drained = Completer<void>();
      controller.onListen = () {
        controller.add(<int>[1, 2, 3]);
        unawaited(
          controller.close().whenComplete(() {
            if (!drained.isCompleted) drained.complete();
          }),
        );
      };

      final client = ThumbnailHttpClient(
        httpClient: _FakeHttpClient((_) async {
          return http.StreamedResponse(controller.stream, HttpStatus.notFound);
        }),
      );

      await expectLater(
        client.fetchBytes(
          Uri.parse('https://i.ytimg.com/vi/missing1234/hq720.jpg'),
          timeout: const Duration(seconds: 2),
          freshConnection: false,
        ),
        throwsA(isA<NetworkImageLoadException>().having((e) => e.statusCode, 'statusCode', 404)),
      );
      await drained.future;
    });

    test('times out hung send() and completes AbortableRequest.abortTrigger', () async {
      final fake = _FakeHttpClient((_) => Completer<http.StreamedResponse>().future);
      final client = ThumbnailHttpClient(httpClient: fake);

      await expectLater(
        client.fetchBytes(
          Uri.parse('https://i.ytimg.com/vi/hungsend123/hq720.jpg'),
          timeout: const Duration(milliseconds: 50),
          freshConnection: false,
        ),
        throwsA(isA<TimeoutException>()),
      );

      final abortable = fake.lastRequest! as http.AbortableRequest;
      var aborted = false;
      await abortable.abortTrigger!.then((_) => aborted = true);
      expect(aborted, isTrue);
    });

    test('times out stalled response body stream, cancels stream, and triggers abort', () async {
      final controller = StreamController<List<int>>();
      var streamCancelled = false;
      controller.onCancel = () {
        streamCancelled = true;
      };
      final fake = _FakeHttpClient((_) async {
        return http.StreamedResponse(controller.stream, HttpStatus.ok);
      });
      final client = ThumbnailHttpClient(httpClient: fake);

      try {
        await expectLater(
          client.fetchBytes(
            Uri.parse('https://i.ytimg.com/vi/stallbody12/hq720.jpg'),
            timeout: const Duration(milliseconds: 50),
            freshConnection: false,
          ),
          throwsA(isA<TimeoutException>()),
        );
      } finally {
        if (!controller.isClosed) unawaited(controller.close());
      }

      expect(streamCancelled, isTrue);
      final abortable = fake.lastRequest! as http.AbortableRequest;
      var aborted = false;
      await abortable.abortTrigger!.then((_) => aborted = true);
      expect(aborted, isTrue);
    });

    test('throws Exception on empty 200 body', () async {
      final client = ThumbnailHttpClient(
        httpClient: _FakeHttpClient((_) async {
          return http.StreamedResponse(const Stream<List<int>>.empty(), HttpStatus.ok);
        }),
      );

      await expectLater(
        client.fetchBytes(
          Uri.parse('https://i.ytimg.com/vi/emptybody12/hq720.jpg'),
          timeout: const Duration(seconds: 2),
          freshConnection: false,
        ),
        throwsA(isA<Exception>()),
      );
    });
  });

  group('ThumbnailHttpClient (dart:io fallback)', () {
    test('uses a fresh TCP socket on retry instead of reusing idle keep-alive pool', () async {
      final remotePorts = <int>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));

      server.listen((request) async {
        final port = request.connectionInfo?.remotePort;
        if (port != null) remotePorts.add(port);
        if (remotePorts.length == 1) {
          request.response.statusCode = HttpStatus.internalServerError;
          request.response.persistentConnection = true;
          request.response.contentLength = 0;
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.ok;
        request.response.headers.contentType = ContentType('image', 'png');
        request.response.contentLength = _kPng1x1.length;
        request.response.add(_kPng1x1);
        await request.response.close();
      });

      final client = ThumbnailHttpClient();
      final uri = Uri.parse('http://127.0.0.1:${server.port}/thumb.jpg');

      await expectLater(
        client.fetchBytes(uri, timeout: const Duration(seconds: 2), freshConnection: false),
        throwsA(isA<NetworkImageLoadException>().having((e) => e.statusCode, 'statusCode', 500)),
      );

      final bytes = await client.fetchBytes(
        uri,
        timeout: const Duration(seconds: 2),
        freshConnection: true,
      );

      expect(bytes, equals(_kPng1x1));
      expect(remotePorts.length, 2);
      expect(remotePorts[1], isNot(equals(remotePorts[0])));
    });
  });
}
