import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../services/log_service.dart';
import 'player_backend.dart';
import 'watch_progress_tracker.dart';

class PlayerSeekController {
  final PlayerBackend _backend;
  final WatchProgressTracker _watchTracker;
  final ValueNotifier<Duration> _positionListenable;
  final bool Function() _canSeek;
  final VoidCallback _onChanged;
  final void Function(bool active) _onSeekInteractionChanged;

  final ValueNotifier<Duration?> dragSeekListenable = ValueNotifier<Duration?>(null);

  Timer? _commitTimer;
  Duration? _tvPendingSeek;
  Duration? _seekFromPosition;
  bool _seeking = false;
  int _seekSeq = 0;

  PlayerSeekController({
    required PlayerBackend backend,
    required WatchProgressTracker watchTracker,
    required ValueNotifier<Duration> positionListenable,
    required bool Function() canSeek,
    required VoidCallback onChanged,
    required void Function(bool active) onSeekInteractionChanged,
  }) : _backend = backend,
       _watchTracker = watchTracker,
       _positionListenable = positionListenable,
       _canSeek = canSeek,
       _onChanged = onChanged,
       _onSeekInteractionChanged = onSeekInteractionChanged;

  Duration? get tvPendingSeek => _tvPendingSeek;
  Duration? get dragSeekPosition => dragSeekListenable.value;
  bool get isDragSeeking => dragSeekListenable.value != null;
  bool get isSeeking => isDragSeeking || _seeking;

  void beginDragSeek(Duration target) {
    if (!_canSeek()) return;
    cancelPendingSeek(notify: false);
    _onSeekInteractionChanged(true);
    _seekFromPosition = _positionListenable.value;
    dragSeekListenable.value = target;
    _watchTracker.onSeekStart();
  }

  void updateDragSeek(Duration target) {
    if (!_canSeek()) return;
    dragSeekListenable.value = target;
  }

  Future<void> _executeSeek({
    required String label,
    required Duration fromPos,
    required Duration target,
    required int seq,
    required bool notifyOnFinish,
    required bool rollbackPosition,
  }) async {
    _seeking = true;
    try {
      await _backend.seek(target);
    } catch (e) {
      LogService.instance.log('[MYOU_PLAYER] $label failed: $e');
      if (seq != _seekSeq) return;
      _tvPendingSeek = null;
      if (!_canSeek()) {
        _watchTracker.onSeekCancel();
        _onSeekInteractionChanged(false);
        return;
      }
      _watchTracker.onSeekCancel();
      if (rollbackPosition) {
        _positionListenable.value = fromPos;
      }
      if (notifyOnFinish) _onChanged();
      _onSeekInteractionChanged(false);
      return;
    } finally {
      if (seq == _seekSeq) {
        _seeking = false;
      }
    }
    if (seq != _seekSeq) return;
    _tvPendingSeek = null;
    if (!_canSeek()) {
      _watchTracker.onSeekCancel();
      _onSeekInteractionChanged(false);
      return;
    }
    _watchTracker.onSeekCommit(fromPos, target);
    _positionListenable.value = target;
    if (notifyOnFinish) _onChanged();
    _onSeekInteractionChanged(false);
  }

  Future<void> commitDragSeek(Duration target) async {
    if (!_canSeek()) {
      cancelPendingSeek();
      return;
    }
    final fromPos = _seekFromPosition ?? _positionListenable.value;
    final seq = ++_seekSeq;
    _commitTimer?.cancel();
    _commitTimer = null;
    _seekFromPosition = null;
    _tvPendingSeek = null;
    dragSeekListenable.value = null;
    _positionListenable.value = target;
    await _executeSeek(
      label: 'commitDragSeek',
      fromPos: fromPos,
      target: target,
      seq: seq,
      notifyOnFinish: false,
      rollbackPosition: true,
    );
  }

  void cancelPendingSeek({bool notify = true}) {
    final wasActive = _seeking || dragSeekListenable.value != null || _tvPendingSeek != null;
    _seekSeq++;
    _seeking = false;
    _commitTimer?.cancel();
    _commitTimer = null;
    _seekFromPosition = null;
    if (dragSeekListenable.value != null) {
      dragSeekListenable.value = null;
    }
    _watchTracker.onSeekCancel();
    if (_tvPendingSeek != null) {
      _tvPendingSeek = null;
      if (notify) _onChanged();
    }
    if (wasActive) {
      _onSeekInteractionChanged(false);
    }
  }

  void tvSeekBy(int deltaSeconds) {
    final durMs = _watchTracker.duration.inMilliseconds;
    if (!_canSeek() || durMs <= 0) return;
    final seq = ++_seekSeq;
    if (_tvPendingSeek == null) {
      _seekFromPosition = _positionListenable.value;
      _watchTracker.onSeekStart();
    }
    final base = _tvPendingSeek ?? _positionListenable.value;
    final nextMs = (base.inMilliseconds + deltaSeconds * 1000).clamp(0, durMs);
    _tvPendingSeek = Duration(milliseconds: nextMs);
    _onSeekInteractionChanged(true);
    _onChanged();
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 250), () async {
      final commitTarget = _tvPendingSeek;
      if (commitTarget == null || !_canSeek() || seq != _seekSeq) {
        if (seq == _seekSeq) cancelPendingSeek();
        return;
      }
      final fromPos = _seekFromPosition ?? _positionListenable.value;
      _seekFromPosition = null;
      await _executeSeek(
        label: 'tvSeekBy',
        fromPos: fromPos,
        target: commitTarget,
        seq: seq,
        notifyOnFinish: true,
        rollbackPosition: false,
      );
    });
  }

  Future<void> seekToPosition(Duration desired) async {
    if (!_canSeek()) return;
    final seq = ++_seekSeq;
    _commitTimer?.cancel();
    _commitTimer = null;
    _seekFromPosition = null;
    _tvPendingSeek = null;
    dragSeekListenable.value = null;
    final safeMs = desired.inMilliseconds < 0 ? 0 : desired.inMilliseconds;
    final durMs = _watchTracker.duration.inMilliseconds;
    final target = durMs > 0
        ? Duration(milliseconds: safeMs.clamp(0, durMs))
        : Duration(milliseconds: safeMs);
    final fromPos = _positionListenable.value;
    _onSeekInteractionChanged(true);
    _watchTracker.onSeekStart();
    _positionListenable.value = target;
    await _executeSeek(
      label: 'seekToPosition',
      fromPos: fromPos,
      target: target,
      seq: seq,
      notifyOnFinish: false,
      rollbackPosition: true,
    );
  }

  Future<void> seekToChapter(VideoChapter chapter) async {
    final safeStartSec = chapter.startSeconds < 0 ? 0 : chapter.startSeconds;
    await seekToPosition(Duration(seconds: safeStartSec));
  }

  void cancelTimers() {
    _seekSeq++;
    _seeking = false;
    _commitTimer?.cancel();
    _commitTimer = null;
  }

  void dispose() {
    cancelTimers();
    dragSeekListenable.dispose();
  }
}
