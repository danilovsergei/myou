import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_models.dart';

class ProxyHttpException implements Exception {
  final int statusCode;
  final String message;

  const ProxyHttpException(this.statusCode, this.message);

  @override
  String toString() => 'HTTP $statusCode: $message';
}

class ProxyClient extends ChangeNotifier {
  static const String defaultBaseUrl = 'http://192.168.31.49:8090';
  static const int defaultUdpDiscoveryPort = 8091;
  static const String _prefsKey = 'myou_proxy_base_url';

  final http.Client _httpClient;
  String _baseUrl;
  bool _isConnected = false;

  ProxyClient({
    String? baseUrl,
    http.Client? httpClient,
  })  : _baseUrl = normalizeBaseUrl(baseUrl ?? defaultBaseUrl),
        _httpClient = httpClient ?? http.Client();

  String get baseUrl => _baseUrl;
  bool get isConnected => _isConnected;

  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return defaultBaseUrl;
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    final parsed = Uri.tryParse(trimmed);
    if (parsed != null && !parsed.hasPort && parsed.scheme == 'http') {
      return '${parsed.scheme}://${parsed.host}:8090';
    }
    return trimmed;
  }

  Future<void> loadSavedBaseUrl() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(_prefsKey);
    if (saved != null && saved.trim().isNotEmpty) {
      _baseUrl = normalizeBaseUrl(saved);
      notifyListeners();
    }
  }

  Future<void> setBaseUrl(String url) async {
    final normalized = normalizeBaseUrl(url);
    _baseUrl = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, normalized);
    notifyListeners();
  }

  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async {
    try {
      final resp = await _httpClient.get(Uri.parse('$_baseUrl/health')).timeout(timeout);
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        final ok = decoded is Map && decoded['status'] == 'ok';
        _setConnected(ok);
        return ok;
      }
      _setConnected(false);
      return false;
    } catch (_) {
      _setConnected(false);
      return false;
    }
  }

  /// Broadcasts UDP discovery ping on [udpPort] and returns the discovered URL if found.
  Future<String?> discoverOnLan({
    int udpPort = defaultUdpDiscoveryPort,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    RawDatagramSocket? socket;
    try {
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      socket.broadcastEnabled = true;
      socket.send(
        utf8.encode('MYOU_PROXY_DISCOVERY_PING'),
        InternetAddress('255.255.255.255'),
        udpPort,
      );

      final completer = Completer<String?>();
      late final StreamSubscription<RawSocketEvent> sub;
      sub = socket.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = socket?.receive();
        if (dg == null) return;
        try {
          final decoded = jsonDecode(utf8.decode(dg.data));
          if (decoded is Map && decoded['service'] == 'myou-stream-proxy') {
            final httpPort = (decoded['http_port'] as num?)?.toInt() ?? 8090;
            final url = 'http://${dg.address.address}:$httpPort';
            if (!completer.isCompleted) completer.complete(url);
          }
        } catch (_) {}
      });

      final timer = Timer(timeout, () {
        if (!completer.isCompleted) completer.complete(null);
      });

      final discovered = await completer.future;
      timer.cancel();
      await sub.cancel();

      if (discovered != null) {
        await setBaseUrl(discovered);
        _setConnected(true);
      }
      return discovered;
    } catch (_) {
      return null;
    } finally {
      socket?.close();
    }
  }

  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/recommendations').replace(
      queryParameters: {
        'limit': '$limit',
        if (refresh) 'refresh': '1',
      },
    );
    final resp = await _httpClient.get(uri).timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      _setConnected(false);
      throw ProxyHttpException(resp.statusCode, _extractError(resp.body));
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final list = (decoded['videos'] as List<dynamic>?) ?? const [];
    return list.whereType<Map<String, dynamic>>().map(RecommendedVideo.fromJson).toList();
  }

  Future<ResolvedStreamData> resolveVideo(
    String videoId, {
    bool refresh = false,
  }) async {
    final uri = Uri.parse('$_baseUrl/api/resolve/$videoId').replace(
      queryParameters: refresh ? {'refresh': '1'} : null,
    );
    final resp = await _httpClient.get(uri).timeout(const Duration(seconds: 30));
    if (resp.statusCode != 200) {
      throw ProxyHttpException(resp.statusCode, _extractError(resp.body));
    }
    _setConnected(true);
    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    return ResolvedStreamData.fromJson(decoded);
  }

  void _setConnected(bool value) {
    if (_isConnected != value) {
      _isConnected = value;
      notifyListeners();
    }
  }

  String _extractError(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] != null) {
        return decoded['error'].toString();
      }
    } catch (_) {}
    return body.isEmpty ? 'Request failed' : body;
  }

  @override
  void dispose() {
    _httpClient.close();
    super.dispose();
  }
}
