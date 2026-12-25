import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'log_service.dart';

const int defaultUdpDiscoveryPort = 8091;
const int _maxFallbackSubnets = 2;
final List<int> _discoveryPingBytes = utf8.encode('MYOU_PROXY_DISCOVERY_PING');
final RegExp _virtualInterfaceRegex = RegExp(
  r'^(lo|tun|tap|wg|ppp|utun|docker|br-|veth|virbr|cni|flannel|tailscale|zt)',
  caseSensitive: false,
);

/// Parses a UDP discovery datagram payload from [senderAddress], returning
/// `http://<senderAddress>:<port>` when valid or `null` otherwise.
@visibleForTesting
String? parseDiscoveryDatagram(List<int> data, String senderAddress) {
  try {
    final decoded = jsonDecode(utf8.decode(data));
    if (decoded is Map && decoded['service'] == 'myou-stream-proxy') {
      final rawPortVal = decoded['http_port'];
      final rawPort = rawPortVal is num ? rawPortVal.toInt() : null;
      final httpPort = (rawPort != null && rawPort >= 1 && rawPort <= 65535) ? rawPort : 8090;
      return 'http://$senderAddress:$httpPort';
    }
  } catch (_) {
    // Ignore non-JSON or unrelated LAN UDP datagrams.
  }
  return null;
}

typedef LanInterfaceAddress = ({String name, String address});
typedef LanSubnet = ({String prefix, String selfAddress});
typedef LocalLanAddressesProvider = Future<List<LanInterfaceAddress>> Function();
typedef DatagramSocketBinder = Future<RawDatagramSocket> Function(dynamic host, int port);

int? _rfc1918Priority(List<int> octets) {
  if (octets.length != 4) return null;
  if (octets[0] == 192 && octets[1] == 168) return 0;
  if (octets[0] == 172 && octets[1] >= 16 && octets[1] <= 31) return 1;
  if (octets[0] == 10) return 2;
  return null;
}

/// Filters IPv4 interface addresses down to deduplicated private physical LAN `/24`
/// subnets (skipping loopback, link-local, public IPs, and VPN/container tunnels).
@visibleForTesting
List<LanSubnet> selectLanIpv4Subnets(List<LanInterfaceAddress> interfaces) {
  final ranked = <({int priority, String prefix, String selfAddress})>[];
  final seenPrefixes = <String>{};
  for (final iface in interfaces) {
    if (_virtualInterfaceRegex.hasMatch(iface.name)) continue;
    final parts = iface.address.split('.');
    if (parts.length != 4) continue;
    final octets = parts.map(int.tryParse).toList();
    if (octets.any((o) => o == null || o < 0 || o > 255)) continue;
    final values = octets.cast<int>();
    final priority = _rfc1918Priority(values);
    if (priority == null) continue;
    final prefix = '${values[0]}.${values[1]}.${values[2]}';
    if (seenPrefixes.add(prefix)) {
      ranked.add((priority: priority, prefix: prefix, selfAddress: iface.address));
    }
  }
  ranked.sort((a, b) => a.priority.compareTo(b.priority));
  return ranked
      .take(_maxFallbackSubnets)
      .map((e) => (prefix: e.prefix, selfAddress: e.selfAddress))
      .toList();
}

Future<List<LanInterfaceAddress>> _defaultListLocalAddresses() async {
  final interfaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
  return [
    for (final iface in interfaces)
      for (final addr in iface.addresses) (name: iface.name, address: addr.address),
  ];
}

/// Broadcasts a UDP discovery ping on [udpPort] and falls back to directed subnet
/// broadcast and unicast `/24` probing if limited broadcast drops or fails.
Future<String?> discoverProxyOnLan({
  int udpPort = defaultUdpDiscoveryPort,
  Duration timeout = const Duration(seconds: 2),
  Duration fallbackDelay = const Duration(milliseconds: 250),
  @visibleForTesting DatagramSocketBinder? bindSocket,
  @visibleForTesting LocalLanAddressesProvider? listLocalAddresses,
}) async {
  RawDatagramSocket? socket;
  StreamSubscription<RawSocketEvent>? sub;
  Timer? timer;
  Timer? fallbackTimer;
  var closed = false;
  var fallbackStarted = false;
  try {
    final binder = bindSocket ?? RawDatagramSocket.bind;
    socket = await binder(InternetAddress.anyIPv4, 0);
    socket.broadcastEnabled = true;

    final completer = Completer<String?>();
    // Attach onError before send() so async socket errors (e.g. Android Doze EPERM)
    // never escape to PlatformDispatcher as unhandled exceptions.
    sub = socket.listen(
      (event) {
        if (event != RawSocketEvent.read) return;
        while (!completer.isCompleted) {
          final dg = socket?.receive();
          if (dg == null) break;
          final url = parseDiscoveryDatagram(dg.data, dg.address.address);
          if (url != null) {
            completer.complete(url);
            break;
          }
        }
      },
      onError: (Object error, StackTrace _) {
        LogService.instance.log('[PROXY] discoverOnLan socket error: $error');
        if (!completer.isCompleted) completer.complete(null);
      },
      cancelOnError: true,
    );

    bool trySend(String address) {
      if (closed || completer.isCompleted) return false;
      try {
        socket!.send(_discoveryPingBytes, InternetAddress(address), udpPort);
        return true;
      } catch (_) {
        // Per-target send failures (e.g. EPERM on broadcast) are handled by fallback.
        return false;
      }
    }

    Future<bool> runSubnetFallback() async {
      if (fallbackStarted || closed || completer.isCompleted) return false;
      fallbackStarted = true;
      List<LanInterfaceAddress> addrs = const [];
      try {
        final provider = listLocalAddresses ?? _defaultListLocalAddresses;
        addrs = await provider();
      } catch (e) {
        LogService.instance.log('[PROXY] discoverOnLan interface list failed: $e');
      }
      final subnets = selectLanIpv4Subnets(addrs);
      var sentAny = false;
      for (final subnet in subnets) {
        if (closed || completer.isCompleted) return sentAny;
        if (trySend('${subnet.prefix}.255')) sentAny = true;
      }
      if (trySend('255.255.255.255')) sentAny = true;
      for (final subnet in subnets) {
        for (var host = 1; host <= 254; host++) {
          if (closed || completer.isCompleted) return sentAny;
          final target = '${subnet.prefix}.$host';
          if (target == subnet.selfAddress) continue;
          if (trySend(target)) sentAny = true;
        }
      }
      return sentAny;
    }

    final initialSent = trySend('255.255.255.255');
    if (!initialSent) {
      final fallbackSent = await runSubnetFallback();
      if (!fallbackSent && !completer.isCompleted) {
        LogService.instance.log('[PROXY] discoverOnLan send failed: no reachable targets');
        return null;
      }
    } else if (!completer.isCompleted && timeout > fallbackDelay) {
      fallbackTimer = Timer(fallbackDelay, () {
        unawaited(
          runSubnetFallback().catchError((Object e) {
            LogService.instance.log('[PROXY] discoverOnLan fallback failed: $e');
            return false;
          }),
        );
      });
    }

    timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(null);
    });

    final discovered = await completer.future;
    if (discovered != null) {
      LogService.instance.log('[PROXY] discoverOnLan found $discovered');
    } else {
      LogService.instance.log('[PROXY] discoverOnLan found no servers');
    }
    return discovered;
  } catch (e) {
    LogService.instance.log('[PROXY] discoverOnLan failed: $e');
    return null;
  } finally {
    closed = true;
    fallbackTimer?.cancel();
    timer?.cancel();
    await sub?.cancel();
    socket?.close();
  }
}
