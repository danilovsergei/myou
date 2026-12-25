import 'dart:async';
import 'dart:math' as math;

import '../services/log_service.dart';

typedef WatchProgressReporterFn =
    Future<void> Function({required String videoId, required Map<String, dynamic> payload});

/// Immutable JSON-serializable payload sent to `POST /api/watch-progress/<videoId>`.
class WatchProgressPayload {
  final String videoId;
  final String sessionId;
  final String event;
  final double st;
  final double et;
  final double positionSec;
  final double durationSec;
  final bool isLive;

  const WatchProgressPayload({
    required this.videoId,
    required this.sessionId,
    required this.event,
    required this.st,
    required this.et,
    required this.positionSec,
    required this.durationSec,
    this.isLive = false,
  });

  Map<String, dynamic> toJson() => {
    'sessionId': sessionId,
    'event': event,
    'st': st,
    'et': et,
    'positionSec': positionSec,
    'durationSec': durationSec,
    'isLive': isLive,
  };
}

/// Tracks playback state and emits best-effort watch-progress segments to the proxy.
class WatchProgressTracker {
  final String videoId;
  final String sessionId;
  final WatchProgressReporterFn onReport;
  final Duration startThreshold;
  final Duration heartbeatInterval;

  Duration _duration;
  bool _isLive;

  Duration get duration => _duration;

  bool _playing = false;
  bool _buffering = false;
  bool _seeking = false;
  bool _reloading = false;
  bool _started = false;
  bool _ended = false;
  bool _exited = false;
  bool _disposed = false;

  Duration? _lastTickPosition;
  Duration _watchedBeforeStart = Duration.zero;
  double _segmentStartSec = 0;
  double _currentPosSec = 0;
  Timer? _heartbeatTimer;

  static int _sessionCounter = 0;

  WatchProgressTracker({
    required this.videoId,
    String? sessionId,
    required this.onReport,
    Duration duration = Duration.zero,
    Duration initialPosition = Duration.zero,
    bool isLive = false,
    this.startThreshold = const Duration(seconds: 5),
    this.heartbeatInterval = const Duration(seconds: 60),
  }) : sessionId = sessionId ?? _generateSessionId(),
       _duration = duration,
       _isLive = isLive {
    if (initialPosition > Duration.zero) {
      final sec = _toSec(initialPosition);
      _segmentStartSec = sec;
      _currentPosSec = sec;
      _lastTickPosition = initialPosition;
    }
  }

  static String _generateSessionId() {
    _sessionCounter++;
    final ts = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    final seq = _sessionCounter.toRadixString(36);
    return '$ts-$seq';
  }

  static double _toSec(Duration d) {
    if (d <= Duration.zero) return 0;
    return d.inMilliseconds / 1000.0;
  }

  bool get _isActivelyPlaying =>
      _playing && !_buffering && !_seeking && !_reloading && !_ended && !_exited && !_disposed;

  Duration get _effectiveStartThreshold {
    if (!_isLive && _duration > Duration.zero) {
      final proportionalMs = (_duration.inMilliseconds * 0.4).round();
      final minFloorMs = math.min(startThreshold.inMilliseconds, 1000);
      final targetMs = math.min(startThreshold.inMilliseconds, proportionalMs);
      return Duration(milliseconds: math.max(minFloorMs, targetMs));
    }
    return startThreshold;
  }

  void updateDuration(Duration duration) {
    if (duration > Duration.zero) {
      _duration = duration;
    }
  }

  void updateIsLive(bool isLive) {
    _isLive = isLive;
  }

  void onPlayingChanged(bool playing) {
    final wasPlaying = _playing;
    _playing = playing;
    if (_reloading || _seeking || _ended || _exited || _disposed) return;

    if (playing) {
      _lastTickPosition ??= Duration(milliseconds: (_currentPosSec * 1000).round());
      if (_started && _isActivelyPlaying) {
        _startHeartbeat();
      }
      return;
    }

    _stopHeartbeat();
    if (_started && wasPlaying) {
      final et = math.max(_segmentStartSec, _currentPosSec);
      if (et > _segmentStartSec) {
        _emit('pause', st: _segmentStartSec, et: et, positionSec: _currentPosSec);
        _segmentStartSec = et;
      }
    }
  }

  void onBufferingChanged(bool buffering) {
    _buffering = buffering;
    if (buffering) {
      _stopHeartbeat();
    } else if (_started && _isActivelyPlaying) {
      _startHeartbeat();
    }
  }

  void onPositionTick(Duration pos) {
    if (_disposed || _exited || _ended || _reloading || _seeking) return;
    final safePos = pos < Duration.zero ? Duration.zero : pos;
    final posSec = _toSec(safePos);

    if (!_started) {
      if (!_isActivelyPlaying) {
        _lastTickPosition = safePos;
        _currentPosSec = posSec;
        return;
      }
      final prev = _lastTickPosition ?? safePos;
      final delta = safePos - prev;
      if (delta > Duration.zero && delta <= const Duration(seconds: 10)) {
        _watchedBeforeStart += delta;
      }
      _lastTickPosition = safePos;
      _currentPosSec = posSec;

      if (_watchedBeforeStart >= _effectiveStartThreshold) {
        _started = true;
        final et = math.max(_segmentStartSec, posSec);
        _emit('start', st: _segmentStartSec, et: et, positionSec: posSec);
        _segmentStartSec = et;
        _startHeartbeat();
        _checkCompletion(posSec);
      }
      return;
    }

    _lastTickPosition = safePos;
    _currentPosSec = posSec;
    _checkCompletion(posSec);
  }

  void _checkCompletion(double posSec) {
    if (_ended || _isLive || _duration <= Duration.zero) return;
    final durSec = _toSec(_duration);
    final remaining = durSec - posSec;
    if (posSec >= durSec * 0.95 || remaining <= 2.0) {
      _ended = true;
      _stopHeartbeat();
      final st = math.min(_segmentStartSec, durSec);
      _emit('ended', st: st, et: durSec, positionSec: durSec);
      _segmentStartSec = durSec;
    }
  }

  void onSeekStart() {
    _seeking = true;
    _stopHeartbeat();
  }

  void onSeekCancel() {
    if (!_seeking) return;
    _seeking = false;
    if (_isActivelyPlaying && _started && !_ended && !_exited && !_reloading && !_disposed) {
      _startHeartbeat();
    }
  }

  void onSeekCommit(Duration from, Duration to) {
    _seeking = false;
    final safeFrom = from < Duration.zero ? Duration.zero : from;
    final safeTo = to < Duration.zero ? Duration.zero : to;
    final fromSec = _toSec(safeFrom);
    final toSec = _toSec(safeTo);
    _lastTickPosition = safeTo;
    _currentPosSec = toSec;

    if (!_started || _ended || _exited || _reloading || _disposed) {
      _segmentStartSec = toSec;
      return;
    }

    final et = math.max(_segmentStartSec, fromSec);
    _emit('seek', st: _segmentStartSec, et: et, positionSec: toSec);
    _segmentStartSec = toSec;
    if (_isActivelyPlaying) {
      _startHeartbeat();
    }
  }

  void onStreamReloadStart() {
    _reloading = true;
    _stopHeartbeat();
  }

  void onStreamReloadEnd(Duration resumeAt) {
    if (!_reloading) return;
    final safePos = resumeAt < Duration.zero ? Duration.zero : resumeAt;
    final resumeSec = _toSec(safePos);
    final prevPosSec = _currentPosSec;
    _reloading = false;
    _lastTickPosition = safePos;
    _currentPosSec = resumeSec;
    if (!_started || _ended || _exited || _disposed) {
      _segmentStartSec = resumeSec;
      return;
    }
    if (resumeSec < _segmentStartSec || resumeSec > prevPosSec + 10) {
      _segmentStartSec = resumeSec;
    }
    if (_isActivelyPlaying) {
      _startHeartbeat();
    }
  }

  void onAppBackgrounded({required bool willPause}) {
    if (willPause) {
      onPlayingChanged(false);
    }
  }

  void onExit() {
    if (_exited || _disposed) return;
    _exited = true;
    _stopHeartbeat();
    if (!_started || _ended) return;
    final et = math.max(_segmentStartSec, _currentPosSec);
    _emit('exit', st: _segmentStartSec, et: et, positionSec: _currentPosSec);
    _segmentStartSec = et;
  }

  void _startHeartbeat() {
    _stopHeartbeat();
    if (heartbeatInterval <= Duration.zero || !_isActivelyPlaying || !_started) return;
    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      if (!_isActivelyPlaying || !_started || _ended || _exited || _disposed) return;
      if (_currentPosSec <= _segmentStartSec) return;
      _emit('progress', st: _segmentStartSec, et: _currentPosSec, positionSec: _currentPosSec);
      _segmentStartSec = _currentPosSec;
    });
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  void _emit(String event, {required double st, required double et, required double positionSec}) {
    final payload = WatchProgressPayload(
      videoId: videoId,
      sessionId: sessionId,
      event: event,
      st: st,
      et: et,
      positionSec: positionSec,
      durationSec: _isLive ? 0 : _toSec(_duration),
      isLive: _isLive,
    );
    unawaited(
      onReport(videoId: videoId, payload: payload.toJson()).catchError((Object e) {
        LogService.instance.log('[WATCH] report failed for $videoId ($event): $e');
      }),
    );
  }

  void dispose() {
    _disposed = true;
    _stopHeartbeat();
  }
}
