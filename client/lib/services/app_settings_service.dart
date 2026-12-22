import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/video_models.dart';
import 'device_mode_service.dart';
import 'log_service.dart';

/// Persists Wi-Fi and Cellular playback quality preferences and picks matching streams.
class AppSettingsService extends ChangeNotifier {
  static const int defaultWifiMaxVideoHeight = 720;
  static const int defaultCellularMaxVideoHeight = 480;
  static const int defaultMaxVideoHeight = defaultWifiMaxVideoHeight;
  static const bool defaultShowPlayerDiagnostics = false;

  static const String _wifiMaxVideoHeightKey = 'myou_max_video_height';
  static const String _cellularMaxVideoHeightKey = 'myou_cellular_max_video_height';
  static const String _showPlayerDiagnosticsKey = 'myou_show_player_diagnostics';
  static const List<int?> resolutionOptions = [null, 2160, 1440, 1080, 720, 480, 360];

  int? _wifiMaxVideoHeight;
  int? _cellularMaxVideoHeight;
  bool _showPlayerDiagnostics;
  final Future<NetworkTransport> Function() _networkTransportDetector;

  AppSettingsService({
    int? initialMaxVideoHeight = defaultWifiMaxVideoHeight,
    int? initialCellularMaxVideoHeight = defaultCellularMaxVideoHeight,
    bool initialShowPlayerDiagnostics = defaultShowPlayerDiagnostics,
    Future<NetworkTransport> Function()? networkTransportDetector,
  })  : _wifiMaxVideoHeight = initialMaxVideoHeight,
        _cellularMaxVideoHeight = initialCellularMaxVideoHeight,
        _showPlayerDiagnostics = initialShowPlayerDiagnostics,
        _networkTransportDetector =
            networkTransportDetector ?? DeviceModeService.detectNetworkTransport;

  /// Maximum preferred video height on Wi-Fi in pixels, or `null` for Best available.
  int? get wifiMaxVideoHeight => _wifiMaxVideoHeight;

  /// Alias for [wifiMaxVideoHeight] preserved for existing callers.
  int? get maxVideoHeight => _wifiMaxVideoHeight;

  /// Maximum preferred video height on Cellular in pixels, or `null` for Best available.
  int? get cellularMaxVideoHeight => _cellularMaxVideoHeight;

  /// Whether to show the live decoder/pipeline diagnostics badge over the video player.
  bool get showPlayerDiagnostics => _showPlayerDiagnostics;

  static String labelForMaxHeight(int? height) {
    if (height == null) return 'Best available';
    if (height == 2160) return '2160p (4K)';
    return '${height}p';
  }

  static int? _normalizeHeight(int? height) => (height != null && height <= 0) ? null : height;

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    var changed = false;

    if (prefs.containsKey(_wifiMaxVideoHeightKey)) {
      final stored = prefs.getInt(_wifiMaxVideoHeightKey);
      if (stored != null) {
        final next = _normalizeHeight(stored);
        if (next != _wifiMaxVideoHeight) {
          _wifiMaxVideoHeight = next;
          changed = true;
        }
      }
    }
    if (prefs.containsKey(_cellularMaxVideoHeightKey)) {
      final stored = prefs.getInt(_cellularMaxVideoHeightKey);
      if (stored != null) {
        final next = _normalizeHeight(stored);
        if (next != _cellularMaxVideoHeight) {
          _cellularMaxVideoHeight = next;
          changed = true;
        }
      }
    }
    if (prefs.containsKey(_showPlayerDiagnosticsKey)) {
      final stored = prefs.getBool(_showPlayerDiagnosticsKey);
      if (stored != null && stored != _showPlayerDiagnostics) {
        _showPlayerDiagnostics = stored;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  Future<void> setWifiMaxVideoHeight(int? height) async {
    final normalized = _normalizeHeight(height);
    _wifiMaxVideoHeight = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_wifiMaxVideoHeightKey, normalized ?? 0);
    LogService.instance.log('[SETTINGS] wifiMaxVideoHeight=${labelForMaxHeight(normalized)}');
    notifyListeners();
  }

  Future<void> setMaxVideoHeight(int? height) => setWifiMaxVideoHeight(height);

  Future<void> setCellularMaxVideoHeight(int? height) async {
    final normalized = _normalizeHeight(height);
    _cellularMaxVideoHeight = normalized;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_cellularMaxVideoHeightKey, normalized ?? 0);
    LogService.instance.log('[SETTINGS] cellularMaxVideoHeight=${labelForMaxHeight(normalized)}');
    notifyListeners();
  }

  Future<void> setShowPlayerDiagnostics(bool enabled) async {
    _showPlayerDiagnostics = enabled;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_showPlayerDiagnosticsKey, enabled);
    LogService.instance.log('[SETTINGS] showPlayerDiagnostics=$enabled');
    notifyListeners();
  }

  int? maxVideoHeightFor(NetworkTransport transport) =>
      transport == NetworkTransport.cellular ? _cellularMaxVideoHeight : _wifiMaxVideoHeight;

  Future<NetworkTransport> detectNetworkTransport() => _networkTransportDetector();

  /// Selects the default stream to open for [maxHeight], falling back to the lowest
  /// available resolution when every stream exceeds the cap.
  static VideoStreamOption pickDefaultStream(
    List<VideoStreamOption> streams, {
    int? maxHeight,
  }) {
    assert(streams.isNotEmpty);
    final positive = streams.where((s) => s.height > 0);
    final pool = positive.isNotEmpty ? positive : streams;
    if (maxHeight == null) {
      return pool.reduce((a, b) => a.height >= b.height ? a : b);
    }

    final eligible = pool.where((s) => s.height <= maxHeight);
    if (eligible.isNotEmpty) {
      return eligible.reduce((a, b) => a.height >= b.height ? a : b);
    }
    return pool.reduce((a, b) => a.height <= b.height ? a : b);
  }
}
