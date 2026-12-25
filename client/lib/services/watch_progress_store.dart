import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:myou_protocol/myou_protocol.dart';

@immutable
class LocalWatchProgress {
  final int? resumePositionSeconds;
  final int? watchedPercent;
  final int? durationSeconds;
  final DateTime recordedAt;

  const LocalWatchProgress({
    required this.resumePositionSeconds,
    required this.watchedPercent,
    this.durationSeconds,
    required this.recordedAt,
  });

  bool sameProgressAs(LocalWatchProgress? other) =>
      other != null &&
      other.resumePositionSeconds == resumePositionSeconds &&
      other.watchedPercent == watchedPercent &&
      other.durationSeconds == durationSeconds;
}

/// In-memory overlay of locally observed watch progress so video lists update
/// immediately when returning from the player without waiting for server re-fetch.
class WatchProgressStore extends ChangeNotifier {
  static const int maxEntries = 128;

  final DateTime Function() _clock;
  final Map<String, LocalWatchProgress> _entries = {};
  bool _disposed = false;
  bool _deferredNotifyScheduled = false;

  WatchProgressStore({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  LocalWatchProgress? progressFor(String videoId) => _entries[videoId];

  void record({
    required String videoId,
    required Duration position,
    required Duration duration,
    bool isLive = false,
    bool deferNotify = false,
  }) {
    if (_disposed || isLive || videoId.isEmpty) return;

    final posSec = position.inSeconds < 0 ? 0 : position.inSeconds;
    final durSec = duration.inSeconds > 0 ? duration.inSeconds : null;

    final int? watchedPercent;
    if (posSec > 0 &&
        durSec != null &&
        ((durSec > 10 && posSec >= durSec - 5) || (posSec * 100 / durSec) >= 95)) {
      watchedPercent = 100;
    } else if (posSec > 0 && durSec != null) {
      watchedPercent = ((posSec * 100) / durSec).round().clamp(1, 99);
    } else {
      watchedPercent = null;
    }

    final next = LocalWatchProgress(
      resumePositionSeconds: posSec > 0 ? posSec : null,
      watchedPercent: watchedPercent,
      durationSeconds: durSec,
      recordedAt: _clock(),
    );
    final prev = _entries[videoId];
    if (next.sameProgressAs(prev)) return;

    if (prev == null && _entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first);
    } else if (prev != null) {
      _entries.remove(videoId);
    }
    _entries[videoId] = next;

    if (deferNotify) {
      _scheduleDeferredNotify();
    } else {
      notifyListeners();
    }
  }

  static const Duration _serverReconcileMinAge = Duration(minutes: 2);

  /// Drops local overrides at least [_serverReconcileMinAge] old for videos returned by an
  /// explicit server refresh, letting newer cross-device server progress win once sync lag passes.
  void reconcileWithServer(Iterable<RecommendedVideo> serverVideos) {
    if (_disposed || _entries.isEmpty) return;
    final cutoff = _clock().subtract(_serverReconcileMinAge);
    var changed = false;
    for (final video in serverVideos) {
      final entry = _entries[video.id];
      if (entry != null && !entry.recordedAt.isAfter(cutoff)) {
        _entries.remove(video.id);
        changed = true;
      }
    }
    if (changed) {
      notifyListeners();
    }
  }

  RecommendedVideo applyTo(RecommendedVideo video) {
    if (video.isLive) return video;
    final entry = _entries[video.id];
    if (entry == null) return video;
    final effectivePercent = (entry.watchedPercent == null && entry.resumePositionSeconds != null)
        ? video.watchedPercent
        : entry.watchedPercent;
    return video.withWatchProgress(
      resumePositionSeconds: entry.resumePositionSeconds,
      watchedPercent: effectivePercent,
      durationSeconds: entry.durationSeconds,
    );
  }

  void _scheduleDeferredNotify() {
    if (_deferredNotifyScheduled) return;
    _deferredNotifyScheduled = true;
    scheduleMicrotask(() {
      _deferredNotifyScheduled = false;
      if (!_disposed) {
        notifyListeners();
      }
    });
  }

  void clear() {
    if (_disposed || _entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
