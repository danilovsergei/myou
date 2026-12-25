import 'package:flutter/foundation.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../services/proxy_client.dart';
import '../services/watch_progress_store.dart';

class VideoSearchController extends ChangeNotifier {
  final ProxyClient proxyClient;

  int _searchGeneration = 0;
  String _activeQuery = '';
  List<SearchChannel> _channels = const [];
  List<RecommendedVideo> _videos = const [];
  bool _loading = false;
  bool _hasSearched = false;
  String? _error;
  bool _disposed = false;

  VideoSearchController({required this.proxyClient});

  WatchProgressStore get watchProgress => proxyClient.watchProgress;
  String get activeQuery => _activeQuery;
  List<SearchChannel> get channels => _channels;
  List<RecommendedVideo> get videos => _videos;
  bool get loading => _loading;
  bool get hasSearched => _hasSearched;
  String? get error => _error;
  bool get hasResults => _channels.isNotEmpty || _videos.isNotEmpty;

  /// Runs a search for [rawQuery], storing any failure in [error] so callers
  /// decide between an inline state and a SnackBar based on [hasResults].
  Future<void> search(String rawQuery, {bool refresh = false}) async {
    final trimmed = rawQuery.trim();
    final query = (refresh && trimmed.isEmpty) ? _activeQuery : trimmed;
    if (query.isEmpty || _disposed) return;

    final gen = ++_searchGeneration;
    final isSameQueryRefresh = refresh && query == _activeQuery;

    _activeQuery = query;
    _hasSearched = true;
    _loading = true;
    _error = null;
    if (!isSameQueryRefresh) {
      _channels = const [];
      _videos = const [];
    }
    _notify();

    try {
      final results = await proxyClient.search(query, refresh: refresh);
      if (_disposed || gen != _searchGeneration) return;
      if (refresh) {
        proxyClient.watchProgress.reconcileWithServer(results.videos);
      }
      _channels = results.channels;
      _videos = results.videos;
      _loading = false;
      _notify();
    } catch (e) {
      if (_disposed || gen != _searchGeneration) return;
      _error = e.toString();
      _loading = false;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
