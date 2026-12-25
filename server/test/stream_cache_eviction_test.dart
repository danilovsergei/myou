import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/stream_proxy_handler.dart';
import 'package:test/test.dart';
import 'test_helpers/fake_ytdlp_runner.dart';

void main() {
  group('StreamProxyHandler cache bounding and eviction generation', () {
    test('evicts oldest manifest entries past maxManifestCacheEntries', () async {
      final runner = FakeYtDlpRunner(
        manifestBuilder: (videoId, _) async => {
          'id': videoId,
          'title': videoId,
          'formats': [
            {
              'format_id': '136',
              'url': 'https://rr1.googlevideo.com/videoplayback?id=$videoId',
              'filesize': 1024,
            },
          ],
        },
      );
      final handler = StreamProxyHandler(
        runner: runner,
        config: const StreamProxyConfig(),
        videoIdRegex: RegExp(r'^[A-Za-z0-9_-]+$'),
        log: (_) {},
        sendJson: (req, status, payload) async {},
        baseUrlFor: (_) => 'http://127.0.0.1:8090',
      );
      addTearDown(handler.close);

      for (var i = 0; i < StreamProxyHandler.maxManifestCacheEntries + 5; i++) {
        await handler.getOrExtractManifest('vid_$i');
      }
      final callsBefore = runner.manifestCalls;
      // Oldest entry (vid_0) should have been evicted; newest entry should still be cached.
      await handler.getOrExtractManifest('vid_${StreamProxyHandler.maxManifestCacheEntries + 4}');
      expect(runner.manifestCalls, callsBefore);
      await handler.getOrExtractManifest('vid_0');
      expect(runner.manifestCalls, callsBefore + 1);
    });

    test('evictVideoCache prevents stale in-flight extraction from repopulating cache', () async {
      var call = 0;
      final firstGate = Completer<Map<String, dynamic>>();
      final firstStarted = Completer<void>();
      addTearDown(() {
        if (!firstGate.isCompleted) {
          firstGate.complete({'id': 'v1', 'title': 'stale', 'formats': const []});
        }
      });
      final runner = FakeYtDlpRunner(
        manifestBuilder: (videoId, callIndex) {
          call = callIndex;
          if (callIndex == 1) {
            if (!firstStarted.isCompleted) firstStarted.complete();
            return firstGate.future;
          }
          return Future.value({'id': videoId, 'title': 'fresh', 'formats': const []});
        },
      );
      final handler = StreamProxyHandler(
        runner: runner,
        config: const StreamProxyConfig(),
        videoIdRegex: RegExp(r'^[A-Za-z0-9_-]+$'),
        log: (_) {},
        sendJson: (req, status, payload) async {},
        baseUrlFor: (_) => 'http://127.0.0.1:8090',
      );
      addTearDown(handler.close);

      final staleFuture = handler.getOrExtractManifest('v1');
      await firstStarted.future;
      handler.evictVideoCache('v1');

      final freshData = await handler.getOrExtractManifest('v1');
      expect(freshData['title'], 'fresh');

      firstGate.complete({'id': 'v1', 'title': 'stale', 'formats': const []});
      await staleFuture;

      final after = await handler.getOrExtractManifest('v1');
      expect(after['title'], 'fresh');
      expect(call, 2);
    });

    Future<({MyouProxyServer server, int port, HttpClient client, Map<String, int> extractCounts})>
        startCacheTestServer({
      int Function(String videoId)? formatCountFor,
    }) async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set('content-type', 'video/mp4');
        req.response.write('ok-${req.uri.path}');
        await req.response.close();
      });

      final extractCounts = <String, int>{};
      final runner = FakeYtDlpRunner(
        manifestBuilder: (videoId, _) {
          extractCounts[videoId] = (extractCounts[videoId] ?? 0) + 1;
          final count = formatCountFor?.call(videoId) ?? 5;
          return {
            'id': videoId,
            'title': videoId,
            'formats': [
              for (var i = 1; i <= count; i++)
                {'format_id': '$i', 'url': 'http://127.0.0.1:${upstream.port}/$videoId/$i'},
            ],
          };
        },
      );
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: runner),
      );
      await server.start();
      addTearDown(server.stop);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      return (
        server: server,
        port: server.boundHttpPort,
        client: client,
        extractCounts: extractCounts,
      );
    }

    Future<({int status, String body})> fetchStream(
        HttpClient client, int port, String path) async {
      final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      final resp = await req.close();
      return (status: resp.statusCode, body: await utf8.decodeStream(resp));
    }

    test('repopulates format URL from cached manifest after _streamUrlCache eviction', () async {
      final ctx = await startCacheTestServer();
      const maxManifests = StreamProxyHandler.maxManifestCacheEntries;
      for (var v = 0; v < maxManifests; v++) {
        expect((await fetchStream(ctx.client, ctx.port, '/stream/vid$v?itag=1')).status, 200);
      }
      expect(ctx.extractCounts.values.fold<int>(0, (a, b) => a + b), maxManifests);
      expect(ctx.server.hasCachedStreamUrl('vid0', '1'), isFalse);

      final retry = await fetchStream(ctx.client, ctx.port, '/stream/vid0?itag=1');
      expect(retry.status, HttpStatus.ok);
      expect(retry.body, 'ok-/vid0/1');
      expect(ctx.server.hasCachedStreamUrl('vid0', '1'), isTrue);
      expect(ctx.extractCounts.values.fold<int>(0, (a, b) => a + b), maxManifests);
    });

    test(
        'requesting nonexistent itag on cached manifest returns 404 without evicting other cached formats',
        () async {
      final ctx = await startCacheTestServer(formatCountFor: (id) => id == 'vid0' ? 10 : 5);
      final fillVideos = StreamProxyHandler.maxStreamCacheEntries ~/ 5;
      for (var v = 0; v <= fillVideos; v++) {
        expect((await fetchStream(ctx.client, ctx.port, '/stream/vid$v?itag=1')).status, 200);
      }
      expect(ctx.server.hasCachedStreamUrl('vid1', '1'), isTrue);

      final miss = await fetchStream(ctx.client, ctx.port, '/stream/vid0?itag=999');
      expect(miss.status, HttpStatus.notFound);
      expect(ctx.extractCounts['vid0'], 1);
      // Directly verify vid1:1 stayed in _streamUrlCache (not silently repopulated from _manifestCache).
      expect(ctx.server.hasCachedStreamUrl('vid1', '1'), isTrue);

      expect((await fetchStream(ctx.client, ctx.port, '/stream/vid1?itag=1')).status, 200);
      expect(ctx.extractCounts['vid1'], 1);
    });
  });
}
