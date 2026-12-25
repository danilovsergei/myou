import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/services/proxy_lan_discovery.dart';

class _FakeRawDatagramSocket extends Stream<RawSocketEvent> implements RawDatagramSocket {
  final StreamController<RawSocketEvent> events = StreamController<RawSocketEvent>();
  final List<Datagram> inbox = [];
  int sendCount = 0;
  bool throwOnSend = false;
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
    if (throwOnSend) throw const SocketException('send blocked');
    sendCount++;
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
  group('parseDiscoveryDatagram', () {
    test('returns http URL with advertised port for valid proxy response', () {
      final bytes = utf8.encode(jsonEncode({'service': 'myou-stream-proxy', 'http_port': 8095}));
      expect(parseDiscoveryDatagram(bytes, '192.168.31.10'), 'http://192.168.31.10:8095');
    });

    test('defaults port to 8090 when missing or out of range', () {
      final missing = utf8.encode(jsonEncode({'service': 'myou-stream-proxy'}));
      final zero = utf8.encode(jsonEncode({'service': 'myou-stream-proxy', 'http_port': 0}));
      final tooHigh = utf8.encode(jsonEncode({'service': 'myou-stream-proxy', 'http_port': 70000}));
      expect(parseDiscoveryDatagram(missing, '10.0.0.2'), 'http://10.0.0.2:8090');
      expect(parseDiscoveryDatagram(zero, '10.0.0.2'), 'http://10.0.0.2:8090');
      expect(parseDiscoveryDatagram(tooHigh, '10.0.0.2'), 'http://10.0.0.2:8090');
    });

    test('returns null for wrong service, non-map JSON, malformed JSON, or invalid UTF-8', () {
      expect(
        parseDiscoveryDatagram(utf8.encode(jsonEncode({'service': 'other'})), '10.0.0.2'),
        isNull,
      );
      expect(parseDiscoveryDatagram(utf8.encode('["list"]'), '10.0.0.2'), isNull);
      expect(parseDiscoveryDatagram(utf8.encode('{bad json'), '10.0.0.2'), isNull);
      expect(parseDiscoveryDatagram(const [0xFF, 0xFE], '10.0.0.2'), isNull);
    });
  });

  group('discoverProxyOnLan', () {
    test('ignores unrelated datagram and returns first valid proxy response', () async {
      final socket = _FakeRawDatagramSocket();
      addTearDown(socket.close);
      final future = discoverProxyOnLan(
        timeout: const Duration(seconds: 2),
        bindSocket: (_, _) async => socket,
      );
      await pumpEventQueue();
      expect(socket.broadcastEnabled, isTrue);
      expect(socket.sendCount, 1);

      socket.inbox.add(
        Datagram(
          utf8.encode(jsonEncode({'service': 'other-app'})),
          InternetAddress('192.168.1.20'),
          8091,
        ),
      );
      socket.events.add(RawSocketEvent.read);
      socket.inbox.add(
        Datagram(
          utf8.encode(jsonEncode({'service': 'myou-stream-proxy', 'http_port': 8092})),
          InternetAddress('192.168.1.30'),
          8091,
        ),
      );
      socket.events.add(RawSocketEvent.read);

      expect(await future, 'http://192.168.1.30:8092');
      expect(socket.closed, isTrue);
    });

    test('returns null on send error, stream error, and timeout', () async {
      final sendFailSocket = _FakeRawDatagramSocket()..throwOnSend = true;
      addTearDown(sendFailSocket.close);
      expect(
        await discoverProxyOnLan(
          timeout: const Duration(seconds: 1),
          bindSocket: (_, _) async => sendFailSocket,
        ),
        isNull,
      );
      expect(sendFailSocket.closed, isTrue);

      final errSocket = _FakeRawDatagramSocket();
      addTearDown(errSocket.close);
      final errFuture = discoverProxyOnLan(
        timeout: const Duration(seconds: 2),
        bindSocket: (_, _) async => errSocket,
      );
      await pumpEventQueue();
      errSocket.events.addError(const SocketException('EPERM'));
      expect(await errFuture, isNull);
      expect(errSocket.closed, isTrue);

      final timeoutSocket = _FakeRawDatagramSocket();
      addTearDown(timeoutSocket.close);
      expect(
        await discoverProxyOnLan(
          timeout: const Duration(milliseconds: 10),
          bindSocket: (_, _) async => timeoutSocket,
        ),
        isNull,
      );
      expect(timeoutSocket.closed, isTrue);
    });
  });
}
