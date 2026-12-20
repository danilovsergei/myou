import 'dart:convert';
import 'dart:io';

import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeYtDlpRunner implements YtDlpRunner {
  int recommendationsCalls = 0;
  int manifestCalls = 0;
  int? lastLimit;
  List<RecommendedVideo> recommendations = const [];
  Map<String, dynamic> Function(String videoId, int callIndex)? manifestBuilder;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    recommendationsCalls++;
    lastLimit = limit;
    return recommendations;
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    manifestCalls++;
    return manifestBuilder!(videoId, manifestCalls);
  }
}

void main() {
  group('ProcessYtDlpRunner args', () {
    test('buildRecommendationArgs passes browser cookies and skips download', () {
      final args = ProcessYtDlpRunner.buildRecommendationArgs(
        limit: 25,
        browser: 'chrome',
        denoPath: '/home/geonix/bin/deno',
      );
      expect(args, containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(args, containsAllInOrder(['--playlist-end', '25']));
      expect(args, contains('--flat-playlist'));
      expect(args, contains('--dump-json'));
      expect(args, containsAllInOrder(['--js-runtimes', 'deno:/home/geonix/bin/deno']));
      expect(args.last, 'https://www.youtube.com');
    });

    test('buildManifestArgs strictly omits any cookie flags unless browserForCookies is set', () {
      final args = ProcessYtDlpRunner.buildManifestArgs(
        'abc123',
        denoPath: '/home/geonix/bin/deno',
      );
      expect(args.any((a) => a.contains('cookie')), isFalse);
      expect(args, containsAllInOrder(['--js-runtimes', 'deno:/home/geonix/bin/deno']));
      expect(args.last, 'https://www.youtube.com/watch?v=abc123');

      final cookieArgs = ProcessYtDlpRunner.buildManifestArgs(
        'abc123',
        denoPath: '/home/geonix/bin/deno',
        browserForCookies: 'chrome',
      );
      expect(cookieArgs, containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(cookieArgs.last, 'https://www.youtube.com/watch?v=abc123');
    });

    test('extractVideoManifest succeeds cookieless without invoking cookies', () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpOverride: '/usr/bin/yt-dlp',
        denoOverride: '/usr/bin/deno',
        processRunnerOverride: (exe, args) async {
          calls.add(args);
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': 'abc',
              'formats': [
                {'format_id': '136', 'height': 720, 'url': 'https://example.com/v'}
              ],
            }),
            '',
          );
        },
      );

      final manifest = await runner.extractVideoManifest('abc');
      expect(manifest['id'], 'abc');
      expect(calls.length, 1);
      expect(calls.single.any((a) => a.contains('cookie')), isFalse);
    });

    test('extractVideoManifest falls back to Chrome cookies when cookieless fails', () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpOverride: '/usr/bin/yt-dlp',
        denoOverride: '/usr/bin/deno',
        processRunnerOverride: (exe, args) async {
          calls.add(args);
          if (calls.length == 1) {
            return ProcessResult(0, 1, '', 'ERROR: Sign in to confirm you are not a bot');
          }
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': 'bot_vid',
              'formats': [
                {'format_id': '18', 'height': 360, 'url': 'https://example.com/v'}
              ],
            }),
            '',
          );
        },
      );

      final manifest = await runner.extractVideoManifest('bot_vid');
      expect(manifest['id'], 'bot_vid');
      expect(calls.length, 2);
      expect(calls[0].any((a) => a.contains('cookie')), isFalse);
      expect(calls[1], containsAllInOrder(['--cookies-from-browser', 'chrome']));
    });
  });

  group('MyouProxyServer', () {
    late HttpServer upstream;
    late int upstreamPort;
    late _FakeYtDlpRunner runner;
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

      runner = _FakeYtDlpRunner()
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

      proxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: runner,
        transientRetryDelay: const Duration(milliseconds: 10),
        extraAllowedUpstreamHosts: {'127.0.0.1'},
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

    test('GET /api/resolve/<id> returns proxied URLs and /stream supports full, HEAD, and Range', () async {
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
      final proxyPath = Uri.parse(proxyLine.trim()).pathAndQuery;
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

  group('MyouProxyServer APK updates', () {
    late Directory tempBin;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      tempBin = await Directory.systemTemp.createTemp('myou_server_updates_');
      proxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: _FakeYtDlpRunner(),
        binDirsOverride: [tempBin.path],
      );
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
      await tempBin.delete(recursive: true);
    });

    Future<(int, Map<String, String>, List<int>)> req(
      String path, {
      String method = 'GET',
    }) async {
      final r = await http.openUrl(method, Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'));
      final resp = await r.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      final headers = <String, String>{};
      resp.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(','));
      return (resp.statusCode, headers, bytes);
    }

    test('GET /api/updates/latest returns 404 when no APKs exist and 200 when stamped APK is present', () async {
      final (s404, _, _) = await req('/api/updates/latest?target=phone&abi=arm64-v8a');
      expect(s404, HttpStatus.notFound);

      final apkBytes = utf8.encode('FAKE_APK_PAYLOAD');
      await File('${tempBin.path}/myou-arm64.apk').writeAsBytes(apkBytes);
      await File('${tempBin.path}/.myou-arm64.apk.version.json').writeAsString(
        jsonEncode({
          'version_name': '1.0.0',
          'build_number': '1797575000',
          'git_commit': '27f0ca8',
          'apk': 'myou-arm64.apk',
        }),
      );

      final (s200, _, body) = await req('/api/updates/latest?target=phone&abi=arm64-v8a');
      expect(s200, HttpStatus.ok);
      final json = jsonDecode(utf8.decode(body)) as Map<String, dynamic>;
      expect(json['version_name'], '1.0.0');
      expect(json['build_number'], '1797575000');
      expect(json['git_commit'], '27f0ca8');
      expect(json['apk_name'], 'myou-arm64.apk');
      expect(json['size_bytes'], apkBytes.length);
      expect(
        json['download_url'],
        'http://127.0.0.1:${proxy.boundHttpPort}/download/myou-arm64.apk',
      );

      final (dlStatus, dlHeaders, dlBody) = await req('/download/myou-arm64.apk');
      expect(dlStatus, HttpStatus.ok);
      expect(dlHeaders['content-type'], contains('application/vnd.android.package-archive'));
      expect(dlHeaders['content-length'], apkBytes.length.toString());
      expect(dlBody, apkBytes);

      final (headStatus, headHeaders, headBody) = await req('/download/myou-arm64.apk', method: 'HEAD');
      expect(headStatus, HttpStatus.ok);
      expect(headHeaders['content-length'], apkBytes.length.toString());
      expect(headBody, isEmpty);

      final (badStatus, _, _) = await req('/download/not_an_apk.txt');
      expect(badStatus, HttpStatus.notFound);

      final (malformedStatus, _, _) = await req('/download/%ZZ');
      expect(malformedStatus, anyOf(HttpStatus.badRequest, HttpStatus.notFound));

      final (traversalStatus, _, _) = await req('/download/..%2F..%2Fetc%2Fpasswd.apk');
      expect(traversalStatus, HttpStatus.notFound);
    });
  });

  group('MyouProxyServer logs', () {
    late _FakeYtDlpRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      runner = _FakeYtDlpRunner()
        ..recommendations = const [
          RecommendedVideo(
            id: 'logvid1',
            title: 'Logged Video',
            channel: 'Ch',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
        ]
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
                  'url': 'https://rr1.googlevideo.com/v',
                },
              ],
            };
      proxy = MyouProxyServer(httpPort: 0, udpPort: 0, runner: runner);
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
    });

    test('GET /api/logs returns recorded server activity entries', () async {
      Future<void> hit(String path) async {
        final r = await http.getUrl(Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'));
        final resp = await r.close();
        await resp.drain<void>();
      }

      await hit('/api/recommendations?limit=5');
      await hit('/api/resolve/logvid1');

      final logReq = await http.getUrl(Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/api/logs'));
      final logResp = await logReq.close();
      expect(logResp.statusCode, HttpStatus.ok);
      final body = await utf8.decodeStream(logResp);
      final json = jsonDecode(body) as Map<String, dynamic>;
      final logs = (json['logs'] as List<dynamic>).cast<String>();

      expect(logs, isNotEmpty);
      expect(logs.any((l) => l.contains('/api/recommendations')), isTrue);
      expect(logs.any((l) => l.contains('/api/resolve/logvid1')), isTrue);
      expect(logs.any((l) => l.contains('logvid1')), isTrue);
      expect(logs.any((l) => l.contains('/api/logs')), isFalse);
    });
  });

  group('MyouProxyServer fresh 403 backoff', () {
    test('defaults transientRetryDelay to at least 1500ms to clear YouTube warm-up gate', () {
      expect(
        MyouProxyServer().transientRetryDelay,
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

      final runner = _FakeYtDlpRunner()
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

      final coldProxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: runner,
        transientRetryDelay: const Duration(milliseconds: 10),
        extraAllowedUpstreamHosts: {'127.0.0.1'},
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

      final logReq = await http.getUrl(
        Uri.parse('http://127.0.0.1:${coldProxy.boundHttpPort}/api/logs'),
      );
      final logResp = await logReq.close();
      final logJson = jsonDecode(await utf8.decodeStream(logResp)) as Map<String, dynamic>;
      final logs = (logJson['logs'] as List<dynamic>).cast<String>();
      expect(logs.any((l) => l.contains('Transient 403 recovered')), isTrue);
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

      final runner = _FakeYtDlpRunner()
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

      final blockingProxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: runner,
        transientRetryDelay: const Duration(milliseconds: 10),
        extraAllowedUpstreamHosts: {'127.0.0.1'},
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
}

extension on Uri {
  String get pathAndQuery => hasQuery ? '$path?$query' : path;
}
