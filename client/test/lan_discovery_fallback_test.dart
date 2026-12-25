import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/proxy_lan_discovery.dart';
import 'package:myou_client/ui/feed_chrome_widgets.dart';
import 'package:myou_client/ui/feed_controller.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_app_update_service.dart';

class _FallbackRawDatagramSocket extends Stream<RawSocketEvent> implements RawDatagramSocket {
  final StreamController<RawSocketEvent> events = StreamController<RawSocketEvent>();
  final List<Datagram> inbox = [];
  final List<String> sentTargets = [];
  bool throwOnGlobalBroadcast = false;
  bool throwOnAllSends = false;
  bool closed = false;

  @override
  bool broadcastEnabled = false;

  @override
  StreamSubscription<RawSocketEvent> listen(
    void Function(RawSocketEvent event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      events.stream.listen(onData, onError: onError, onDone: onDone, cancelOnError: cancelOnError);

  @override
  int send(List<int> buffer, InternetAddress address, int port) {
    if (throwOnAllSends) throw const SocketException('send blocked');
    sentTargets.add(address.address);
    if (throwOnGlobalBroadcast && address.address == '255.255.255.255') {
      throw const SocketException('broadcast blocked');
    }
    if (address.address == '192.168.31.49') {
      inbox.add(
        Datagram(
          utf8.encode(jsonEncode({'service': 'myou-stream-proxy', 'http_port': 8090})),
          InternetAddress('192.168.31.49'),
          port,
        ),
      );
      scheduleMicrotask(() {
        if (!events.isClosed) events.add(RawSocketEvent.read);
      });
    }
    return buffer.length;
  }

  @override
  Datagram? receive() => inbox.isEmpty ? null : inbox.removeAt(0);

  @override
  void close() {
    closed = true;
    if (!events.isClosed) events.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('LAN discovery fallback', () {
    test('selectLanIpv4Subnets filters virtual/non-RFC1918 interfaces and sorts LAN first', () {
      final subnets = selectLanIpv4Subnets(const [
        (name: 'lo', address: '127.0.0.1'),
        (name: 'tun0', address: '10.13.13.2'),
        (name: 'docker0', address: '172.17.0.1'),
        (name: 'eth0', address: '8.8.8.8'),
        (name: 'eth1', address: '169.254.1.2'),
        (name: 'wlan0', address: '192.168.31.84'),
        (name: 'wlan1', address: '192.168.31.90'),
        (name: 'eth2', address: '10.0.0.5'),
        (name: 'eth3', address: '172.20.1.9'),
      ]);

      expect(subnets, [
        (prefix: '192.168.31', selfAddress: '192.168.31.84'),
        (prefix: '172.20.1', selfAddress: '172.20.1.9'),
      ]);
    });

    test(
      'falls back to directed subnet broadcast and unicast /24 scan when 255 broadcast drops',
      () async {
        final socket = _FallbackRawDatagramSocket();
        addTearDown(socket.close);

        final discovered = await discoverProxyOnLan(
          timeout: const Duration(milliseconds: 500),
          fallbackDelay: const Duration(milliseconds: 20),
          bindSocket: (_, _) async => socket,
          listLocalAddresses: () async => const [
            (name: 'lo', address: '127.0.0.1'),
            (name: 'tun0', address: '10.13.13.2'),
            (name: 'docker0', address: '172.17.0.1'),
            (name: 'wlan0', address: '192.168.31.84'),
          ],
        );

        expect(discovered, 'http://192.168.31.49:8090');
        expect(socket.sentTargets.first, '255.255.255.255');
        expect(socket.sentTargets, contains('192.168.31.255'));
        expect(socket.sentTargets, contains('192.168.31.49'));
        expect(socket.sentTargets, isNot(contains('192.168.31.84')));
        expect(socket.sentTargets.any((ip) => ip.startsWith('10.13.13.')), isFalse);
        expect(socket.sentTargets.any((ip) => ip.startsWith('172.17.0.')), isFalse);
        expect(socket.closed, isTrue);
      },
    );

    test(
      'falls back immediately to unicast scan when global broadcast throws SocketException',
      () async {
        final socket = _FallbackRawDatagramSocket()..throwOnGlobalBroadcast = true;
        addTearDown(socket.close);

        final discovered = await discoverProxyOnLan(
          timeout: const Duration(milliseconds: 500),
          fallbackDelay: const Duration(seconds: 5),
          bindSocket: (_, _) async => socket,
          listLocalAddresses: () async => const [(name: 'wlan0', address: '192.168.31.84')],
        );

        expect(discovered, 'http://192.168.31.49:8090');
        expect(socket.sentTargets, contains('192.168.31.49'));
        expect(socket.closed, isTrue);
      },
    );

    test('returns null immediately when all broadcast and fallback sends fail', () async {
      final socket = _FallbackRawDatagramSocket()..throwOnAllSends = true;
      addTearDown(socket.close);

      final discovered = await discoverProxyOnLan(
        timeout: const Duration(seconds: 2),
        bindSocket: (_, _) async => socket,
        listLocalAddresses: () async => const [(name: 'wlan0', address: '192.168.31.84')],
      );

      expect(discovered, isNull);
      expect(socket.closed, isTrue);
    });
  });

  group('ProxyClient.hasSavedBaseUrl and FeedController recovery', () {
    test('tracks whether a base URL was loaded from prefs or explicitly set', () async {
      final proxy = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      addTearDown(proxy.dispose);

      expect(proxy.hasSavedBaseUrl, isFalse);
      await proxy.loadSavedBaseUrl();
      expect(proxy.hasSavedBaseUrl, isFalse);

      await proxy.setBaseUrl('http://192.168.31.49:8090');
      expect(proxy.hasSavedBaseUrl, isTrue);

      final proxy2 = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      addTearDown(proxy2.dispose);
      await proxy2.loadSavedBaseUrl();
      expect(proxy2.hasSavedBaseUrl, isTrue);
      expect(proxy2.baseUrl, 'http://192.168.31.49:8090');
    });

    test(
      'FeedController.loadTab(refresh: true) discovers LAN proxy when no URL is saved',
      () async {
        var discoverCalls = 0;
        final requestedHosts = <String>[];
        final httpClient = MockClient((req) async {
          requestedHosts.add(req.url.host);
          if (req.url.host == '127.0.0.1') {
            throw http.ClientException('Connection refused', req.url);
          }
          if (req.url.host == '192.168.31.49' && req.url.path == '/api/recommendations') {
            return http.Response(
              jsonEncode({
                'videos': [
                  const RecommendedVideo(
                    id: 'vid_lan',
                    title: 'LAN Video',
                    channel: 'Chan',
                    thumbnailUrl: '',
                    durationSeconds: 60,
                    durationText: '1:00',
                  ).toJson(),
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 500);
        });
        addTearDown(httpClient.close);

        final proxy = ProxyClient(
          maxRetries: 0,
          httpClient: httpClient,
          lanDiscoverer:
              ({int udpPort = 8091, Duration timeout = const Duration(seconds: 2)}) async {
                discoverCalls++;
                return 'http://192.168.31.49:8090';
              },
        );
        addTearDown(proxy.dispose);

        final controller = FeedController(
          proxyClient: proxy,
          updateService: FakeAppUpdateService.noop(),
        );
        addTearDown(controller.dispose);

        await controller.loadTab(FeedTab.home, refresh: true);

        expect(discoverCalls, 1);
        expect(requestedHosts, ['127.0.0.1', '192.168.31.49']);
        expect(controller.videosFor(FeedTab.home).map((v) => v.id), ['vid_lan']);
      },
    );
  });
}
