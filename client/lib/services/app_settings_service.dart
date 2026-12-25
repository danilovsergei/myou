import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'device_mode_service.dart' as device_mode;
import 'device_mode_service.dart' show NetworkTransport;
import 'log_service.dart';

/// Persists Wi-Fi and Cellular playback quality preferences and picks matching streams.
class AppSettingsService extends ChangeNotifier {
  static const int defaultWifiMaxVideoHeight = 720;
  static const int defaultCellularMaxVideoHeight = 480;
  static const bool defaultShowPlayerDiagnostics = false;

  static const String _wifiMaxVideoHeightKey = 'myou_max_video_height';
  static const String _cellularMaxVideoHeightKey = 'myou_cellular_max_video_height';
  static const String _showPlayerDiagnosticsKey = 'myou_show_player_diagnostics';
  static const String _subtitlesEnabledKey = 'myou_subtitles_enabled';
  static const String _subtitleLanguageKey = 'myou_subtitle_language';
  static const List<int?> resolutionOptions = [null, 2160, 1440, 1080, 720, 480, 360];

  int? _wifiMaxVideoHeight;
  int? _confirmedWifiMaxVideoHeight;
  int? _cellularMaxVideoHeight;
  int? _confirmedCellularMaxVideoHeight;
  bool _showPlayerDiagnostics;
  bool _confirmedShowPlayerDiagnostics;
  bool _subtitlesEnabled = false;
  bool _confirmedSubtitlesEnabled = false;
  String? _preferredSubtitleLanguage;
  String? _confirmedPreferredSubtitleLanguage;
  bool _disposed = false;
  Future<void> _prefsWriteQueue = Future<void>.value();
  int _wifiSeq = 0;
  int _cellularSeq = 0;
  int _diagnosticsSeq = 0;
  int _subtitleSeq = 0;
  final Future<NetworkTransport> Function() _networkTransportDetector;

  AppSettingsService({
    int? initialMaxVideoHeight = defaultWifiMaxVideoHeight,
    int? initialCellularMaxVideoHeight = defaultCellularMaxVideoHeight,
    bool initialShowPlayerDiagnostics = defaultShowPlayerDiagnostics,
    Future<NetworkTransport> Function()? networkTransportDetector,
  }) : _wifiMaxVideoHeight = initialMaxVideoHeight,
       _confirmedWifiMaxVideoHeight = initialMaxVideoHeight,
       _cellularMaxVideoHeight = initialCellularMaxVideoHeight,
       _confirmedCellularMaxVideoHeight = initialCellularMaxVideoHeight,
       _showPlayerDiagnostics = initialShowPlayerDiagnostics,
       _confirmedShowPlayerDiagnostics = initialShowPlayerDiagnostics,
       _networkTransportDetector = networkTransportDetector ?? device_mode.detectNetworkTransport;

  /// Maximum preferred video height on Wi-Fi in pixels, or `null` for Best available.
  int? get wifiMaxVideoHeight => _wifiMaxVideoHeight;

  /// Maximum preferred video height on Cellular in pixels, or `null` for Best available.
  int? get cellularMaxVideoHeight => _cellularMaxVideoHeight;

  /// Whether to show the live decoder/pipeline diagnostics badge over the video player.
  bool get showPlayerDiagnostics => _showPlayerDiagnostics;

  /// Whether subtitles should automatically turn on for new videos when available.
  bool get subtitlesEnabled => _subtitlesEnabled;

  /// Remembered preferred subtitle language code (preserved even when turned off).
  String? get preferredSubtitleLanguage => _preferredSubtitleLanguage;

  static String labelForMaxHeight(int? height) {
    if (height == null) return 'Best available';
    if (height == 2160) return '2160p (4K)';
    return '${height}p';
  }

  static int? _normalizeHeight(int? height) => (height != null && height <= 0) ? null : height;

  Future<void> load() async {
    final startWifiSeq = _wifiSeq;
    final startCellularSeq = _cellularSeq;
    final startDiagnosticsSeq = _diagnosticsSeq;
    final startSubtitleSeq = _subtitleSeq;
    try {
      await _prefsWriteQueue;
      if (_disposed) return;
      final prefs = await SharedPreferences.getInstance();
      if (_disposed) return;
      var changed = false;

      if (_wifiSeq == startWifiSeq && prefs.containsKey(_wifiMaxVideoHeightKey)) {
        final stored = prefs.getInt(_wifiMaxVideoHeightKey);
        if (stored != null) {
          final next = _normalizeHeight(stored);
          _confirmedWifiMaxVideoHeight = next;
          if (next != _wifiMaxVideoHeight) {
            _wifiMaxVideoHeight = next;
            changed = true;
          }
        }
      }
      if (_cellularSeq == startCellularSeq && prefs.containsKey(_cellularMaxVideoHeightKey)) {
        final stored = prefs.getInt(_cellularMaxVideoHeightKey);
        if (stored != null) {
          final next = _normalizeHeight(stored);
          _confirmedCellularMaxVideoHeight = next;
          if (next != _cellularMaxVideoHeight) {
            _cellularMaxVideoHeight = next;
            changed = true;
          }
        }
      }
      if (_diagnosticsSeq == startDiagnosticsSeq && prefs.containsKey(_showPlayerDiagnosticsKey)) {
        final stored = prefs.getBool(_showPlayerDiagnosticsKey);
        if (stored != null) {
          _confirmedShowPlayerDiagnostics = stored;
          if (stored != _showPlayerDiagnostics) {
            _showPlayerDiagnostics = stored;
            changed = true;
          }
        }
      }
      if (_subtitleSeq == startSubtitleSeq && prefs.containsKey(_subtitlesEnabledKey)) {
        final stored = prefs.getBool(_subtitlesEnabledKey);
        if (stored != null) {
          _confirmedSubtitlesEnabled = stored;
          if (stored != _subtitlesEnabled) {
            _subtitlesEnabled = stored;
            changed = true;
          }
        }
      }
      if (_subtitleSeq == startSubtitleSeq && prefs.containsKey(_subtitleLanguageKey)) {
        final stored = prefs.getString(_subtitleLanguageKey)?.trim();
        final normalized = (stored != null && stored.isNotEmpty) ? stored : null;
        _confirmedPreferredSubtitleLanguage = normalized;
        if (normalized != _preferredSubtitleLanguage) {
          _preferredSubtitleLanguage = normalized;
          changed = true;
        }
      }
      if (changed && !_disposed) notifyListeners();
    } catch (e) {
      LogService.instance.log('[SETTINGS] load failed: $e');
    }
  }

  Future<void> _enqueuePrefWrite({
    required String label,
    required Future<bool> Function(SharedPreferences prefs) write,
    required void Function() onSuccess,
    required bool Function() isLatest,
    required void Function() rollback,
  }) {
    final next = _prefsWriteQueue.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final saved = await write(prefs);
        if (!saved) {
          throw StateError('SharedPreferences returned false');
        }
        onSuccess();
        LogService.instance.log('[SETTINGS] $label');
      } catch (e) {
        LogService.instance.log('[SETTINGS] Failed to persist $label: $e');
        if (!_disposed && isLatest()) {
          rollback();
          notifyListeners();
        }
      }
    });
    _prefsWriteQueue = next;
    return next;
  }

  Future<void> setWifiMaxVideoHeight(int? height) async {
    if (_disposed) return;
    final normalized = _normalizeHeight(height);
    final seq = ++_wifiSeq;
    _wifiMaxVideoHeight = normalized;
    notifyListeners();
    await _enqueuePrefWrite(
      label: 'wifiMaxVideoHeight=${labelForMaxHeight(normalized)}',
      write: (prefs) => prefs.setInt(_wifiMaxVideoHeightKey, normalized ?? 0),
      onSuccess: () => _confirmedWifiMaxVideoHeight = normalized,
      isLatest: () => _wifiSeq == seq,
      rollback: () => _wifiMaxVideoHeight = _confirmedWifiMaxVideoHeight,
    );
  }

  Future<void> setCellularMaxVideoHeight(int? height) async {
    if (_disposed) return;
    final normalized = _normalizeHeight(height);
    final seq = ++_cellularSeq;
    _cellularMaxVideoHeight = normalized;
    notifyListeners();
    await _enqueuePrefWrite(
      label: 'cellularMaxVideoHeight=${labelForMaxHeight(normalized)}',
      write: (prefs) => prefs.setInt(_cellularMaxVideoHeightKey, normalized ?? 0),
      onSuccess: () => _confirmedCellularMaxVideoHeight = normalized,
      isLatest: () => _cellularSeq == seq,
      rollback: () => _cellularMaxVideoHeight = _confirmedCellularMaxVideoHeight,
    );
  }

  Future<void> setShowPlayerDiagnostics(bool enabled) async {
    if (_disposed) return;
    final seq = ++_diagnosticsSeq;
    _showPlayerDiagnostics = enabled;
    notifyListeners();
    await _enqueuePrefWrite(
      label: 'showPlayerDiagnostics=$enabled',
      write: (prefs) => prefs.setBool(_showPlayerDiagnosticsKey, enabled),
      onSuccess: () => _confirmedShowPlayerDiagnostics = enabled,
      isLatest: () => _diagnosticsSeq == seq,
      rollback: () => _showPlayerDiagnostics = _confirmedShowPlayerDiagnostics,
    );
  }

  Future<void> setSubtitlePreference({required bool enabled, String? language}) async {
    if (_disposed) return;
    final normalizedLang = (language != null && language.trim().isNotEmpty)
        ? language.trim()
        : _preferredSubtitleLanguage;
    final seq = ++_subtitleSeq;
    _subtitlesEnabled = enabled;
    _preferredSubtitleLanguage = normalizedLang;
    notifyListeners();
    await _enqueuePrefWrite(
      label: 'subtitlesEnabled=$enabled, preferredSubtitleLanguage=${normalizedLang ?? "none"}',
      write: (prefs) async {
        final savedEnabled = await prefs.setBool(_subtitlesEnabledKey, enabled);
        if (!savedEnabled) return false;
        if (normalizedLang != null) {
          return prefs.setString(_subtitleLanguageKey, normalizedLang);
        }
        return true;
      },
      onSuccess: () {
        _confirmedSubtitlesEnabled = enabled;
        _confirmedPreferredSubtitleLanguage = normalizedLang;
      },
      isLatest: () => _subtitleSeq == seq,
      rollback: () {
        _subtitlesEnabled = _confirmedSubtitlesEnabled;
        _preferredSubtitleLanguage = _confirmedPreferredSubtitleLanguage;
      },
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  int? maxVideoHeightFor(NetworkTransport transport) =>
      transport == NetworkTransport.cellular ? _cellularMaxVideoHeight : _wifiMaxVideoHeight;

  Future<NetworkTransport> detectNetworkTransport() => _networkTransportDetector();

  /// Selects the default stream to open for [maxHeight], falling back to the lowest
  /// available resolution when every stream exceeds the cap.
  static VideoStreamOption pickDefaultStream(List<VideoStreamOption> streams, {int? maxHeight}) {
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
