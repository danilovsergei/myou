import 'package:flutter/material.dart';

const List<double> kPlaybackSpeedOptions = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0];
const double kDefaultPlaybackSpeed = 1.0;

String formatPlaybackSpeed(double speed) {
  if (speed == speed.roundToDouble()) {
    return '${speed.toInt()}x';
  }
  return '${speed.toStringAsFixed(2).replaceFirst(RegExp(r'0+$'), '')}x';
}

String playbackSpeedMenuLabel(double speed) {
  final formatted = formatPlaybackSpeed(speed);
  return speed == kDefaultPlaybackSpeed ? '$formatted (Normal)' : formatted;
}

/// Timing thresholds used by `PlayerController` and its playback helpers.
class PlayerTiming {
  final Duration errorRetryDelay;
  final Duration watchStartThreshold;
  final Duration watchHeartbeatInterval;
  final Duration backgroundVideoDisableDelay;
  final Duration resumeCoverTimeout;

  const PlayerTiming({
    this.errorRetryDelay = const Duration(seconds: 2),
    this.watchStartThreshold = const Duration(seconds: 5),
    this.watchHeartbeatInterval = const Duration(seconds: 60),
    this.backgroundVideoDisableDelay = const Duration(seconds: 60),
    this.resumeCoverTimeout = const Duration(seconds: 6),
  });
}

class PlayerDiagnostics {
  final String? hwdec;
  final String? vo;
  final String? videoCodec;
  final int droppedFrames;
  final double videoAspectRatio;

  const PlayerDiagnostics({
    this.hwdec,
    this.vo,
    this.videoCodec,
    this.droppedFrames = 0,
    this.videoAspectRatio = 16 / 9,
  });

  PlayerDiagnostics copyWith({
    String? hwdec,
    String? vo,
    String? videoCodec,
    int? droppedFrames,
    double? videoAspectRatio,
  }) => PlayerDiagnostics(
    hwdec: hwdec ?? this.hwdec,
    vo: vo ?? this.vo,
    videoCodec: videoCodec ?? this.videoCodec,
    droppedFrames: droppedFrames ?? this.droppedFrames,
    videoAspectRatio: videoAspectRatio ?? this.videoAspectRatio,
  );
}

class PlayerFocusNodes {
  final FocusNode root = FocusNode(debugLabel: 'player_root');
  final FocusNode back = FocusNode(debugLabel: 'player_back_button');
  final FocusNode logs = FocusNode(debugLabel: 'player_logs_button');
  final FocusNode chapters = FocusNode(debugLabel: 'player_chapters_button');
  final FocusNode audioTrack = FocusNode(debugLabel: 'player_audio_track_button');
  final FocusNode subtitles = FocusNode(debugLabel: 'player_subtitles_button');
  final FocusNode speed = FocusNode(debugLabel: 'player_speed_button');
  final FocusNode quality = FocusNode(debugLabel: 'player_quality_button');
  final FocusNode play = FocusNode(debugLabel: 'player_play_pause');
  final FocusNode progress = FocusNode(debugLabel: 'player_progress_bar');
  final FocusNode firstRelatedCard = FocusNode(debugLabel: 'first_related_card');

  void dispose() {
    root.dispose();
    back.dispose();
    logs.dispose();
    chapters.dispose();
    audioTrack.dispose();
    subtitles.dispose();
    speed.dispose();
    quality.dispose();
    play.dispose();
    progress.dispose();
    firstRelatedCard.dispose();
  }
}
