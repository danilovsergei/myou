import 'dart:convert';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('MyouProxyServer', () {
    late HttpServer upstream;
    late int upstreamPort;
    late FakeYtDlpRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    final samplePayload = utf8.encode('0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ');
    bool failGen1With403 = false;
    int upstreamVideoRequests = 0;

    setUp(() async {
      failGen1With403 = false;
      upstreamVideoRequests = 0;

      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      upstreamPort = upstream.port;
      upstream.listen((req) async {
        if (req.uri.path == '/video.mp4') {
          upstreamVideoRequests++;
          if (failGen1With403 && req.uri.queryParameters['gen'] == '1') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }

          final rangeHeader = req.headers.value('range');
          req.response.headers.set('accept-ranges', 'bytes');
          req.response.headers.set('content-type', 'video/mp4');
          if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
            final spec = rangeHeader.substring('bytes='.length).split('-');
            final start = int.parse(spec[0]);
            final end = spec[1].isEmpty ? samplePayload.length - 1 : int.parse(spec[1]);
            final slice = samplePayload.sublist(start, end + 1);
            req.response.statusCode = HttpStatus.partialContent;
            req.response.headers.set(
              'content-range',
              'bytes $start-$end/${samplePayload.length}',
            );
            req.response.headers.set('content-length', slice.length.toString());
            if (req.method != 'HEAD') {
              req.response.add(slice);
            }
          } else {
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set('content-length', samplePayload.length.toString());
            if (req.method != 'HEAD') {
              req.response.add(samplePayload);
            }
          }
          await req.response.close();
          return;
        }

        if (req.uri.path == '/audio.m4a') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set('content-type', 'audio/mp4');
          req.response.add(utf8.encode('AUDIO_BYTES'));
          await req.response.close();
          return;
        }

        if (req.uri.path == '/master.m3u8') {
          req.response.statusCode = HttpStatus.ok;
          req.response.headers.set('content-type', 'application/vnd.apple.mpegurl');
          req.response.write(
            '#EXTM3U\n'
            '#EXTINF:5.0,\n'
            'http://127.0.0.1:$upstreamPort/seg0.ts\n'
            '#EXT-X-ENDLIST\n',
          );
          await req.response.close();
          return;
        }

        if (req.uri.path == '/seg0.ts') {
          req.response.statusCode = HttpStatus.ok;
          req.response.add(utf8.encode('SEGMENT_0'));
          await req.response.close();
          return;
        }

        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      runner = FakeYtDlpRunner()
        ..recommendations = const [
          RecommendedVideo(
            id: 'vid1',
            title: 'First Video',
            channel: 'Channel One',
            thumbnailUrl: 'https://i.ytimg.com/vi/vid1/hqdefault.jpg',
            durationSeconds: 120,
            durationText: '2:00',
          ),
        ]
        ..manifestBuilder = (videoId, callIndex) => {
              'id': videoId,
              'is_live': false,
              'duration': 120,
              'formats': [
                {
                  'format_id': '136',
                  'height': 720,
                  'vcodec': 'avc1.64001F',
                  'acodec': 'none',
                  'protocol': 'https',
                  'url': 'http://127.0.0.1:$upstreamPort/video.mp4?gen=$callIndex',
                },
                {
                  'format_id': '301',
                  'height': 1080,
                  'vcodec': 'avc1.640028',
                  'acodec': 'none',
                  'protocol': 'm3u8_native',
                  'url': 'http://127.0.0.1:$upstreamPort/master.m3u8',
                },
                {
                  'format_id': '140',
                  'vcodec': 'none',
                  'acodec': 'mp4a.40.2',
                  'abr': 128.0,
                  'protocol': 'https',
                  'url': 'http://127.0.0.1:$upstreamPort/audio.m4a',
                },
              ],
            };

      proxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(
              transientRetryDelay: const Duration(milliseconds: 10),
              extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
      await upstream.close(force: true);
    });

    Future<(int, Map<String, String>, List<int>)> request(
      String path, {
      String method = 'GET',
      Map<String, String>? headers,
    }) async {
      final req = await http.openUrl(
        method,
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'),
      );
      headers?.forEach(req.headers.set);
      final resp = await req.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      final respHeaders = <String, String>{};
      resp.headers.forEach((k, v) {
        respHeaders[k.toLowerCase()] = v.join(',');
      });
      return (resp.statusCode, respHeaders, bytes);
    }

    test('GET /health returns ok status and service metadata', () async {
      final (status, _, body) = await request('/health');
      expect(status, HttpStatus.ok);
      final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      expect(json['status'], 'ok');
      expect(json['service'], 'myou-stream-proxy');
      expect(json['http_port'], proxy.boundHttpPort);
    });

    test('GET /api/recommendations caches for TTL and refreshes on refresh=1', () async {
      final (s1, _, b1) = await request('/api/recommendations?limit=10');
      expect(s1, HttpStatus.ok);
      final j1 = jsonDecode(utf8.decode(b1)) as Map<String, dynamic>;
      expect((j1['videos'] as List).length, 1);
      expect(runner.recommendationsCalls, 1);
      expect(runner.lastLimit, 10);

      // Cached hit
      final (s2, _, _) = await request('/api/recommendations?limit=10');
      expect(s2, HttpStatus.ok);
      expect(runner.recommendationsCalls, 1);

      // Forced refresh
      final (s3, _, _) = await request('/api/recommendations?limit=10&refresh=1');
      expect(s3, HttpStatus.ok);
      expect(runner.recommendationsCalls, 2);
    });

    test('GET /api/resolve/<id> returns proxied URLs and /stream supports full, HEAD, and Range',
        () async {
      final (status, _, body) = await request('/api/resolve/vid1');
      expect(status, HttpStatus.ok);
      final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      final streams = (json['videoStreams'] as List).cast<Map<String, dynamic>>();
      expect(streams.length, 2);
      expect(streams[0]['url'], contains('http://127.0.0.1:${proxy.boundHttpPort}/'));
      expect(json['audioUrl'], 'http://127.0.0.1:${proxy.boundHttpPort}/stream/vid1?itag=140');

      // Full stream
      final (fullStatus, _, fullBody) = await request('/stream/vid1?itag=136');
      expect(fullStatus, HttpStatus.ok);
      expect(fullBody, samplePayload);

      // Range request
      final (rangeStatus, rangeHeaders, rangeBody) = await request(
        '/stream/vid1?itag=136',
        headers: {'Range': 'bytes=0-9'},
      );
      expect(rangeStatus, HttpStatus.partialContent);
      expect(rangeHeaders['content-range'], 'bytes 0-9/${samplePayload.length}');
      expect(rangeHeaders['content-length'], '10');
      expect(utf8.decode(rangeBody), '0123456789');

      // HEAD request
      final (headStatus, headHeaders, headBody) = await request(
        '/stream/vid1?itag=136',
        method: 'HEAD',
      );
      expect(headStatus, HttpStatus.ok);
      expect(headHeaders['accept-ranges'], 'bytes');
      expect(headBody, isEmpty);
    });

    test('upstream 403 evicts cache, re-extracts manifest, and retries transparently', () async {
      await request('/api/resolve/vid403');
      expect(runner.manifestCalls, 1);

      failGen1With403 = true;
      final (status, _, body) = await request('/stream/vid403?itag=136');
      expect(status, HttpStatus.ok);
      expect(body, samplePayload);
      expect(runner.manifestCalls, 2);
      expect(upstreamVideoRequests, 4);
    });

    test('HLS playlist rewrites segment URLs to /hls_proxy and enforces host allowlist', () async {
      final (status, _, body) = await request('/hls/vid1/301.m3u8');
      expect(status, HttpStatus.ok);
      final playlist = utf8.decode(body);
      expect(playlist, contains('/hls_proxy?u='));
      expect(playlist, isNot(contains('http://127.0.0.1:$upstreamPort/seg0.ts')));

      // Extract proxied segment URL and fetch it
      final proxyLine = playlist.split('\n').firstWhere((l) => l.contains('/hls_proxy?u='));
      final proxyUri = Uri.parse(proxyLine.trim());
      final proxyPath = proxyUri.hasQuery ? '${proxyUri.path}?${proxyUri.query}' : proxyUri.path;
      final (segStatus, _, segBody) = await request(proxyPath);
      expect(segStatus, HttpStatus.ok);
      expect(utf8.decode(segBody), 'SEGMENT_0');

      // Disallowed host rejected with 403
      final evilUrl = base64Url.encode(utf8.encode('http://evil.example.com/secret'));
      final (evilStatus, _, _) = await request('/hls_proxy?u=$evilUrl');
      expect(evilStatus, HttpStatus.forbidden);
    });

    test('UDP discovery responds to MYOU_PROXY_DISCOVERY_PING', () async {
      final clientSocket = await RawDatagramSocket.bind(InternetAddress.loopbackIPv4, 0);
      try {
        clientSocket.send(
          utf8.encode('MYOU_PROXY_DISCOVERY_PING'),
          InternetAddress.loopbackIPv4,
          proxy.boundUdpPort,
        );
        final dg = await clientSocket
            .where((e) => e == RawSocketEvent.read)
            .map((_) => clientSocket.receive())
            .firstWhere((d) => d != null)
            .timeout(const Duration(seconds: 2));
        final json = jsonDecode(utf8.decode(dg!.data)) as Map<String, dynamic>;
        expect(json['service'], 'myou-stream-proxy');
        expect(json['http_port'], proxy.boundHttpPort);
      } finally {
        clientSocket.close();
      }
    });

    test('returns 400 for missing or invalid videoId and 404 for unknown route', () async {
      final (s400, _, _) = await request('/api/resolve/');
      expect(s400, HttpStatus.badRequest);
      final (s400Invalid, _, _) = await request('/api/resolve/bad/id');
      expect(s400Invalid, HttpStatus.badRequest);
      final (s400Stream, _, _) = await request('/stream/bad!id?itag=136');
      expect(s400Stream, HttpStatus.badRequest);
      final (s404, _, _) = await request('/does-not-exist');
      expect(s404, HttpStatus.notFound);
    });
  });

  group('MyouProxyServer fresh 403 backoff', () {
    test('defaults transientRetryDelay to at least 1500ms to clear YouTube warm-up gate', () {
      expect(
        const MyouServerConfig().stream.transientRetryDelay,
        greaterThanOrEqualTo(const Duration(milliseconds: 1500)),
      );
    });

    test('retries transient 403 after manifest refresh and logs recovery', () async {
      var gen2Requests = 0;
      final coldUpstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => coldUpstream.close(force: true));

      coldUpstream.listen((req) async {
        if (req.uri.path == '/cold.mp4') {
          final gen = req.uri.queryParameters['gen'];
          if (gen == '1') {
            req.response.statusCode = HttpStatus.forbidden;
            await req.response.close();
            return;
          }
          if (gen == '2') {
            gen2Requests++;
            if (gen2Requests == 1) {
              req.response.statusCode = HttpStatus.forbidden;
              await req.response.close();
              return;
            }
            req.response.statusCode = HttpStatus.ok;
            req.response.headers.set('content-type', 'video/mp4');
            req.response.write('RECOVERED_AFTER_REFRESH');
            await req.response.close();
            return;
          }
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });

      final runner = FakeYtDlpRunner()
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
                  'url': 'http://127.0.0.1:${coldUpstream.port}/cold.mp4?gen=$callIndex',
                },
              ],
            };

      final coldProxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(
              transientRetryDelay: const Duration(milliseconds: 10),
              extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await coldProxy.start();
      addTearDown(() => coldProxy.stop());

      final http = HttpClient();
      addTearDown(() => http.close(force: true));

      final streamReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${coldProxy.boundHttpPort}/stream/vidcold?itag=136'),
      );
      final streamResp = await streamReq.close();
      final body = await utf8.decodeStream(streamResp);

      expect(streamResp.statusCode, HttpStatus.ok);
      expect(body, 'RECOVERED_AFTER_REFRESH');
      expect(runner.manifestCalls, 2);
    });

    test('returns 403 when both initial and post-refresh backoff attempts are exhausted', () async {
      final always403 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => always403.close(force: true));

      var requests = 0;
      always403.listen((req) async {
        requests++;
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
      });

      final runner = FakeYtDlpRunner()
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
                  'url': 'http://127.0.0.1:${always403.port}/blocked.mp4?gen=$callIndex',
                },
              ],
            };

      final blockingProxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(
              transientRetryDelay: const Duration(milliseconds: 10),
              extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await blockingProxy.start();
      addTearDown(() => blockingProxy.stop());

      final http = HttpClient();
      addTearDown(() => http.close(force: true));

      final streamReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${blockingProxy.boundHttpPort}/stream/viddead?itag=136'),
      );
      final streamResp = await streamReq.close();
      await streamResp.drain<void>();

      expect(streamResp.statusCode, HttpStatus.forbidden);
      expect(runner.manifestCalls, 2);
      // 1 initial + 2 fresh retries + 1 post-refresh + 2 post-refresh retries = 6
      expect(requests, 6);
    });
  });

  group('MyouProxyServer routing & security guards', () {
    test('GET /api/resolve/<id> returns title, channel, channelId, description, uploadDate',
        () async {
      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'title': 'Manifest Video Title',
              'channel': 'Creator Channel',
              'channel_id': 'UC_CREATOR_123',
              'description': 'Full video description\nLine 2',
              'upload_date': '20250412',
              'duration': 60,
              'formats': [
                {
                  'format_id': '18',
                  'height': 360,
                  'vcodec': 'avc1.42001E',
                  'acodec': 'mp4a.40.2',
                  'protocol': 'https',
                  'url': 'https://example.com/18',
                },
              ],
            };
      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: runner),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final res = await getJson(proxy.boundHttpPort, '/api/resolve/vidMeta1');
      expect(res.statusCode, HttpStatus.ok);
      expect(res.json['title'], 'Manifest Video Title');
      expect(res.json['channel'], 'Creator Channel');
      expect(res.json['channelId'], 'UC_CREATOR_123');
      expect(res.json['description'], 'Full video description\nLine 2');
      expect(res.json['uploadDate'], '20250412');
    });

    test('enforces GET-only method guards, omits wildcard CORS, and sanitizes Host header',
        () async {
      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'duration': 60,
              'formats': [
                {
                  'format_id': '18',
                  'height': 360,
                  'vcodec': 'avc1.42001E',
                  'acodec': 'mp4a.40.2',
                  'protocol': 'https',
                  'url': 'https://example.com/18',
                },
              ],
            };
      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: runner),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final postReq = await http.postUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/api/recommendations'),
      );
      final postResp = await postReq.close();
      await postResp.drain<void>();
      expect(postResp.statusCode, HttpStatus.methodNotAllowed);
      expect(postResp.headers.value('allow'), 'GET, OPTIONS');
      expect(postResp.headers.value('access-control-allow-origin'), isNull);

      final socket = await Socket.connect(InternetAddress.loopbackIPv4, proxy.boundHttpPort);
      addTearDown(socket.destroy);
      socket.write(
        'GET /api/resolve/hostTest1 HTTP/1.1\r\n'
        'Host: evil.example"inject\r\n'
        'Connection: close\r\n\r\n',
      );
      await socket.flush();
      final rawResp = await utf8.decoder.bind(socket).join();
      expect(rawResp, startsWith('HTTP/1.1 200'));
      expect(rawResp, contains('http://127.0.0.1:${proxy.boundHttpPort}/stream/hostTest1'));
      expect(rawResp, isNot(contains('evil.example')));
    });

    Future<({MyouProxyServer proxy, HttpClient http})> startGuardServer() async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(HttpHeaders.locationHeader, 'http://[::1]:9999/secret.mp4');
        await req.response.close();
      });
      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'formats': [
                {'format_id': '136', 'url': 'http://127.0.0.1:${upstream.port}/start.mp4'},
              ],
            };
      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: runner),
      );
      await proxy.start();
      addTearDown(proxy.stop);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      return (proxy: proxy, http: http);
    }

    test('/stream/ blocks SSRF redirects and rejects POST with 405', () async {
      final ctx = await startGuardServer();
      final blocked = await getJson(ctx.proxy.boundHttpPort, '/stream/ssrf1?itag=136');
      expect(blocked.statusCode, HttpStatus.forbidden);
      expect(blocked.json['error'], contains('disallowed redirect'));

      final postStream = await ctx.http.postUrl(
        Uri.parse('http://127.0.0.1:${ctx.proxy.boundHttpPort}/stream/ssrf1?itag=136'),
      );
      final postStreamResp = await postStream.close();
      await postStreamResp.drain<void>();
      expect(postStreamResp.statusCode, HttpStatus.methodNotAllowed);
      expect(postStreamResp.headers.value('allow'), 'GET, HEAD, OPTIONS');
    });

    test('/hls_proxy?u= query parameter is redacted from /api/logs', () async {
      final ctx = await startGuardServer();
      await getJson(ctx.proxy.boundHttpPort, '/hls_proxy?u=c2VjcmV0X3Rva2Vu');
      final logs = await getJson(ctx.proxy.boundHttpPort, '/api/logs');
      final lines = (logs.json['logs'] as List<dynamic>).cast<String>();
      expect(lines.any((l) => l.contains('/hls_proxy?u=[redacted]')), isTrue);
      expect(lines.any((l) => l.contains('c2VjcmV0X3Rva2Vu')), isFalse);
    });

    test('/health rejects POST, serves empty HEAD 200, and tolerates duplicate Host', () async {
      final ctx = await startGuardServer();
      final postHealth = await ctx.http.postUrl(
        Uri.parse('http://127.0.0.1:${ctx.proxy.boundHttpPort}/health'),
      );
      final postHealthResp = await postHealth.close();
      await postHealthResp.drain<void>();
      expect(postHealthResp.statusCode, HttpStatus.methodNotAllowed);

      final headHealth = await ctx.http.openUrl(
        'HEAD',
        Uri.parse('http://127.0.0.1:${ctx.proxy.boundHttpPort}/health'),
      );
      final headHealthResp = await headHealth.close();
      expect(headHealthResp.statusCode, HttpStatus.ok);
      expect(await utf8.decodeStream(headHealthResp), isEmpty);

      final dupSocket = await Socket.connect(InternetAddress.loopbackIPv4, ctx.proxy.boundHttpPort);
      addTearDown(dupSocket.destroy);
      dupSocket.write(
        'GET /health HTTP/1.1\r\nHost: 127.0.0.1\r\nHost: evil.example\r\nConnection: close\r\n\r\n',
      );
      await dupSocket.flush();
      expect(await utf8.decoder.bind(dupSocket).join(), startsWith('HTTP/1.1 200'));
    });

    test('GET /api/watch-progress/bad! enforces POST (405) before videoId validation', () async {
      final ctx = await startGuardServer();
      final getWp = await ctx.http.getUrl(
        Uri.parse('http://127.0.0.1:${ctx.proxy.boundHttpPort}/api/watch-progress/bad!'),
      );
      final getWpResp = await getWp.close();
      await getWpResp.drain<void>();
      expect(getWpResp.statusCode, HttpStatus.methodNotAllowed);
      expect(getWpResp.headers.value('allow'), 'POST, OPTIONS');
    });

    test('JSON POST endpoints reject non-application/json Content-Type with 415', () async {
      final ctx = await startGuardServer();
      final resp = await requestJson(
        'POST',
        Uri.parse('http://127.0.0.1:${ctx.proxy.boundHttpPort}/api/watch-progress/abc123'),
        body: '{"sessionId":"s1","event":"start"}',
        contentType: 'text/plain',
      );
      expect(resp.statusCode, HttpStatus.unsupportedMediaType);
      expect(resp.json['error'], contains('application/json'));
    });

    test('/stream requests identity encoding and omits compressed Content-Length', () async {
      final payload = utf8.encode('hello world ' * 200);
      final gz = gzip.encode(payload);
      String? seenAcceptEncoding;
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        seenAcceptEncoding = req.headers.value(HttpHeaders.acceptEncodingHeader);
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
        req.response.headers.set(HttpHeaders.contentLengthHeader, gz.length);
        req.response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
        req.response.add(gz);
        await req.response.close();
      });
      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'formats': [
                {'format_id': '136', 'url': 'http://127.0.0.1:${upstream.port}/gz.mp4'},
              ],
            };
      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: runner),
      );
      await proxy.start();
      addTearDown(proxy.stop);
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final req = await client.getUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/stream/gzvid?itag=136'),
      );
      final resp = await req.close();
      final body = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(seenAcceptEncoding, 'identity');
      expect(resp.headers.value(HttpHeaders.contentLengthHeader), isNot('${gz.length}'));
      expect(body, payload);
    });
  });
}
