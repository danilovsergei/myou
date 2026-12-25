import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:myou_protocol/myou_protocol.dart' as protocol;

import 'proxy_client.dart';
import 'proxy_http_transport.dart';

class LogEntry {
  final DateTime timestamp;
  final String message;

  const LogEntry({required this.timestamp, required this.message});

  String get formattedTime {
    final h = timestamp.hour.toString().padLeft(2, '0');
    final m = timestamp.minute.toString().padLeft(2, '0');
    final s = timestamp.second.toString().padLeft(2, '0');
    final ms = timestamp.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  @override
  String toString() => '[$formattedTime] $message';
}

class LogService extends ChangeNotifier {
  static final LogService instance = LogService._();
  LogService._();

  static const int maxEntries = 1000;
  static const int maxSessionFileBytes = 250 * 1024;
  static const int maxPreviousSessionExportBytes = 64 * 1024;
  static const int maxCrashFileBytes = 32 * 1024;
  static const String currentSessionFileName = 'current_session.log';
  static const String previousSessionFileName = 'previous_session.log';
  static const String lastCrashFileName = 'last_crash.log';
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');

  final DoubleLinkedQueue<LogEntry> _logs = DoubleLinkedQueue<LogEntry>();

  File? _currentSessionFile;
  File? _previousSessionFile;
  File? _lastCrashFile;
  bool _initialized = false;
  bool _globalHandlersInstalled = false;
  bool _recordingCrash = false;
  bool _disposed = false;
  int _currentSessionBytes = 0;
  final List<String> _pendingDiskLines = <String>[];
  Timer? _diskFlushTimer;
  Future<void> _writeChain = Future<void>.value();
  Future<void>? _initFuture;

  bool get isEmpty => _logs.isEmpty;
  List<LogEntry> get logs => _logs.toList();

  @visibleForTesting
  void resetForTesting() {
    _logs.clear();
    _currentSessionFile = null;
    _previousSessionFile = null;
    _lastCrashFile = null;
    _initialized = false;
    _disposed = false;
    _globalHandlersInstalled = false;
    _initFuture = null;
    _recordingCrash = false;
    _currentSessionBytes = 0;
    _pendingDiskLines.clear();
    _diskFlushTimer?.cancel();
    _diskFlushTimer = null;
    _writeChain = Future<void>.value();
  }

  Future<String> _resolveLogDirPath() async {
    if (!kIsWeb && Platform.isAndroid) {
      try {
        final path = await _deviceChannel.invokeMethod<String>('getFilesDir');
        if (path != null && path.isNotEmpty) return path;
      } catch (e) {
        debugPrint('[LOG_SERVICE] getFilesDir failed; using temp dir: $e');
      }
    }
    return '${Directory.systemTemp.path}/myou_logs';
  }

  /// Initializes rolling on-disk session logs, rotating the prior session file cleanly.
  Future<void> initialize({Directory? logDirectory}) {
    if (kIsWeb && logDirectory == null) return Future<void>.value();
    if (_initialized && logDirectory == null) return Future<void>.value();
    if (_initFuture != null && logDirectory == null) return _initFuture!;
    final fut = _doInitialize(logDirectory: logDirectory);
    if (logDirectory == null) {
      _initFuture = fut.whenComplete(() {
        _initFuture = null;
      });
      return _initFuture!;
    }
    return fut;
  }

  Future<void> _doInitialize({Directory? logDirectory}) async {
    await _writeChain;

    try {
      final dir = logDirectory ?? Directory(await _resolveLogDirPath());
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }

      _currentSessionFile = File('${dir.path}/$currentSessionFileName');
      _previousSessionFile = File('${dir.path}/$previousSessionFileName');
      _lastCrashFile = File('${dir.path}/$lastCrashFileName');

      final currentFile = _currentSessionFile!;
      if (currentFile.existsSync() && currentFile.lengthSync() > 0) {
        final rotated = _readTailUtf8(currentFile, maxSessionFileBytes);
        _previousSessionFile!.writeAsStringSync(rotated, flush: true);
      }

      final header = StringBuffer()
        ..writeln('=== Myou Session Started: ${DateTime.now().toUtc().toIso8601String()} ===')
        ..writeln('=== OS: ${Platform.operatingSystem} (${Platform.operatingSystemVersion}) ===');
      for (final earlyEntry in _logs) {
        header.writeln(earlyEntry.toString());
      }
      _pendingDiskLines.clear();

      final initialText = header.toString();
      currentFile.writeAsStringSync(initialText, flush: true);
      _currentSessionBytes = currentFile.lengthSync();
      _initialized = true;
    } catch (e) {
      // Never block app startup if filesystem logging is unavailable.
      debugPrint('[LOG] initialize failed: $e');
    }
  }

  /// Installs global Dart/Flutter uncaught error handlers that persist crashes to last_crash.log.
  void installGlobalErrorHandlers() {
    if (_globalHandlersInstalled) return;
    _globalHandlersInstalled = true;

    final previousFlutterOnError = FlutterError.onError;
    FlutterError.onError = (FlutterErrorDetails details) {
      recordCrashSync(
        details.exception,
        details.stack,
        source: 'FlutterError (${details.context ?? "framework"})',
      );
      if (previousFlutterOnError != null) {
        previousFlutterOnError(details);
      } else {
        FlutterError.presentError(details);
      }
    };

    final previousPlatformOnError = PlatformDispatcher.instance.onError;
    PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
      recordCrashSync(error, stack, source: 'PlatformDispatcher');
      return previousPlatformOnError?.call(error, stack) ?? false;
    };
  }

  /// Synchronously persists an uncaught error and stack trace to last_crash.log.
  void recordCrashSync(Object error, StackTrace? stack, {String source = 'Dart'}) {
    if (_recordingCrash) return;
    _recordingCrash = true;
    try {
      final crashFile = _lastCrashFile;
      if (crashFile != null) {
        final raw = StringBuffer()
          ..writeln('Timestamp: ${DateTime.now().toUtc().toIso8601String()}')
          ..writeln('Source: $source')
          ..writeln('OS: ${Platform.operatingSystem} (${Platform.operatingSystemVersion})')
          ..writeln('Error: $error')
          ..writeln('StackTrace:')
          ..writeln(stack?.toString() ?? '<none>');
        final capped = _capPrefixUtf8(raw.toString(), maxCrashFileBytes);
        crashFile.writeAsStringSync(capped, flush: true);
      }
      log('[CRASH] ($source) $error');
    } catch (_) {
      // Crash capture runs inside an active error handler and must never throw.
    } finally {
      _recordingCrash = false;
    }
  }

  void log(String message) {
    final entry = LogEntry(timestamp: DateTime.now(), message: message);
    _logs.addLast(entry);
    while (_logs.length > maxEntries) {
      _logs.removeFirst();
    }
    debugPrint(entry.toString());
    if (!_disposed && _currentSessionFile != null) {
      _pendingDiskLines.add(entry.toString());
      _scheduleDiskFlush();
    }
    if (!_disposed) notifyListeners();
  }

  void _scheduleDiskFlush() {
    if ((_diskFlushTimer?.isActive ?? false) || _currentSessionFile == null) return;
    _diskFlushTimer = Timer(const Duration(milliseconds: 300), () {
      _writeChain = _writeChain.then((_) => _drainDiskQueueAsync()).catchError((_) {});
    });
  }

  Future<void> _drainDiskQueueAsync({bool syncFlush = false}) async {
    final file = _currentSessionFile;
    if (file == null || _pendingDiskLines.isEmpty) return;

    final batch = '${_pendingDiskLines.join('\n')}\n';
    _pendingDiskLines.clear();
    try {
      if (syncFlush) {
        file.writeAsStringSync(batch, mode: FileMode.append, flush: true);
      } else {
        await file.writeAsString(batch, mode: FileMode.append);
      }
      _currentSessionBytes += utf8.encode(batch).length;
      if (_currentSessionBytes > maxSessionFileBytes) {
        final trimmed = _readTailUtf8(file, maxSessionFileBytes ~/ 2);
        final tmpFile = File('${file.path}.tmp');
        try {
          if (syncFlush) {
            tmpFile.writeAsStringSync(trimmed, flush: true);
            tmpFile.renameSync(file.path);
          } else {
            await tmpFile.writeAsString(trimmed, flush: true);
            await tmpFile.rename(file.path);
          }
        } catch (_) {
          try {
            if (tmpFile.existsSync()) tmpFile.deleteSync();
          } catch (_) {
            // Cleanup of incomplete temp log file must not hide write error.
          }
          rethrow;
        }
        _currentSessionBytes = await file.length();
      }
    } catch (e) {
      debugPrint('[LOG_SERVICE] Failed to flush disk logs: $e');
    }
  }

  Future<void> flushDiskLogs() async {
    _diskFlushTimer?.cancel();
    _diskFlushTimer = null;
    if (_pendingDiskLines.isNotEmpty) {
      _writeChain = _writeChain
          .then((_) => _drainDiskQueueAsync(syncFlush: true))
          .catchError((_) {});
    }
    await _writeChain;
  }

  Future<List<Map<String, dynamic>>> fetchAndroidExitReasons({int maxCount = 5}) async {
    try {
      final raw = await _deviceChannel
          .invokeMethod<List<dynamic>>('getHistoricalExitReasons', {'maxCount': maxCount})
          .timeout(const Duration(seconds: 2));
      if (raw == null) return const <Map<String, dynamic>>[];
      return raw
          .whereType<Map>()
          .map((item) => item.map((k, v) => MapEntry(k.toString(), v)))
          .toList();
    } catch (_) {
      // Platform exit reasons are optional diagnostics and unavailable on older/non-Android hosts.
      return const <Map<String, dynamic>>[];
    }
  }

  static String _readTailUtf8(File file, int maxBytes) {
    final length = file.lengthSync();
    if (length <= 0) return '';
    if (length <= maxBytes) {
      return utf8.decode(file.readAsBytesSync(), allowMalformed: true);
    }

    const markerPrefix = '... [truncated older log entries]\n';
    final markerByteCount = utf8.encode(markerPrefix).length;
    final tailBudget = (maxBytes - markerByteCount).clamp(0, maxBytes);

    final raf = file.openSync(mode: FileMode.read);
    late Uint8List bytes;
    try {
      raf.setPositionSync(length - tailBudget);
      bytes = raf.readSync(tailBudget);
    } finally {
      raf.closeSync();
    }

    var start = 0;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    var decoded = utf8.decode(start == 0 ? bytes : bytes.sublist(start), allowMalformed: true);
    final firstNewline = decoded.indexOf('\n');
    if (firstNewline != -1 && firstNewline + 1 < decoded.length) {
      decoded = decoded.substring(firstNewline + 1);
    }
    return '$markerPrefix$decoded';
  }

  static String _capPrefixUtf8(String text, int maxBytes) {
    final bytes = utf8.encode(text);
    if (bytes.length <= maxBytes) return text;
    const suffix = '\n... [truncated]';
    final suffixBytes = utf8.encode(suffix).length;
    var end = (maxBytes - suffixBytes).clamp(0, bytes.length);
    while (end > 0 && (bytes[end] & 0xC0) == 0x80) {
      end--;
    }
    return '${utf8.decode(bytes.sublist(0, end), allowMalformed: true)}$suffix';
  }

  static String _formatExitStatus(String reason, int status) {
    if (status <= 0) return '$status';
    if (reason == 'CRASH_NATIVE' || reason == 'SIGNALED') {
      const sigNames = <int, String>{
        4: 'SIGILL',
        6: 'SIGABRT',
        7: 'SIGBUS',
        8: 'SIGFPE',
        9: 'SIGKILL',
        11: 'SIGSEGV',
        15: 'SIGTERM',
      };
      final name = sigNames[status];
      if (name != null) return '$status ($name)';
    }
    return '$status';
  }

  static String _formatMbFromKb(dynamic kbValue) {
    if (kbValue is! num || kbValue <= 0) return '0 MB';
    return '${(kbValue / 1024).round()} MB';
  }

  void clear() {
    _logs.clear();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _diskFlushTimer?.cancel();
    _diskFlushTimer = null;
    super.dispose();
  }

  void _writeReportHeader(StringBuffer buffer) {
    buffer.writeln('==================================================');
    buffer.writeln('Myou Diagnostics Report');
    buffer.writeln('Generated: ${DateTime.now().toUtc().toIso8601String()}');
    buffer.writeln('OS: ${Platform.operatingSystem} (${Platform.operatingSystemVersion})');
    buffer.writeln('Total Log Entries: ${_logs.length}');
    buffer.writeln('==================================================');
  }

  Future<String> exportFormattedLogsWithServerLogs({
    String? proxyBaseUrl,
    http.Client? httpClient,
  }) async {
    await flushDiskLogs().timeout(const Duration(milliseconds: 500), onTimeout: () {});

    final buffer = StringBuffer();
    _writeReportHeader(buffer);

    final exitReasons = await fetchAndroidExitReasons(maxCount: 5);
    if (exitReasons.isNotEmpty) {
      buffer.writeln();
      buffer.writeln('==================================================');
      buffer.writeln('Android Process Exit History (ApplicationExitInfo)');
      buffer.writeln('==================================================');
      for (final item in exitReasons) {
        final tsMs = item['timestampMs'];
        final ts = tsMs is num
            ? DateTime.fromMillisecondsSinceEpoch(tsMs.toInt(), isUtc: true).toIso8601String()
            : 'unknown';
        final reason = item['reason']?.toString() ?? 'UNKNOWN';
        final statusInt = (item['status'] is num) ? (item['status'] as num).toInt() : 0;
        final pid = item['pid'] ?? '?';
        final imp = item['importance'] ?? '?';
        final pss = _formatMbFromKb(item['pssKb']);
        final rss = _formatMbFromKb(item['rssKb']);
        final desc = item['description']?.toString().trim() ?? '';
        final trace = item['traceSnippet']?.toString().trim() ?? '';
        buffer.writeln(
          '• $ts | pid=$pid | reason=$reason | status=${_formatExitStatus(reason, statusInt)} | importance=$imp | pss=$pss | rss=$rss',
        );
        if (desc.isNotEmpty) buffer.writeln('  desc: $desc');
        if (trace.isNotEmpty) {
          buffer.writeln('  trace:');
          for (final line in trace.split('\n')) {
            buffer.writeln('    $line');
          }
        }
      }
    }

    try {
      final crashFile = _lastCrashFile;
      if (crashFile != null && crashFile.existsSync()) {
        final crashText = _readTailUtf8(crashFile, maxCrashFileBytes).trim();
        if (crashText.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('==================================================');
          buffer.writeln('Last Recorded Crash ($lastCrashFileName)');
          buffer.writeln('==================================================');
          buffer.writeln(crashText);
        }
      }
    } catch (e) {
      buffer.writeln();
      buffer.writeln('[LOG_SERVICE] Failed to read $lastCrashFileName: $e');
    }

    try {
      final prevFile = _previousSessionFile;
      if (prevFile != null && prevFile.existsSync()) {
        final prevText = _readTailUtf8(prevFile, maxPreviousSessionExportBytes).trim();
        if (prevText.isNotEmpty) {
          buffer.writeln();
          buffer.writeln('==================================================');
          buffer.writeln('Previous Session Log Tail ($previousSessionFileName)');
          buffer.writeln('==================================================');
          buffer.writeln(prevText);
        }
      }
    } catch (e) {
      buffer.writeln();
      buffer.writeln('[LOG_SERVICE] Failed to read $previousSessionFileName: $e');
    }

    buffer.writeln();
    buffer.writeln('==================================================');
    buffer.writeln('Current Session Logs (${_logs.length} entries)');
    buffer.writeln('==================================================');
    for (final entry in _logs) {
      buffer.writeln(entry.toString());
    }

    final client = httpClient ?? http.Client();
    try {
      List<String> serverLogs = const <String>[];
      final normalizedBase = ProxyHttpTransport.normalizeBaseUrl(
        proxyBaseUrl ?? ProxyClient.defaultBaseUrl,
      );
      final uri = Uri.parse('$normalizedBase/api/logs');
      final resp = await client.get(uri).timeout(const Duration(milliseconds: 1500));
      if (resp.statusCode == 200) {
        final decoded = jsonDecode(resp.body);
        if (decoded is! Map<String, dynamic>) {
          throw const FormatException('Expected JSON object');
        }
        serverLogs = (decoded['logs'] as List<dynamic>?)?.map((e) => e.toString()).toList() ?? [];
      } else {
        buffer.writeln();
        buffer.writeln('[Proxy Server Logs HTTP ${resp.statusCode}]');
      }
      if (serverLogs.isNotEmpty) {
        buffer.writeln();
        buffer.writeln('==================================================');
        buffer.writeln('Proxy Server Live Activity Logs ($normalizedBase)');
        buffer.writeln('==================================================');
        for (final l in serverLogs) {
          buffer.writeln(l);
        }
      }
    } catch (e) {
      buffer.writeln();
      buffer.writeln('[Proxy Server Logs Unavailable: $e]');
    } finally {
      if (httpClient == null) client.close();
    }

    return buffer.toString();
  }

  Future<String> uploadLogs({String? proxyBaseUrl, http.Client? httpClient}) async {
    final client = httpClient ?? http.Client();
    try {
      final content = await exportFormattedLogsWithServerLogs(
        proxyBaseUrl: proxyBaseUrl,
        httpClient: client,
      );

      String directError;
      try {
        final response = await client
            .post(
              Uri.parse('https://dpaste.org/api/'),
              body: {'content': content, 'format': 'url', 'expires': '604800', 'lexer': '_text'},
            )
            .timeout(const Duration(seconds: 12));

        if (response.statusCode >= 200 && response.statusCode < 300) {
          final url = protocol.parseValidHttpUrl(response.body);
          if (url != null) return url;
          directError = 'Invalid response from dpaste.org';
        } else {
          directError = protocol.formatHttpError(response.statusCode, response.body);
        }
      } catch (e) {
        directError = e.toString();
      }

      // Direct upload can fail on VPN exit IPs (e.g., dpaste.org HTTP 403 Security Check).
      // Relay through the home proxy server so it uploads from the residential IP.
      final normalizedBase = ProxyHttpTransport.normalizeBaseUrl(
        proxyBaseUrl ?? ProxyClient.defaultBaseUrl,
      );
      String relayError;
      try {
        final relayResp = await client
            .post(
              Uri.parse('$normalizedBase/api/logs/upload'),
              headers: const {'Content-Type': 'text/plain; charset=utf-8'},
              body: content,
            )
            // Comfortably above the server's sequential dpaste.org (12s) + paste.rs (12s) deadlines.
            .timeout(const Duration(seconds: 28));

        if (relayResp.statusCode >= 200 && relayResp.statusCode < 300) {
          final decoded = jsonDecode(relayResp.body);
          if (decoded is Map && decoded['url'] is String) {
            final url = protocol.parseValidHttpUrl(decoded['url'] as String);
            if (url != null) return url;
          }
          relayError = 'Invalid response from proxy relay';
        } else {
          relayError = protocol.formatHttpError(relayResp.statusCode, relayResp.body);
          log('[LOGS] Proxy upload relay HTTP ${relayResp.statusCode}: $relayError');
        }
      } catch (e) {
        relayError = e.toString();
        log('[LOGS] Proxy upload relay failed: $e');
      }

      throw Exception('Direct upload failed ($directError); proxy relay failed ($relayError)');
    } finally {
      if (httpClient == null) client.close();
    }
  }

  Future<void> copyToClipboard(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }
}
