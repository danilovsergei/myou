import 'dart:convert';
import 'dart:io';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/update_catalog.dart';
import 'package:test/test.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('MyouProxyServer APK updates', () {
    late Directory tempBin;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      tempBin = await Directory.systemTemp.createTemp('myou_server_updates_');
      proxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          binDirs: [tempBin.path],
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
        ),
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
      final r =
          await http.openUrl(method, Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'));
      final resp = await r.close();
      final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
      final headers = <String, String>{};
      resp.headers.forEach((k, v) => headers[k.toLowerCase()] = v.join(','));
      return (resp.statusCode, headers, bytes);
    }

    Future<void> writeStampedApk(List<int> apkBytes) async {
      await File('${tempBin.path}/myou-arm64.apk').writeAsBytes(apkBytes);
      await File('${tempBin.path}/.myou-arm64.apk.version.json').writeAsString(
        jsonEncode({
          'version_name': '1.0.0',
          'build_number': '1797575000',
          'git_commit': '27f0ca8',
          'apk': 'myou-arm64.apk',
        }),
      );
    }

    test('GET /api/updates/latest returns 404 when no safe APKs exist', () async {
      await File('${tempBin.path}/bad name!.apk').writeAsBytes([1, 2, 3]);
      final res404 = await getJson(
        proxy.boundHttpPort,
        '/api/updates/latest?target=phone&abi=arm64-v8a',
        client: http,
      );
      expect(res404.statusCode, HttpStatus.notFound);
      expect(UpdateCatalog(binDirs: [tempBin.path]).hasAnyApk(), isFalse);
    });

    test('GET /api/updates/latest returns stamped APK metadata', () async {
      final apkBytes = utf8.encode('FAKE_APK_PAYLOAD');
      await writeStampedApk(apkBytes);

      final res200 = await getJson(
        proxy.boundHttpPort,
        '/api/updates/latest?target=phone&abi=arm64-v8a',
        client: http,
      );
      expect(res200.statusCode, HttpStatus.ok);
      final json = res200.json;
      expect(json['version_name'], '1.0.0');
      expect(json['build_number'], '1797575000');
      expect(json['git_commit'], '27f0ca8');
      expect(json['apk_name'], 'myou-arm64.apk');
      expect(json['size_bytes'], apkBytes.length);
      expect(
        json['download_url'],
        'http://127.0.0.1:${proxy.boundHttpPort}/download/myou-arm64.apk',
      );
    });

    test('GET and HEAD /download serve stamped APK bytes and headers', () async {
      final apkBytes = utf8.encode('FAKE_APK_PAYLOAD');
      await writeStampedApk(apkBytes);

      final (dlStatus, dlHeaders, dlBody) = await req('/download/myou-arm64.apk');
      expect(dlStatus, HttpStatus.ok);
      expect(dlHeaders['content-type'], contains('application/vnd.android.package-archive'));
      expect(dlHeaders['content-length'], apkBytes.length.toString());
      expect(dlBody, apkBytes);

      final (headStatus, headHeaders, headBody) =
          await req('/download/myou-arm64.apk', method: 'HEAD');
      expect(headStatus, HttpStatus.ok);
      expect(headHeaders['content-length'], apkBytes.length.toString());
      expect(headBody, isEmpty);
    });

    test('GET /download rejects non-APK, malformed encoding, and path traversal', () async {
      final (badStatus, _, _) = await req('/download/not_an_apk.txt');
      expect(badStatus, HttpStatus.notFound);

      final (malformedStatus, _, _) = await req('/download/%ZZ');
      expect(malformedStatus, HttpStatus.notFound);

      final (traversalStatus, _, _) = await req('/download/..%2F..%2Fetc%2Fpasswd.apk');
      expect(traversalStatus, HttpStatus.notFound);
    });
  });

  group('MyouProxyServer logs', () {
    late FakeYtDlpRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      runner = FakeYtDlpRunner()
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
      proxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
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
    });

    test('GET /api/logs returns recorded server activity entries', () async {
      Future<void> hit(String path) async {
        final r = await http.getUrl(Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'));
        final resp = await r.close();
        await resp.drain<void>();
      }

      await hit('/api/recommendations?limit=5');
      await hit('/api/resolve/logvid1');

      final logRes = await getJson(proxy.boundHttpPort, '/api/logs', client: http);
      expect(logRes.statusCode, HttpStatus.ok);
      final logs = (logRes.json['logs'] as List<dynamic>).cast<String>();

      expect(logs, isNotEmpty);
      expect(logs.any((l) => l.contains('/api/recommendations')), isTrue);
      expect(logs.any((l) => l.contains('/api/resolve/logvid1')), isTrue);
      expect(logs.any((l) => l.contains('logvid1')), isTrue);
      expect(logs.any((l) => l.contains('/api/logs')), isFalse);
    });

    test('POST /api/logs/upload returns 408 when request body stalls past bodyReadTimeout',
        () async {
      final slowServer = MyouProxyServer.forTesting(
        config: const MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          bodyReadTimeout: Duration(milliseconds: 80),
        ),
      );
      await slowServer.start();
      addTearDown(slowServer.stop);

      final socket = await Socket.connect('127.0.0.1', slowServer.boundHttpPort);
      addTearDown(socket.destroy);
      socket.write(
        'POST /api/logs/upload HTTP/1.1\r\n'
        'Host: 127.0.0.1\r\n'
        'Content-Type: application/json\r\n'
        'Content-Length: 100\r\n'
        '\r\n'
        '{"partial":',
      );
      await socket.flush();

      final response = await utf8.decoder.bind(socket).join().timeout(const Duration(seconds: 3));
      expect(response, contains('408'));
      expect(response, contains('request body timed out'));
    });
  });

  group('runCleanupCallbacks', () {
    test('invokes every callback and rethrows the first error', () {
      final ran = <String>[];
      final errors = <String>[];

      expect(
        () => runCleanupCallbacks(
          [
            () => ran.add('first'),
            () {
              ran.add('second');
              throw StateError('boom-1');
            },
            () {
              ran.add('third');
              throw ArgumentError('boom-2');
            },
            () => ran.add('fourth'),
          ],
          onError: (e, _) => errors.add(e.toString()),
        ),
        throwsA(isA<StateError>().having((e) => e.message, 'message', 'boom-1')),
      );

      expect(ran, ['first', 'second', 'third', 'fourth']);
      expect(errors, hasLength(2));
      expect(errors[0], contains('boom-1'));
      expect(errors[1], contains('boom-2'));
    });
  });
}
