import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/log_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_shared_preferences_store.dart';
import 'test_helpers/tracking_http_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient.setBaseUrl', () {
    test('resets isConnected when switching to a different server URL', () async {
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{"status":"ok"}', 200)),
      );
      addTearDown(client.dispose);
      expect(await client.checkHealth(), isTrue);
      await client.setBaseUrl('http://127.0.0.1:8090/');
      expect(client.isConnected, isTrue);
      await client.setBaseUrl('http://127.0.0.1:8099');
      expect(client.isConnected, isFalse);
    });

    test('clears watchProgress when switching to a different server URL', () async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);

      proxy.watchProgress.record(
        videoId: 'vid_a',
        position: const Duration(seconds: 120),
        duration: const Duration(seconds: 600),
      );
      expect(proxy.watchProgress.progressFor('vid_a')?.resumePositionSeconds, 120);

      await proxy.setBaseUrl('http://127.0.0.1:8090/');
      expect(proxy.watchProgress.progressFor('vid_a')?.resumePositionSeconds, 120);

      await proxy.setBaseUrl('http://192.0.2.2:8090');
      expect(proxy.watchProgress.progressFor('vid_a'), isNull);
    });

    test('ignores stale in-flight checkHealth mutations after switching servers', () async {
      final oldGate = Completer<http.Response>();
      final oldStarted = Completer<void>();
      addTearDown(() {
        if (!oldGate.isCompleted) oldGate.complete(http.Response('{}', 500));
      });
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        maxRetries: 0,
        httpClient: MockClient((req) {
          if (req.url.port == 8090) {
            if (!oldStarted.isCompleted) oldStarted.complete();
            return oldGate.future;
          }
          return Future.value(http.Response('{"status":"ok","voice_transcribe":true}', 200));
        }),
      );
      addTearDown(proxy.dispose);

      final oldHealth = proxy.checkHealth();
      await oldStarted.future;

      await proxy.setBaseUrl('http://127.0.0.1:8099');
      expect(await proxy.checkHealth(), isTrue);
      expect(proxy.isConnected, isTrue);
      expect(proxy.voiceTranscribeAvailable, isTrue);

      oldGate.complete(http.Response('{"status":"ok","voice_transcribe":false}', 200));
      await oldHealth;
      expect(proxy.isConnected, isTrue);
      expect(proxy.voiceTranscribeAvailable, isTrue);
    });
  });

  group('ProxyClient retry and health cap', () {
    test('survives 2 consecutive transport failures and succeeds on attempt 3', () async {
      final clients = <TrackingHttpClient>[];
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final idx = clients.length;
          final tc = TrackingHttpClient((_) async {
            if (idx < 2) {
              throw const SocketException('Temporary VPN blip');
            }
            return http.Response(jsonEncode({'videos': []}), 200);
          });
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      final videos = await proxy.fetchRecommendations();
      expect(videos, isEmpty);
      expect(clients.length, 3);
      expect(clients[0].closed, isTrue);
      expect(clients[1].closed, isTrue);
      expect(clients[2].closed, isFalse);
      expect(proxy.isConnected, isTrue);
    });

    test('checkHealth caps retries at 1 so unreachable startup stays fast', () async {
      final clients = <TrackingHttpClient>[];
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        maxRetries: 2,
        httpClientFactory: () {
          final tc = TrackingHttpClient((_) async => throw const SocketException('unreachable'));
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      expect(await proxy.checkHealth(timeout: const Duration(milliseconds: 100)), isFalse);
      expect(clients.length, 2);
    });
  });

  group('ProxyClient.fetchChannelVideos', () {
    test('parses response JSON, encodes @handles, and throws on non-200 status', () async {
      final okClient = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/channel/UCuAXFkgsw1L7xaCfnd5JJOw/videos');
          return http.Response(
            jsonEncode({
              'channelId': 'UCuAXFkgsw1L7xaCfnd5JJOw',
              'channelName': 'Rick Astley',
              'avatarUrl': 'https://yt3.googleusercontent.com/avatar',
              'videos': [
                {
                  'id': 'vNew',
                  'title': 'Newest Song',
                  'channel': 'Rick Astley',
                  'channelId': 'UCuAXFkgsw1L7xaCfnd5JJOw',
                  'thumbnailUrl': 'https://i.ytimg.com/vi/vNew/hq720.jpg',
                  'durationSeconds': 180,
                  'durationText': '3:00',
                  'isLive': false,
                },
              ],
            }),
            200,
          );
        }),
      );
      addTearDown(okClient.dispose);

      final parsed = await okClient.fetchChannelVideos('UCuAXFkgsw1L7xaCfnd5JJOw');
      expect(parsed.channelName, 'Rick Astley');
      expect(parsed.avatarUrl, 'https://yt3.googleusercontent.com/avatar');
      expect(parsed.videos.single.id, 'vNew');

      final errClient = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient(
          (_) async => http.Response(jsonEncode({'error': 'channel unavailable'}), 502),
        ),
      );
      addTearDown(errClient.dispose);
      await expectLater(
        () => errClient.fetchChannelVideos('UCuAXFkgsw1L7xaCfnd5JJOw'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
      );

      final handleClient = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          expect(req.url.path, '/api/channel/%40RickAstleyYT/videos');
          expect(req.url.queryParameters['refresh'], '1');
          return http.Response(
            jsonEncode({
              'channelId': '@RickAstleyYT',
              'channelName': 'Rick Astley',
              'avatarUrl': '',
              'videos': const [],
            }),
            200,
          );
        }),
      );
      addTearDown(handleClient.dispose);
      final handleParsed = await handleClient.fetchChannelVideos('@RickAstleyYT', refresh: true);
      expect(handleParsed.channelId, '@RickAstleyYT');
    });
  });

  group('ProxyClient browse methods', () {
    MockClient buildBrowseMock(List<Uri> requestedUris) => MockClient((req) async {
      requestedUris.add(req.url);
      if (req.url.path == '/api/subscriptions') {
        return http.Response(
          jsonEncode({
            'videos': [
              {'id': 's1', 'title': 'S'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/history') {
        return http.Response(
          jsonEncode({
            'videos': [
              {'id': 'h1', 'title': 'H'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/playlists') {
        return http.Response(
          jsonEncode({
            'playlists': [
              {'id': 'WL', 'title': 'Watch later'},
            ],
          }),
          200,
        );
      }
      if (req.url.path == '/api/playlists/PL_123/videos' ||
          req.url.path == '/api/playlists/PL%201%2F2/videos') {
        return http.Response(
          jsonEncode({
            'playlistId': 'PL_123',
            'title': 'My List',
            'videos': [
              {'id': 'p1', 'title': 'P'},
            ],
          }),
          200,
        );
      }
      return http.Response(jsonEncode({'error': 'cookie expired'}), 503);
    });

    test('calls browse list endpoints with query params', () async {
      final requestedUris = <Uri>[];
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: buildBrowseMock(requestedUris),
      );
      addTearDown(client.dispose);

      expect((await client.fetchSubscriptions(limit: 12, refresh: true)).single.id, 's1');
      expect(requestedUris.last.queryParameters, {'limit': '12', 'refresh': '1'});
      expect((await client.fetchHistory(limit: 15)).single.id, 'h1');
      expect(requestedUris.last.queryParameters, {'limit': '15'});
      expect((await client.fetchPlaylists(limit: 20, refresh: true)).single.id, 'WL');
      expect(requestedUris.last.queryParameters, {'limit': '20', 'refresh': '1'});
    });

    test('URL-encodes playlist IDs and propagates HTTP 503 errors', () async {
      final requestedUris = <Uri>[];
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: buildBrowseMock(requestedUris),
      );
      addTearDown(client.dispose);

      final pv = await client.fetchPlaylistVideos('PL_123', limit: 25);
      expect(pv.playlistId, 'PL_123');
      expect(pv.videos.single.id, 'p1');
      expect(requestedUris.last.queryParameters, {'limit': '25'});

      await client.fetchPlaylistVideos('PL 1/2');
      expect(requestedUris.last.path, '/api/playlists/PL%201%2F2/videos');

      await expectLater(
        () => client.fetchPlaylistVideos('BAD_ID'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });
  });

  group('ProxyClient transcribeAudio & discoverOnLan guards', () {
    test('transcribeAudio rejects non-object JSON and disposed clients', () async {
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('["not-an-object"]', 200)),
      );
      await expectLater(
        () => proxy.transcribeAudio(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<FormatException>()),
      );

      proxy.dispose();
      await expectLater(
        () => proxy.transcribeAudio(Uint8List.fromList([1, 2, 3, 4])),
        throwsA(isA<StateError>()),
      );
    });

    test('discoverOnLan ignores stale result when setBaseUrl ran mid-discovery', () async {
      final gate = Completer<String?>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(null);
      });
      final proxy = ProxyClient(
        baseUrl: 'http://10.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
        lanDiscoverer: ({int udpPort = 8091, Duration timeout = const Duration(seconds: 2)}) =>
            gate.future,
      );
      addTearDown(proxy.dispose);

      final discoveryFuture = proxy.discoverOnLan();
      await proxy.setBaseUrl('http://10.0.0.99:8090');
      gate.complete('http://10.0.0.50:8090');

      expect(await discoveryFuture, isNull);
      expect(proxy.baseUrl, 'http://10.0.0.99:8090');
      expect(proxy.isConnected, isFalse);
    });

    test('discoverOnLan ignores stale result when same-URL setBaseUrl ran mid-discovery', () async {
      final gate = Completer<String?>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete(null);
      });
      final proxy = ProxyClient(
        baseUrl: 'http://10.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
        lanDiscoverer: ({int udpPort = 8091, Duration timeout = const Duration(seconds: 2)}) =>
            gate.future,
      );
      addTearDown(proxy.dispose);

      final discoveryFuture = proxy.discoverOnLan();
      await proxy.setBaseUrl('http://10.0.0.1:8090');
      gate.complete('http://10.0.0.50:8090');

      expect(await discoveryFuture, isNull);
      expect(proxy.baseUrl, 'http://10.0.0.1:8090');
    });

    test('loadSavedBaseUrl swallows SharedPreferences errors without throwing', () async {
      final throwingStore = FakeSharedPreferencesStore(throwOnGetAll: true);
      installFakeSharedPreferencesStore(throwingStore);

      final proxy = ProxyClient(
        baseUrl: 'http://10.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);

      await expectLater(proxy.loadSavedBaseUrl(), completes);
      expect(throwingStore.getAllCalled, isTrue);
      expect(proxy.baseUrl, 'http://10.0.0.1:8090');
    });

    test('search retry logs ClientException message without leaking query URI', () async {
      const secret = 'secret_client_exc_tok';
      final beforeCount = LogService.instance.logs.length;
      var calls = 0;
      final httpClient = MockClient((req) async {
        calls++;
        if (calls == 1) {
          throw http.ClientException('connection reset', req.url);
        }
        return http.Response(jsonEncode({'channels': [], 'videos': []}), 200);
      });
      addTearDown(httpClient.close);
      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        maxRetries: 1,
        retryDelay: Duration.zero,
        httpClient: httpClient,
      );
      addTearDown(proxy.dispose);

      final res = await proxy.search(secret, limit: 5);
      expect(res.videos, isEmpty);
      expect(calls, 2);

      final newLogs = LogService.instance.logs.skip(beforeCount).map((e) => e.message).toList();
      expect(newLogs.any((m) => m.contains('ClientException: connection reset')), isTrue);
      for (final msg in newLogs) {
        expect(msg, isNot(contains(secret)));
        expect(msg, isNot(contains('?q=')));
      }
    });
  });
}
