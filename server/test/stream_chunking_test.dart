import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeRunner implements YtDlpRunner {
  int manifestCalls = 0;
  Map<String, dynamic> Function(String videoId, int callIndex)? manifestBuilder;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    manifestCalls++;
    return manifestBuilder!(videoId, manifestCalls);
  }
}

void main() {
  group('MyouProxyServer chunked upstream streaming and stall recovery', () {
    late HttpServer upstream;
    late int upstreamPort;
    late _FakeRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    // 35 bytes (not divisible by chunk size 10)
    final payload = utf8.encode('0123456789abcdefghijklmnopqrstuvwxy');
    late List<String> seenRangeHeaders;
    late List<String> seenQueries;
    late void Function(HttpRequest req, String? rangeHeader, int reqIndex)? customHandler;
    int reqCount = 0;

    setUp(() async {
      seenRangeHeaders = [];
      seenQueries = [];
      customHandler = null;
      reqCount = 0;

      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstreamPort = upstream.port;
      upstream.listen((req) async {
        reqCount++;
        final idx = reqCount;
        final rangeHeader = req.headers.value('range');
        seenRangeHeaders.add(rangeHeader ?? 'none');
        seenQueries.add(req.uri.query);

        final handler = customHandler;
        if (handler != null) {
          handler(req, rangeHeader, idx);
          return;
        }

        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
          final spec = rangeHeader.substring('bytes='.length).split('-');
          final start = int.parse(spec[0]);
          final rawEnd = spec[1].isEmpty ? payload.length - 1 : int.parse(spec[1]);
          if (start >= payload.length) {
            req.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
            req.response.headers.set('content-range', 'bytes */${payload.length}');
            await req.response.close();
            return;
          }
          final end = rawEnd >= payload.length ? payload.length - 1 : rawEnd;
          final slice = payload.sublist(start, end + 1);
          req.response.statusCode = HttpStatus.partialContent;
          req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
          req.response.headers.set('content-length', slice.length.toString());
          if (req.method != 'HEAD') {
            req.response.add(slice);
          }
        } else {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set('content-length', payload.length.toString());
          if (req.method != 'HEAD') {
            req.response.add(payload);
          }
        }
        await req.response.close();
      });

      runner = _FakeRunner()
        ..manifestBuilder = (videoId, callIndex) => {
              'id': videoId,
              'is_live': false,
              'duration': 60,
              'formats': [
                {
                  'format_id': '136',
                  'height': 720,
                  'vcodec': 'avc1.64001F',
                  'acodec': 'none',
                  'protocol': 'https',
                  'filesize': payload.length,
                  'url': 'http://127.0.0.1:$upstreamPort/video.mp4?gen=$callIndex',
                },
              ],
            };

      proxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: runner,
        transientRetryDelay: const Duration(milliseconds: 10),
        extraAllowedUpstreamHosts: {'127.0.0.1'},
        streamChunkBytes: 10,
        upstreamConnectTimeout: const Duration(milliseconds: 500),
        upstreamReadTimeout: const Duration(milliseconds: 100),
        maxStreamChunkRetries: 3,
      );
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
      await upstream.close(force: true);
    });

    Future<(int, Map<String, String>, List<int>)> requestStream({
      String videoId = 'chunkvid',
      String? rangeHeader,
    }) async {
      final req = await http.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/$videoId?itag=136'),
      );
      if (rangeHeader != null) {
        req.headers.set('Range', rangeHeader);
      }
      final resp = await req.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      final headers = <String, String>{};
      resp.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(','));
      return (resp.statusCode, headers, bytes);
    }

    test('open-ended Range bytes=0- fetches bounded 10-byte upstream chunks and stitches single 206', () async {
      final (status, headers, body) = await requestStream(rangeHeader: 'bytes=0-');
      expect(status, HttpStatus.partialContent);
      expect(headers['content-range'], 'bytes 0-${payload.length - 1}/${payload.length}');
      expect(headers['content-length'], '${payload.length}');
      expect(headers['accept-ranges'], 'bytes');
      expect(headers['content-type'], 'video/mp4');
      expect(body, payload);
      expect(seenRangeHeaders, [
        'bytes=0-9',
        'bytes=10-19',
        'bytes=20-29',
        'bytes=30-34',
      ]);
    });

    test('mid-chunk upstream stall recovers from exact next byte offset', () async {
      var stalledOnce = false;
      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;

        if (!stalledOnce && start == 10) {
          stalledOnce = true;
          // Send first 4 bytes of chunk 10..19, then hang past upstreamReadTimeout.
          req.response.add(payload.sublist(10, 14));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 400));
          try {
            await req.response.close();
          } catch (_) {}
          return;
        }

        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final (status, headers, body) = await requestStream(rangeHeader: 'bytes=0-');
      expect(status, HttpStatus.partialContent);
      expect(headers['content-range'], 'bytes 0-${payload.length - 1}/${payload.length}');
      expect(body, payload);
      expect(seenRangeHeaders, [
        'bytes=0-9',
        'bytes=10-19',
        'bytes=14-23',
        'bytes=24-33',
        'bytes=34-34',
      ]);
    });

    test('mid-chunk premature EOF recovers from exact next byte offset', () async {
      var truncatedOnce = false;
      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;

        if (!truncatedOnce && start == 20) {
          truncatedOnce = true;
          // Send raw HTTP 206 headers + only 3 bytes of a 10-byte chunk, then destroy the TCP socket.
          final socket = await req.response.detachSocket(writeHeaders: false);
          final partial = payload.sublist(20, 23);
          socket.write(
            'HTTP/1.1 206 Partial Content\r\n'
            'accept-ranges: bytes\r\n'
            'content-type: video/mp4\r\n'
            'content-range: bytes $start-$end/${payload.length}\r\n'
            'content-length: ${end - start + 1}\r\n'
            'connection: close\r\n\r\n',
          );
          socket.add(partial);
          await socket.flush();
          socket.destroy();
          return;
        }

        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final (status, _, body) = await requestStream(rangeHeader: 'bytes=0-');
      expect(status, HttpStatus.partialContent);
      expect(body, payload);
      expect(seenRangeHeaders, [
        'bytes=0-9',
        'bytes=10-19',
        'bytes=20-29',
        'bytes=23-32',
        'bytes=33-34',
      ]);
    });

    test('mid-stream 403 on subsequent chunk refreshes manifest and continues seamlessly', () async {
      customHandler = (req, rangeHeader, _) async {
        final gen = req.uri.queryParameters['gen'];
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);

        if (gen == '1' && start >= 20) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.headers.set('content-length', '${end - start + 1}');
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final (status, _, body) = await requestStream(rangeHeader: 'bytes=0-');
      expect(status, HttpStatus.partialContent);
      expect(body, payload);
      expect(runner.manifestCalls, 2);
      expect(seenQueries.any((q) => q == 'gen=2'), isTrue);
    });

    test('client disconnect mid-stream stops fetching subsequent chunks', () async {
      final firstChunkDelivered = Completer<void>();
      final disconnectClient = HttpClient();
      addTearDown(() => disconnectClient.close(force: true));

      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;
        if (start == 10) {
          // Hold chunk 1 briefly so the client can drop the connection after receiving chunk 0.
          await Future<void>.delayed(const Duration(milliseconds: 80));
        }
        try {
          req.response.add(payload.sublist(start, end + 1));
          await req.response.close();
        } catch (_) {}
      };

      final req = await disconnectClient.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/disconnectvid?itag=136'),
      );
      req.headers.set('Range', 'bytes=0-');
      final resp = await req.close();
      resp.listen((_) {
        if (!firstChunkDelivered.isCompleted) {
          firstChunkDelivered.complete();
        }
      }, onError: (_) {});
      await firstChunkDelivered.future;
      disconnectClient.close(force: true);
      await Future<void>.delayed(const Duration(milliseconds: 160));

      // Proxy must NOT continue fetching chunk 2 (bytes=20-29) or chunk 3 (bytes=30-34) after disconnect.
      expect(seenRangeHeaders.length, lessThan(4));
    });

    test('unbounded GET returns 200 OK and resumes via Range if upstream stalls mid-body', () async {
      var stalledFullOnce = false;
      customHandler = (req, rangeHeader, _) async {
        req.response.bufferOutput = false;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        if (rangeHeader == null) {
          req.response.statusCode = HttpStatus.ok;
          req.response.contentLength = payload.length;
          if (!stalledFullOnce) {
            stalledFullOnce = true;
            req.response.add(payload.sublist(0, 12));
            await req.response.flush();
            await Future<void>.delayed(const Duration(milliseconds: 400));
            try {
              await req.response.close();
            } catch (_) {}
            return;
          }
          req.response.add(payload);
          await req.response.close();
          return;
        }

        final spec = rangeHeader.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final (status, headers, body) = await requestStream();
      expect(status, HttpStatus.ok);
      expect(headers['content-length'], '${payload.length}');
      expect(body, payload);
      expect(seenRangeHeaders, [
        'none',
        'bytes=12-21',
        'bytes=22-31',
        'bytes=32-34',
      ]);
    });

    test('bounded non-zero Range spanning multiple chunks delivers exact slice', () async {
      final (status, headers, body) = await requestStream(rangeHeader: 'bytes=5-22');
      expect(status, HttpStatus.partialContent);
      expect(headers['content-range'], 'bytes 5-22/${payload.length}');
      expect(headers['content-length'], '18');
      expect(body, payload.sublist(5, 23));
      expect(seenRangeHeaders, [
        'bytes=5-14',
        'bytes=15-22',
      ]);
    });

    test('retry exhaustion stops cleanly at maxStreamChunkRetries without exceeding cap', () async {
      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        if (start >= 10) {
          req.response.statusCode = HttpStatus.internalServerError;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final req = await http.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/exhaustvid?itag=136'),
      );
      req.headers.set('Range', 'bytes=0-');
      final resp = await req.close();
      final bytes = <int>[];
      Object? streamError;
      final done = Completer<void>();
      resp.listen(
        bytes.addAll,
        onError: (Object e) => streamError = e,
        onDone: done.complete,
      );
      await done.future;

      expect(resp.statusCode, HttpStatus.partialContent);
      expect(bytes, payload.sublist(0, 10));
      expect(streamError, isA<HttpException>());
      // 1 initial chunk (0-9) + 1 initial open of (10-19) + 3 retries (maxStreamChunkRetries=3) = 5
      expect(seenRangeHeaders.length, 5);

      final logReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/api/logs'),
      );
      final logResp = await logReq.close();
      final logJson = jsonDecode(await utf8.decodeStream(logResp)) as Map<String, dynamic>;
      final logs = (logJson['logs'] as List<dynamic>).cast<String>();
      expect(logs.any((l) => l.contains('retry 4/3')), isFalse);
      expect(logs.any((l) => l.contains('after 3 retries')), isTrue);
    });

    test('rejects resumed chunk when Content-Range total length changes mid-stream', () async {
      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        final reportedTotal = start >= 10 ? payload.length + 5 : payload.length;
        req.response.headers.set('content-range', 'bytes $start-$end/$reportedTotal');
        req.response.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final req = await http.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/mismatchvid?itag=136'),
      );
      req.headers.set('Range', 'bytes=0-');
      final resp = await req.close();
      final bytes = <int>[];
      Object? streamError;
      final done = Completer<void>();
      resp.listen(
        bytes.addAll,
        onError: (Object e) => streamError = e,
        onDone: done.complete,
      );
      await done.future;

      expect(resp.statusCode, HttpStatus.partialContent);
      expect(bytes, payload.sublist(0, 10));
      expect(streamError, isA<HttpException>());
    });

    test('paused client backpressure does not trigger false upstream stall timeout', () async {
      final largeSize = 2 * 1024 * 1024;
      final chunkBytes = List<int>.filled(64 * 1024, 0x41);
      final bpProxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeRunner()
          ..manifestBuilder = (videoId, _) => {
                'id': videoId,
                'is_live': false,
                'duration': 60,
                'formats': [
                  {
                    'format_id': '136',
                    'height': 720,
                    'vcodec': 'avc1.64001F',
                    'acodec': 'none',
                    'protocol': 'https',
                    'filesize': largeSize,
                    'url': 'http://127.0.0.1:$upstreamPort/large.mp4',
                  },
                ],
              },
        transientRetryDelay: const Duration(milliseconds: 10),
        extraAllowedUpstreamHosts: {'127.0.0.1'},
        streamChunkBytes: 512 * 1024,
        upstreamConnectTimeout: const Duration(milliseconds: 500),
        upstreamReadTimeout: const Duration(milliseconds: 100),
        maxStreamChunkRetries: 3,
      );
      await bpProxy.start();
      addTearDown(() => bpProxy.stop());

      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, largeSize - 1);
        final length = end - start + 1;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/$largeSize');
        req.response.contentLength = length;
        var sent = 0;
        while (sent < length) {
          final take = (length - sent).clamp(0, chunkBytes.length);
          req.response.add(take == chunkBytes.length ? chunkBytes : chunkBytes.sublist(0, take));
          sent += take;
        }
        await req.response.close();
      };

      final req = await http.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${bpProxy.boundHttpPort}/stream/bpvid?itag=136'),
      );
      req.headers.set('Range', 'bytes=0-');
      final resp = await req.close();

      var received = 0;
      var pausedOnce = false;
      final done = Completer<void>();
      late final StreamSubscription<List<int>> sub;
      sub = resp.listen(
        (data) {
          received += data.length;
          if (!pausedOnce && received >= 64 * 1024) {
            pausedOnce = true;
            sub.pause();
            Future<void>.delayed(const Duration(milliseconds: 220), sub.resume);
          }
        },
        onError: done.completeError,
        onDone: done.complete,
      );
      await done.future;

      expect(received, largeSize);
      final logReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${bpProxy.boundHttpPort}/api/logs'),
      );
      final logResp = await logReq.close();
      final logJson = jsonDecode(await utf8.decodeStream(logResp)) as Map<String, dynamic>;
      final logs = (logJson['logs'] as List<dynamic>).cast<String>();
      expect(logs.any((l) => l.contains('Chunk stall/error')), isFalse);
    });

    test('persistent mid-stream 403 aborts after one manifest refresh without amplifying extractions', () async {
      customHandler = (req, rangeHeader, _) async {
        final spec = rangeHeader!.substring('bytes='.length).split('-');
        final start = int.parse(spec[0]);
        final end = int.parse(spec[1]).clamp(0, payload.length - 1);
        req.response.bufferOutput = false;
        if (start >= 10) {
          req.response.statusCode = HttpStatus.forbidden;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set('accept-ranges', 'bytes');
        req.response.headers.set('content-type', 'video/mp4');
        req.response.headers.set('content-range', 'bytes $start-$end/${payload.length}');
        req.response.contentLength = end - start + 1;
        req.response.add(payload.sublist(start, end + 1));
        await req.response.close();
      };

      final req = await http.openUrl(
        'GET',
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/perm403?itag=136'),
      );
      req.headers.set('Range', 'bytes=0-');
      final resp = await req.close();
      final bytes = <int>[];
      Object? streamError;
      final done = Completer<void>();
      resp.listen(
        bytes.addAll,
        onError: (Object e) => streamError = e,
        onDone: done.complete,
      );
      await done.future;

      expect(resp.statusCode, HttpStatus.partialContent);
      expect(bytes, payload.sublist(0, 10));
      expect(streamError, isA<HttpException>());
      // Exactly 1 initial extraction + 1 refresh extraction (not 1 + 4x!).
      expect(runner.manifestCalls, 2);
    });
  });
}
