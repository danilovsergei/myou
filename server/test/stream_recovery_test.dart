import 'dart:async';
import 'dart:io';

import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/stream_proxy_handler.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  test('concurrent 403 refreshes coalesce onto one yt-dlp extraction without 502', () async {
    final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => upstream.close(force: true));
    final upstreamBase = 'http://127.0.0.1:${upstream.port}';
    var expired136Hits = 0;
    var expired140Hits = 0;
    final bothFetchedStale = Completer<void>();
    final bothExhaustedTransient = Completer<void>();
    addTearDown(() {
      if (!bothFetchedStale.isCompleted) bothFetchedStale.complete();
      if (!bothExhaustedTransient.isCompleted) bothExhaustedTransient.complete();
    });
    upstream.listen((req) async {
      if (req.uri.path == '/expired136') {
        expired136Hits++;
        if (expired136Hits >= 1 && expired140Hits >= 1 && !bothFetchedStale.isCompleted) {
          bothFetchedStale.complete();
        }
        if (expired136Hits >= 3 && expired140Hits >= 3 && !bothExhaustedTransient.isCompleted) {
          bothExhaustedTransient.complete();
        }
        await bothFetchedStale.future;
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      if (req.uri.path == '/expired140') {
        expired140Hits++;
        if (expired136Hits >= 1 && expired140Hits >= 1 && !bothFetchedStale.isCompleted) {
          bothFetchedStale.complete();
        }
        if (expired136Hits >= 3 && expired140Hits >= 3 && !bothExhaustedTransient.isCompleted) {
          bothExhaustedTransient.complete();
        }
        await bothFetchedStale.future;
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      req.response.statusCode = HttpStatus.ok;
      req.response.write('FRESH_OK');
      await req.response.close();
    });

    final extractStarted = Completer<void>();
    final extractRelease = Completer<void>();
    addTearDown(() {
      if (!extractRelease.isCompleted) extractRelease.complete();
    });
    var extractCount = 0;
    final runner = FakeYtDlpRunner(
      manifestBuilder: (videoId, callIndex) async {
        extractCount++;
        if (extractCount == 1) {
          return {
            'id': videoId,
            'formats': [
              {'format_id': '136', 'url': '$upstreamBase/expired136'},
              {'format_id': '140', 'url': '$upstreamBase/expired140'},
            ],
          };
        }
        if (!extractStarted.isCompleted) extractStarted.complete();
        await extractRelease.future;
        return {
          'id': videoId,
          'formats': [
            {'format_id': '136', 'url': '$upstreamBase/fresh'},
            {'format_id': '140', 'url': '$upstreamBase/fresh'},
          ],
        };
      },
    );

    final proxy = MyouProxyServer.forTesting(
      config: const MyouServerConfig(
        httpPort: 0,
        udpPort: 0,
        stream: StreamProxyConfig(
          transientRetryDelay: Duration.zero,
          extraAllowedUpstreamHosts: {'127.0.0.1'},
        ),
      ),
      deps: MyouServerDeps(runner: runner),
    );
    await proxy.start();
    addTearDown(proxy.stop);

    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    // Seed the expired URLs into cache via /api/resolve.
    final resolved = await getJson(proxy.boundHttpPort, '/api/resolve/race403', client: client);
    expect(resolved.statusCode, HttpStatus.ok);
    expect(extractCount, 1);

    Future<({int status, String body})> fetchStream(String itag) async {
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/race403?itag=$itag'),
      );
      final resp = await req.close();
      final body = await resp.transform(const SystemEncoding().decoder).join();
      return (status: resp.statusCode, body: body);
    }

    // Start both requests so both read the cached expired URLs before either evicts.
    final reqA = fetchStream('136');
    final reqB = fetchStream('140');
    await bothFetchedStale.future.timeout(const Duration(seconds: 2));
    await bothExhaustedTransient.future.timeout(const Duration(seconds: 2));
    await extractStarted.future.timeout(const Duration(seconds: 2));
    extractRelease.complete();

    final results = await Future.wait([reqA, reqB]);
    expect(expired136Hits, 3);
    expect(expired140Hits, 3);
    expect(extractCount, 2, reason: 'should only spawn one refresh yt-dlp extraction');
    expect(results[0].status, HttpStatus.ok);
    expect(results[0].body, 'FRESH_OK');
    expect(results[1].status, HttpStatus.ok);
    expect(results[1].body, 'FRESH_OK');
  });

  test('resolveFormatEntry returns extracted entry when manifest cache is evicted mid-extraction',
      () async {
    final extractStarted = Completer<void>();
    final extractGate = Completer<void>();
    addTearDown(() {
      if (!extractGate.isCompleted) extractGate.complete();
    });
    late StreamProxyHandler handler;
    final runner = FakeYtDlpRunner(
      manifestBuilder: (videoId, callIndex) async {
        if (!extractStarted.isCompleted) extractStarted.complete();
        await extractGate.future;
        return {
          'id': videoId,
          'formats': [
            {'format_id': '136', 'url': 'https://rr1.googlevideo.com/videoplayback?id=$videoId'},
          ],
        };
      },
    );
    handler = StreamProxyHandler(
      runner: runner,
      config: const StreamProxyConfig(),
      videoIdRegex: RegExp(r'^[A-Za-z0-9_-]{3,32}$'),
      log: (_) {},
      sendJson: (req, status, payload) async {
        req.response.statusCode = status;
        await req.response.close();
      },
      baseUrlFor: (_) => 'http://127.0.0.1:8090',
    );
    addTearDown(handler.close);

    final entryFut = handler.resolveFormatEntry('evictMid1', '136');
    await extractStarted.future;
    handler.evictVideoCache('evictMid1');
    extractGate.complete();

    final entry = await entryFut;
    expect(entry, isNotNull);
    expect(entry!.value, contains('id=evictMid1'));
    expect(handler.hasCachedStreamUrl('evictMid1', '136'), isFalse);
  });

  test('/api/resolve?refresh=1 bypasses cached manifest and triggers fresh extraction', () async {
    var extractCount = 0;
    final runner = FakeYtDlpRunner(
      manifestBuilder: (videoId, callIndex) async {
        extractCount++;
        return {
          'id': videoId,
          'title': 'Title $extractCount',
          'formats': [
            {
              'format_id': '18',
              'ext': 'mp4',
              'vcodec': 'avc1',
              'acodec': 'mp4a',
              'height': 360,
              'url': 'https://rr1.googlevideo.com/v$extractCount',
            },
          ],
        };
      },
    );
    final proxy = MyouProxyServer.forTesting(
      config: const MyouServerConfig(httpPort: 0, udpPort: 0),
      deps: MyouServerDeps(runner: runner),
    );
    await proxy.start();
    addTearDown(proxy.stop);

    final first = await getJson(proxy.boundHttpPort, '/api/resolve/refreshVid1');
    expect(first.statusCode, HttpStatus.ok);
    expect(extractCount, 1);

    final cached = await getJson(proxy.boundHttpPort, '/api/resolve/refreshVid1');
    expect(cached.statusCode, HttpStatus.ok);
    expect(extractCount, 1);

    final refreshed = await getJson(proxy.boundHttpPort, '/api/resolve/refreshVid1?refresh=1');
    expect(refreshed.statusCode, HttpStatus.ok);
    expect(extractCount, 2);
  });
}
