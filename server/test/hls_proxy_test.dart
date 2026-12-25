import 'dart:convert';
import 'dart:io';

import 'package:myou_server/hls_proxy_handler.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('hls_playlist_utils', () {
    test('rewriteHlsPlaylist rewrites segment lines and URI attributes', () {
      const playlist = '''
#EXTM3U
#EXT-X-MAP:URI="init.mp4"
seg0.ts
https://rr1.googlevideo.com/seg1.ts
''';
      final rewritten = rewriteHlsPlaylist(
        playlist,
        Uri.parse('https://manifest.googlevideo.com/api/index.m3u8'),
        'http://127.0.0.1:8090',
      );
      expect(rewritten, contains('URI="http://127.0.0.1:8090/hls_proxy?u='));
      expect(rewritten, contains('http://127.0.0.1:8090/hls_proxy?u='));
      expect(rewritten, isNot(contains('\nseg0.ts\n')));
    });

    test('isAllowedHlsUpstreamHost permits YouTube/extra hosts and blocks others', () {
      expect(isAllowedHlsUpstreamHost('rr1.googlevideo.com', const {}), isTrue);
      expect(isAllowedHlsUpstreamHost('i.ytimg.com', const {}), isTrue);
      expect(isAllowedHlsUpstreamHost('127.0.0.1', const {'127.0.0.1'}), isTrue);
      expect(isAllowedHlsUpstreamHost('169.254.169.254', const {}), isFalse);
      expect(isAllowedHlsUpstreamHost('evil-googlevideo.com', const {}), isFalse);
    });

    test('isAllowedHlsUpstreamUri enforces https, default port, and empty userInfo', () {
      expect(
        isAllowedHlsUpstreamUri(
          Uri.parse('https://rr1.googlevideo.com/videoplayback'),
          const {},
        ),
        isTrue,
      );
      expect(
        isAllowedHlsUpstreamUri(
          Uri.parse('http://rr1.googlevideo.com/videoplayback'),
          const {},
        ),
        isFalse,
      );
      expect(
        isAllowedHlsUpstreamUri(
          Uri.parse('https://rr1.googlevideo.com:8443/videoplayback'),
          const {},
        ),
        isFalse,
      );
      expect(
        isAllowedHlsUpstreamUri(
          Uri.parse('https://user@rr1.googlevideo.com/videoplayback'),
          const {},
        ),
        isFalse,
      );
      expect(
        isAllowedHlsUpstreamUri(
          Uri.parse('http://127.0.0.1:9000/seg.ts'),
          const {'127.0.0.1'},
        ),
        isTrue,
      );
    });
  });

  group('/hls_proxy SSRF redirect & upstream error guards', () {
    test('blocks HTTP 302 redirect to a disallowed internal host without hitting it', () async {
      final internalServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => internalServer.close(force: true));
      var internalHits = 0;
      internalServer.listen((req) async {
        internalHits++;
        req.response.write('secret');
        await req.response.close();
      });

      final redirectServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => redirectServer.close(force: true));
      redirectServer.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(
          HttpHeaders.locationHeader,
          'http://[::1]:${internalServer.port}/secret',
        );
        await req.response.close();
      });

      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final encoded = base64Url.encode(
        utf8.encode('http://127.0.0.1:${redirectServer.port}/start.ts'),
      );
      final res = await getJson(proxy.boundHttpPort, '/hls_proxy?u=$encoded');
      expect(res.statusCode, HttpStatus.forbidden);
      expect(res.json['error'], contains('disallowed redirect'));
      expect(internalHits, 0);
    });

    test('follows valid redirect between allowed hosts', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        if (req.uri.path == '/hop1.ts') {
          req.response.statusCode = HttpStatus.found;
          req.response.headers.set(HttpHeaders.locationHeader, '/hop2.ts');
          await req.response.close();
          return;
        }
        req.response.headers.contentType = ContentType('video', 'mp2t');
        req.response.write('SEGMENT_OK');
        await req.response.close();
      });

      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final encoded = base64Url.encode(
        utf8.encode('http://127.0.0.1:${upstream.port}/hop1.ts'),
      );
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final req = await http.getUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/hls_proxy?u=$encoded'),
      );
      final resp = await req.close();
      expect(resp.statusCode, HttpStatus.ok);
      expect(await utf8.decodeStream(resp), 'SEGMENT_OK');
    });

    test('returns 502 instead of 500 when /hls_proxy upstream fails to connect', () async {
      final closed = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final deadPort = closed.port;
      await closed.close(force: true);

      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(
            extraAllowedUpstreamHosts: {'127.0.0.1'},
            upstreamConnectTimeout: Duration(milliseconds: 300),
          ),
        ),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final encoded = base64Url.encode(utf8.encode('http://127.0.0.1:$deadPort/seg.ts'));
      final res = await getJson(proxy.boundHttpPort, '/hls_proxy?u=$encoded');
      expect(res.statusCode, HttpStatus.badGateway);
    });
  });

  group('/hls/ playlist route', () {
    test('GET /hls/<id>/<itag>.m3u8 decodes percent-encoded itags and returns UTF-8 playlist',
        () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\nseg0.ts\n');
        await req.response.close();
      });

      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'is_live': true,
              'formats': [
                {
                  'format_id': '234-1+alt',
                  'vcodec': 'none',
                  'acodec': 'none',
                  'protocol': 'm3u8_native',
                  'url': 'http://127.0.0.1:${upstream.port}/master.m3u8',
                },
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
      final okReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/hls/live1/234-1%2Balt.m3u8'),
      );
      final okResp = await okReq.close();
      expect(okResp.statusCode, HttpStatus.ok);
      expect(okResp.headers.contentType?.charset?.toLowerCase(), 'utf-8');
      expect(await utf8.decodeStream(okResp), contains('/hls_proxy?u='));

      final socket = await Socket.connect(InternetAddress.loopbackIPv4, proxy.boundHttpPort);
      addTearDown(socket.destroy);
      socket.write(
          'GET /hls/live1/234%ZZ.m3u8 HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n');
      await socket.flush();
      final rawResp = await utf8.decoder.bind(socket).join();
      expect(rawResp, startsWith('HTTP/1.1 404'));
    });

    test('GET /hls/<id>/<itag>.m3u8 blocks redirects to disallowed hosts', () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        req.response.statusCode = HttpStatus.found;
        req.response.headers.set(HttpHeaders.locationHeader, 'http://[::1]:9999/secret.m3u8');
        await req.response.close();
      });

      final runner = FakeYtDlpRunner()
        ..manifestBuilder = (videoId, _) => {
              'id': videoId,
              'is_live': true,
              'formats': [
                {
                  'format_id': '234',
                  'vcodec': 'none',
                  'acodec': 'none',
                  'protocol': 'm3u8_native',
                  'url': 'http://127.0.0.1:${upstream.port}/master.m3u8',
                },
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

      final res = await getJson(proxy.boundHttpPort, '/hls/live2/234.m3u8');
      expect(res.statusCode, HttpStatus.forbidden);
      expect(res.json['error'], contains('disallowed redirect'));
    });

    test('malformed nested .m3u8 URI returns 502 and HttpException errors redact signed URIs',
        () async {
      final upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => upstream.close(force: true));
      upstream.listen((req) async {
        req.response.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        req.response.write('#EXTM3U\nhttp://[::bad-uri\n');
        await req.response.close();
      });

      final proxy = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          stream: StreamProxyConfig(extraAllowedUpstreamHosts: {'127.0.0.1'}),
        ),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await proxy.start();
      addTearDown(proxy.stop);

      final encoded = base64Url.encode(
        utf8.encode('http://127.0.0.1:${upstream.port}/nested.m3u8?sig=SECRET_SIG'),
      );
      final res = await getJson(proxy.boundHttpPort, '/hls_proxy?u=$encoded');
      expect(res.statusCode, HttpStatus.badGateway);
      expect(res.json['error'], isNot(contains('SECRET_SIG')));

      final logs = await getJson(proxy.boundHttpPort, '/api/logs');
      final lines = (logs.json['logs'] as List<dynamic>).cast<String>();
      expect(lines.any((l) => l.contains('SECRET_SIG')), isFalse);
    });
  });
}
