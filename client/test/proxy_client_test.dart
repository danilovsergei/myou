import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/tracking_http_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient API calls', () {
    test('fetchRecommendations parses videos JSON', () async {
      final mockHttp = MockClient((req) async {
        expect(req.url.path, '/api/recommendations');
        expect(req.url.queryParameters['limit'], '30');
        return http.Response(
          jsonEncode({
            'videos': [
              const RecommendedVideo(
                id: 'Inip__dqm5Q',
                title: 'Sample Video',
                channel: 'Channel A',
                thumbnailUrl: 'https://i.ytimg.com/vi/Inip__dqm5Q/hqdefault.jpg',
                durationSeconds: 49,
                durationText: '0:49',
                isLive: false,
              ).toJson(),
            ],
          }),
          200,
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockHttp);
      addTearDown(client.dispose);
      final videos = await client.fetchRecommendations();

      expect(videos.length, 1);
      expect(videos.first.id, 'Inip__dqm5Q');
      expect(videos.first.title, 'Sample Video');
      expect(videos.first.channel, 'Channel A');
      expect(videos.first.durationText, '0:49');
    });

    test('resolveVideo parses videoStreams and audioUrl', () async {
      final mockHttp = MockClient((req) async {
        expect(req.url.path, '/api/resolve/abc123');
        return http.Response(
          jsonEncode(
            const ResolvedStreamData(
              youtubeId: 'abc123',
              isLive: false,
              durationSeconds: 125,
              videoStreams: [
                VideoStreamOption(
                  height: 1080,
                  formatId: '137',
                  url: 'http://127.0.0.1:8090/stream/abc123?itag=137',
                ),
                VideoStreamOption(
                  height: 720,
                  formatId: '136',
                  url: 'http://127.0.0.1:8090/stream/abc123?itag=136',
                ),
              ],
              audioUrl: 'http://127.0.0.1:8090/stream/abc123?itag=140',
            ).toJson(),
          ),
          200,
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockHttp);
      addTearDown(client.dispose);
      final resolved = await client.resolveVideo('abc123');

      expect(resolved.youtubeId, 'abc123');
      expect(resolved.isLive, isFalse);
      expect(resolved.durationSeconds, 125);
      expect(resolved.videoStreams.length, 2);
      expect(resolved.videoStreams.first.height, 1080);
      expect(resolved.audioUrl, 'http://127.0.0.1:8090/stream/abc123?itag=140');
    });

    test('throws descriptive ProxyHttpException including status code on error', () async {
      final mockHttp = MockClient((req) async => http.Response('{"error":"boom"}', 502));
      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockHttp);
      addTearDown(client.dispose);

      await expectLater(
        () => client.fetchRecommendations(),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
      );
    });

    test('persists and loads custom server URL via SharedPreferences', () async {
      final client1 = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      addTearDown(client1.dispose);
      await client1.setBaseUrl('192.0.2.55:8092');
      expect(client1.baseUrl, 'http://192.0.2.55:8092');

      final client2 = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      addTearDown(client2.dispose);
      await client2.loadSavedBaseUrl();
      expect(client2.baseUrl, 'http://192.0.2.55:8092');
    });

    test('checkHealth respects maxRetries=0 without spawning a retry client', () async {
      var created = 0;
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        maxRetries: 0,
        httpClientFactory: () {
          created++;
          return MockClient((_) async => throw const SocketException('unreachable'));
        },
      );
      addTearDown(proxy.dispose);

      expect(await proxy.checkHealth(timeout: const Duration(milliseconds: 100)), isFalse);
      expect(created, 1);
    });
  });

  group('ProxyClient fresh-socket retry', () {
    test(
      'recovers on TimeoutException by closing stale client and retrying resolveVideo with fresh client',
      () async {
        final createdClients = <TrackingHttpClient>[];
        int factoryCalls = 0;

        final client = ProxyClient.withClientFactory(
          baseUrl: 'http://127.0.0.1:8090',
          initialRequestTimeout: const Duration(milliseconds: 50),
          retryRequestTimeout: const Duration(seconds: 2),
          retryDelay: Duration.zero,
          httpClientFactory: () {
            factoryCalls++;
            final index = createdClients.length;
            final tc = TrackingHttpClient((req) {
              if (index == 0) {
                // Hang indefinitely on the first client to simulate half-open socket.
                return Completer<http.Response>().future;
              }
              return Future.value(
                http.Response(
                  jsonEncode(
                    const ResolvedStreamData(
                      youtubeId: 'abc123',
                      isLive: false,
                      durationSeconds: 180,
                      videoStreams: [
                        VideoStreamOption(
                          height: 1080,
                          formatId: '137',
                          url: 'http://127.0.0.1:8090/stream/abc123?itag=137',
                        ),
                      ],
                      audioUrl: 'http://127.0.0.1:8090/stream/abc123?itag=140',
                    ).toJson(),
                  ),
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
      },
    );

    test(
      'recovers on SocketException and ClientException across recommendations, search, channel, and health',
      () async {
        Future<void> verifyRecovery({
          required Exception errorToThrow,
          required Future<void> Function(ProxyClient) action,
        }) async {
          final clients = <TrackingHttpClient>[];
          final proxy = ProxyClient.withClientFactory(
            baseUrl: 'http://127.0.0.1:8090',
            retryDelay: Duration.zero,
            httpClientFactory: () {
              final index = clients.length;
              final tc = TrackingHttpClient((req) async {
                if (index == 0) throw errorToThrow;
                if (req.url.path == '/health') {
                  return http.Response(jsonEncode({'status': 'ok'}), 200);
                }
                if (req.url.path.startsWith('/api/channel/')) {
                  return http.Response(
                    jsonEncode(
                      const ChannelVideosData(
                        channelId: 'UC123',
                        channelName: 'Test',
                        avatarUrl: '',
                        videos: [],
                      ).toJson(),
                    ),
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
          action: (p) => p.search('flutter'),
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
      },
    );

    test('does NOT retry on HTTP 4xx/5xx status errors and surfaces ProxyHttpException', () async {
      final clients = <TrackingHttpClient>[];
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final tc = TrackingHttpClient(
            (_) async => http.Response('{"error":"upstream failed"}', 500),
          );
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
      final clients = <TrackingHttpClient>[];
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () {
          final tc = TrackingHttpClient(
            (_) async => throw const SocketException('No route to host'),
          );
          clients.add(tc);
          return tc;
        },
      );
      addTearDown(proxy.dispose);

      await expectLater(() => proxy.resolveVideo('vid_down'), throwsA(isA<SocketException>()));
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
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: mock,
        retryDelay: Duration.zero,
      );
      addTearDown(proxy.dispose);

      final videos = await proxy.fetchRecommendations();
      expect(videos, isEmpty);
      expect(attempts, 2);
    });

    test('setBaseUrl resets managed HTTP client pool when URL changes', () async {
      final clients = <TrackingHttpClient>[];
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        httpClientFactory: () {
          final tc = TrackingHttpClient(
            (_) async => http.Response(jsonEncode({'status': 'ok'}), 200),
          );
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
      final clients = <TrackingHttpClient>[];
      final firstCallStarted = Completer<void>();
      final firstCallError = Completer<http.Response>();

      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: const Duration(milliseconds: 50),
        httpClientFactory: () {
          final tc = TrackingHttpClient((_) {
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

    test(
      'concurrent failures sharing stale client trigger only one pool reset via ifSameAs',
      () async {
        final clients = <TrackingHttpClient>[];
        final releaseFirst = Completer<void>();
        final bothEntered = Completer<void>();
        var enteredCount = 0;
        int activeClientIndex = 0;

        final proxy = ProxyClient.withClientFactory(
          baseUrl: 'http://127.0.0.1:8090',
          retryDelay: Duration.zero,
          httpClientFactory: () {
            final index = activeClientIndex++;
            final tc = TrackingHttpClient((req) async {
              if (index == 0) {
                enteredCount++;
                if (enteredCount == 2 && !bothEntered.isCompleted) {
                  bothEntered.complete();
                }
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
        final f2 = proxy.search('test');
        await bothEntered.future;
        releaseFirst.complete();

        final results = await Future.wait([f1, f2]);
        expect(results[0], isEmpty);
        expect((results[1] as SearchResults).videos, isEmpty);
        expect(clients.length, 2);
        expect(clients[0].closed, isTrue);
        expect(clients[1].closed, isFalse);
      },
    );

    test('dispose during retryDelay aborts without throwing notifyListeners error', () async {
      final retryDelayClients = <TrackingHttpClient>[];
      final secondClientCreated = Completer<void>();
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: const Duration(milliseconds: 50),
        httpClientFactory: () {
          final tc = TrackingHttpClient((_) async => throw const SocketException('fail1'));
          retryDelayClients.add(tc);
          if (retryDelayClients.length == 2 && !secondClientCreated.isCompleted) {
            secondClientCreated.complete();
          }
          return tc;
        },
      );
      final future = proxy.fetchRecommendations();
      await secondClientCreated.future;
      proxy.dispose();
      await expectLater(future, throwsA(isA<SocketException>()));
      expect(retryDelayClients.length, 2);
      expect(retryDelayClients.every((c) => c.closed), isTrue);
    });

    test('dispose during attempt 2 while connected does not throw notifyListeners error', () async {
      var attempt2Calls = 0;
      final attempt2Started = Completer<void>();
      final attempt2Error = Completer<http.Response>();
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () => TrackingHttpClient((req) async {
          attempt2Calls++;
          if (req.url.path == '/health') {
            return http.Response(jsonEncode({'status': 'ok'}), 200);
          }
          if (attempt2Calls == 2) {
            throw const SocketException('attempt 1 transient');
          }
          if (!attempt2Started.isCompleted) attempt2Started.complete();
          return attempt2Error.future;
        }),
      );
      expect(await proxy.checkHealth(), isTrue);
      final future = proxy.fetchRecommendations();
      await attempt2Started.future;
      proxy.dispose();
      attempt2Error.completeError(const SocketException('aborted attempt 2'));
      await expectLater(future, throwsA(isA<SocketException>()));
    });

    test('dispose while checkHealth is failing returns false without throwing', () async {
      final healthErr = Completer<http.Response>();
      var healthCall = 0;
      final proxy = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        retryDelay: Duration.zero,
        httpClientFactory: () => TrackingHttpClient((_) {
          healthCall++;
          if (healthCall == 1) {
            return Future.value(http.Response(jsonEncode({'status': 'ok'}), 200));
          }
          return healthErr.future;
        }),
      );
      expect(await proxy.checkHealth(), isTrue);
      final future = proxy.checkHealth();
      proxy.dispose();
      healthErr.completeError(const SocketException('health aborted'));
      expect(await future, isFalse);
    });

    test('loadSavedBaseUrl resets pool when saved URL differs and respects dispose', () async {
      SharedPreferences.setMockInitialValues({'myou_proxy_base_url': 'http://192.0.2.99:8090'});
      final savedClients = <TrackingHttpClient>[];
      final proxySaved = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        httpClientFactory: () {
          final tc = TrackingHttpClient((_) async => http.Response('{}', 200));
          savedClients.add(tc);
          return tc;
        },
      );
      addTearDown(proxySaved.dispose);
      await proxySaved.loadSavedBaseUrl();
      expect(proxySaved.baseUrl, 'http://192.0.2.99:8090');
      expect(savedClients.length, 2);
      expect(savedClients[0].closed, isTrue);

      final proxyLoadDisposed = ProxyClient.withClientFactory(
        baseUrl: 'http://127.0.0.1:8090',
        httpClientFactory: () => TrackingHttpClient((_) async => http.Response('{}', 200)),
      );
      final fLoad = proxyLoadDisposed.loadSavedBaseUrl();
      proxyLoadDisposed.dispose();
      await fLoad;
      expect(proxyLoadDisposed.baseUrl, 'http://127.0.0.1:8090');
    });

    test(
      'dispose while checkHealth is in flight skips voiceTranscribeAvailable mutation',
      () async {
        final pending = Completer<http.Response>();
        final proxy = ProxyClient(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) => pending.future),
        );
        final future = proxy.checkHealth();
        proxy.dispose();
        pending.complete(
          http.Response(jsonEncode({'status': 'ok', 'voice_transcribe': true}), 200),
        );
        expect(await future, isTrue);
        expect(proxy.voiceTranscribeAvailable, isNull);
        expect(proxy.isConnected, isFalse);
      },
    );
  });

  group('ProxyClient.fetchRelatedVideos', () {
    test('requests /api/related/<id> with limit and refresh and parses videos', () async {
      http.Request? captured;
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          captured = req;
          return http.Response(
            jsonEncode({
              'videoId': 'vid123',
              'videos': [
                {
                  'id': 'rel1',
                  'title': 'Related Video 1',
                  'channel': 'Rel Chan',
                  'channelId': 'UC_REL',
                  'thumbnailUrl': 'https://i.ytimg.com/vi/rel1/hqdefault.jpg',
                  'durationSeconds': 185,
                  'durationText': '3:05',
                  'isLive': false,
                  'uploadDate': '2d ago',
                },
              ],
              'cached': false,
            }),
            200,
          );
        }),
      );
      addTearDown(client.dispose);

      final videos = await client.fetchRelatedVideos('vid123', limit: 15, refresh: true);
      expect(captured, isNotNull);
      expect(captured!.method, 'GET');
      expect(
        captured!.url.toString(),
        'http://127.0.0.1:8090/api/related/vid123?limit=15&refresh=1',
      );
      expect(videos.length, 1);
      expect(videos.single.id, 'rel1');
      expect(videos.single.title, 'Related Video 1');
      expect(videos.single.durationSeconds, 185);
      expect(videos.single.uploadDate, '2d ago');
    });

    test('throws ProxyHttpException preserving server error text on non-200', () async {
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async {
          return http.Response(jsonEncode({'error': 'upstream failed'}), 502);
        }),
      );
      addTearDown(client.dispose);

      await expectLater(
        () => client.fetchRelatedVideos('vid123'),
        throwsA(
          isA<ProxyHttpException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.message, 'message', 'upstream failed'),
        ),
      );
    });
  });

  group('ProxyClient.reportWatchProgress', () {
    test('POSTs JSON payload with expected headers and body', () async {
      http.Request? captured;
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          captured = req;
          return http.Response('{"status":"accepted"}', 202);
        }),
      );
      addTearDown(client.dispose);

      final payload = {
        'sessionId': 'sess_1',
        'event': 'progress',
        'st': 5.0,
        'et': 65.0,
        'positionSec': 65.0,
        'durationSec': 120.0,
        'isLive': false,
      };

      await client.reportWatchProgress(videoId: 'abc123', payload: payload);

      expect(captured, isNotNull);
      expect(captured!.method, 'POST');
      expect(captured!.url.toString(), 'http://127.0.0.1:8090/api/watch-progress/abc123');
      expect(captured!.headers['content-type'], contains('application/json'));
      expect(jsonDecode(captured!.body), payload);
    });

    test('does not throw or clear isConnected on failures', () async {
      var call = 0;
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          call++;
          if (call == 1) {
            return http.Response('{"status":"ok"}', 200);
          }
          if (call == 2) {
            return http.Response('{"error":"boom"}', 500);
          }
          throw const SocketException('network down');
        }),
      );
      addTearDown(client.dispose);

      expect(await client.checkHealth(), isTrue);
      expect(client.isConnected, isTrue);

      await expectLater(
        client.reportWatchProgress(
          videoId: 'abc123',
          payload: {'sessionId': 's1', 'event': 'start', 'positionSec': 5},
        ),
        completes,
      );
      expect(client.isConnected, isTrue);

      await expectLater(
        client.reportWatchProgress(
          videoId: 'abc123',
          payload: {'sessionId': 's1', 'event': 'progress', 'positionSec': 65},
        ),
        completes,
      );
      expect(client.isConnected, isTrue);
    });
  });
}
