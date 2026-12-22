import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) handler;
  bool closed = false;
  int requestsSent = 0;

  _TrackingClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requestsSent++;
    final resp = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient fresh-socket retry', () {
    test('recovers on TimeoutException by closing stale client and retrying resolveVideo with fresh client', () async {
      final createdClients = <_TrackingClient>[];
      int factoryCalls = 0;

      final client = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        initialRequestTimeout: const Duration(milliseconds: 50),
        retryRequestTimeout: const Duration(seconds: 2),
        retryDelay: Duration.zero,
        httpClientFactory: () {
          factoryCalls++;
          final index = createdClients.length;
          final tc = _TrackingClient((req) {
            if (index == 0) {
              // Hang indefinitely on the first client to simulate half-open socket.
              return Completer<http.Response>().future;
            }
            return Future.value(
              http.Response(
                jsonEncode({
                  'youtubeId': 'abc123',
                  'isLive': false,
                  'durationSeconds': 180,
                  'videoStreams': [
                    {'height': 1080, 'formatId': '137', 'url': 'http://192.168.31.49:8090/stream/abc123?itag=137'},
                  ],
                  'audioUrl': 'http://192.168.31.49:8090/stream/abc123?itag=140',
                }),
                200,
              ),
            );
          });
          createdClients.add(tc);
          return tc;
        },
      );
      addTearDown(client.dispose);

      expect(factoryCalls, 1);
      final resolved = await client.resolveVideo('abc123');

      expect(factoryCalls, 2);
      expect(createdClients[0].closed, isTrue);
      expect(createdClients[1].closed, isFalse);
      expect(resolved.youtubeId, 'abc123');
      expect(resolved.videoStreams.single.height, 1080);
      expect(client.isConnected, isTrue);
    });

    test('recovers on SocketException and ClientException across recommendations, search, channel, and health', () async {
      Future<void> verifyRecovery({
        required Object errorToThrow,
        required Future<void> Function(ProxyClient) action,
      }) async {
        final clients = <_TrackingClient>[];
        final proxy = ProxyClient(
          baseUrl: 'http://192.168.31.49:8090',
          retryDelay: Duration.zero,
          httpClientFactory: () {
            final index = clients.length;
            final tc = _TrackingClient((req) async {
              if (index == 0) throw errorToThrow;
              if (req.url.path == '/health') {
                return http.Response(jsonEncode({'status': 'ok'}), 200);
              }
              if (req.url.path.startsWith('/api/channel/')) {
                return http.Response(
                  jsonEncode({'channelId': 'UC123', 'channelName': 'Test', 'avatarUrl': '', 'videos': []}),
                  200,
                );
              }
              return http.Response(jsonEncode({'videos': []}), 200);
            });
            clients.add(tc);
            return tc;
          },
        );
        addTearDown(proxy.dispose);

        await action(proxy);
        expect(clients.length, 2);
        expect(clients[0].closed, isTrue);
        expect(clients[1].closed, isFalse);
        expect(proxy.isConnected, isTrue);
      }

      await verifyRecovery(
        errorToThrow: const SocketException('Broken pipe'),
        action: (p) => p.fetchRecommendations(),
      );
      await verifyRecovery(
        errorToThrow: http.ClientException('Connection closed before full header was received'),
        action: (p) => p.searchVideos('flutter'),
      );
      await verifyRecovery(
        errorToThrow: const SocketException('Connection reset by peer'),
        action: (p) => p.fetchChannelVideos('UC123'),
      );
      await verifyRecovery(
        errorToThrow: const SocketException('Network is unreachable'),
        action: (p) async {
          expect(await p.checkHealth(timeout: const Duration(seconds: 1)), isTrue);
        },
      );
    });

    test('does NOT retry on HTTP 4xx/5xx status errors and surfaces ProxyHttpException', () async {
      final clients = <_TrackingClient>[];
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final tc = _TrackingClient((_) async => http.Response('{"error":"upstream failed"}', 500));
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      await expectLater(
        () => proxy.resolveVideo('vid500'),
        throwsA(
          isA<ProxyHttpException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', 'upstream failed'),
        ),
      );
      expect(clients.length, 1);
      expect(clients.single.closed, isFalse);
    });

    test('surfaces transport error when initial and fresh-socket retries fail', () async {
      final clients = <_TrackingClient>[];
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final tc = _TrackingClient((_) async => throw const SocketException('No route to host'));
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      await expectLater(
        () => proxy.resolveVideo('vid_down'),
        throwsA(isA<SocketException>()),
      );
      expect(clients.length, 3);
      expect(clients[0].closed, isTrue);
      expect(clients[1].closed, isTrue);
      expect(proxy.isConnected, isFalse);
    });

    test('supports backward-compatible single injected httpClient without factory', () async {
      int attempts = 0;
      final mock = MockClient((req) async {
        attempts++;
        if (attempts == 1) throw const SocketException('Transient reset');
        return http.Response(jsonEncode({'videos': []}), 200);
      });

      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: mock,
        retryDelay: Duration.zero,
      );
      addTearDown(proxy.dispose);

      final videos = await proxy.fetchRecommendations();
      expect(videos, isEmpty);
      expect(attempts, 2);
    });

    test('setBaseUrl resets managed HTTP client pool when URL changes', () async {
      final clients = <_TrackingClient>[];
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClientFactory: () {
          final tc = _TrackingClient((_) async => http.Response(jsonEncode({'status': 'ok'}), 200));
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      expect(clients.length, 1);
      await proxy.setBaseUrl('http://100.64.0.10:8090');
      expect(clients.length, 2);
      expect(clients[0].closed, isTrue);
      expect(clients[1].closed, isFalse);

      // Same URL should not churn the pool unnecessarily.
      await proxy.setBaseUrl('http://100.64.0.10:8090/');
      expect(clients.length, 2);
    });

    test('dispose mid-flight aborts retry cleanly without spawning a new client', () async {
      final clients = <_TrackingClient>[];
      final firstCallStarted = Completer<void>();
      final firstCallError = Completer<http.Response>();

      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: const Duration(milliseconds: 50),
        httpClientFactory: () {
          final tc = _TrackingClient((_) {
            if (!firstCallStarted.isCompleted) firstCallStarted.complete();
            return firstCallError.future;
          });
          clients.add(tc);
          return tc;
        },
      );

      final future = proxy.fetchRecommendations();
      await firstCallStarted.future;
      proxy.dispose();
      firstCallError.completeError(const SocketException('aborted'));

      await expectLater(future, throwsA(isA<SocketException>()));
      expect(clients.length, 1);
      expect(clients.single.closed, isTrue);
    });

    test('concurrent failures sharing stale client trigger only one pool reset via ifSameAs', () async {
      final clients = <_TrackingClient>[];
      final releaseFirst = Completer<void>();
      int activeClientIndex = 0;

      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final index = activeClientIndex++;
          final tc = _TrackingClient((req) async {
            if (index == 0) {
              await releaseFirst.future;
              throw const SocketException('Stale keep-alive socket');
            }
            return http.Response(jsonEncode({'videos': []}), 200);
          });
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      final f1 = proxy.fetchRecommendations();
      final f2 = proxy.searchVideos('test');
      await Future<void>.delayed(Duration.zero);
      releaseFirst.complete();

      final results = await Future.wait([f1, f2]);
      expect(results[0], isEmpty);
      expect(results[1], isEmpty);
      expect(clients.length, 2);
      expect(clients[0].closed, isTrue);
      expect(clients[1].closed, isFalse);
    });

    test('dispose during retryDelay, attempt 2, checkHealth, or loadSavedBaseUrl never throws notifyListeners error', () async {
      // 1. Dispose during retryDelay after attempt 1 fails
      final retryDelayClients = <_TrackingClient>[];
      final proxyRetryDelay = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: const Duration(milliseconds: 60),
        httpClientFactory: () {
          final tc = _TrackingClient((_) async => throw const SocketException('fail1'));
          retryDelayClients.add(tc);
          return tc;
        },
      );
      final retryDelayFuture = proxyRetryDelay.fetchRecommendations();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      proxyRetryDelay.dispose();
      await expectLater(retryDelayFuture, throwsA(isA<SocketException>()));
      expect(retryDelayClients.length, 2);
      expect(retryDelayClients.every((c) => c.closed), isTrue);

      // 2. Dispose during attempt 2 while isConnected == true (triggers _setConnected catch path)
      int attempt2Calls = 0;
      final attempt2Started = Completer<void>();
      final attempt2Error = Completer<http.Response>();
      final proxyAttempt2 = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          return _TrackingClient((req) async {
            attempt2Calls++;
            if (req.url.path == '/health') {
              return http.Response(jsonEncode({'status': 'ok'}), 200);
            }
            if (attempt2Calls == 2) {
              throw const SocketException('attempt 1 transient');
            }
            if (!attempt2Started.isCompleted) attempt2Started.complete();
            return attempt2Error.future;
          });
        },
      );
      expect(await proxyAttempt2.checkHealth(), isTrue);
      final fAttempt2 = proxyAttempt2.fetchRecommendations();
      await attempt2Started.future;
      proxyAttempt2.dispose();
      attempt2Error.completeError(const SocketException('aborted attempt 2'));
      await expectLater(fAttempt2, throwsA(isA<SocketException>()));

      // 3. Dispose while checkHealth is failing after being connected
      final healthErr = Completer<http.Response>();
      int healthCall = 0;
      final proxyHealth = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () => _TrackingClient((_) {
          healthCall++;
          if (healthCall == 1) return Future.value(http.Response(jsonEncode({'status': 'ok'}), 200));
          return healthErr.future;
        }),
      );
      expect(await proxyHealth.checkHealth(), isTrue);
      final fHealth = proxyHealth.checkHealth();
      proxyHealth.dispose();
      healthErr.completeError(const SocketException('health aborted'));
      expect(await fHealth, isFalse);

      // 4. loadSavedBaseUrl resets pool when saved URL differs and respects dispose
      SharedPreferences.setMockInitialValues({'myou_proxy_base_url': 'http://10.0.0.99:8090'});
      final savedClients = <_TrackingClient>[];
      final proxySaved = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClientFactory: () {
          final tc = _TrackingClient((_) async => http.Response('{}', 200));
          savedClients.add(tc);
          return tc;
        },
      );
      await proxySaved.loadSavedBaseUrl();
      expect(proxySaved.baseUrl, 'http://10.0.0.99:8090');
      expect(savedClients.length, 2);
      expect(savedClients[0].closed, isTrue);
      proxySaved.dispose();

      final proxyLoadDisposed = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClientFactory: () => _TrackingClient((_) async => http.Response('{}', 200)),
      );
      final fLoad = proxyLoadDisposed.loadSavedBaseUrl();
      proxyLoadDisposed.dispose();
      await fLoad;
    });
  });
}
