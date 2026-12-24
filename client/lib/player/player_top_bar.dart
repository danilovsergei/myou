import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../ui/app_theme.dart';
import '../ui/tv_focusable.dart';

class PlayerTopBar extends StatelessWidget {
  final bool isTv;
  final bool compact;
  final bool showLoadingCover;
  final String title;
  final String channel;
  final bool showChaptersButton;
  final List<AudioTrackOption> audioTracks;
  final AudioTrackOption? selectedAudioTrack;
  final bool showAudioTrackPicker;
  final bool showSpeedPicker;
  final double playbackSpeed;
  final double defaultPlaybackSpeed;
  final List<double> speedOptions;
  final String Function(double speed) formatSpeed;
  final String Function(double speed) speedMenuLabel;
  final List<VideoStreamOption> streams;
  final VideoStreamOption? selectedStream;
  final FocusNode backButtonFocusNode;
  final FocusNode logsButtonFocusNode;
  final FocusNode chaptersButtonFocusNode;
  final FocusNode audioTrackButtonFocusNode;
  final FocusNode speedButtonFocusNode;
  final FocusNode qualityButtonFocusNode;
  final FocusNode playButtonFocusNode;
  final FocusNode progressFocusNode;
  final VoidCallback onExit;
  final VoidCallback onOpenDiagnostics;
  final VoidCallback onOpenTvChaptersDialog;
  final VoidCallback onOpenTvAudioTrackDialog;
  final ValueChanged<AudioTrackOption> onSelectAudioTrack;
  final VoidCallback onOpenTvSpeedDialog;
  final ValueChanged<double> onSelectSpeed;
  final VoidCallback onOpenTvQualityDialog;
  final ValueChanged<VideoStreamOption> onSelectQuality;
  final VoidCallback onPauseAutoHide;
  final VoidCallback onResumeAutoHide;

  const PlayerTopBar({
    super.key,
    required this.isTv,
    required this.compact,
    required this.showLoadingCover,
    required this.title,
    required this.channel,
    required this.showChaptersButton,
    required this.audioTracks,
    required this.selectedAudioTrack,
    required this.showAudioTrackPicker,
    required this.showSpeedPicker,
    required this.playbackSpeed,
    required this.defaultPlaybackSpeed,
    required this.speedOptions,
    required this.formatSpeed,
    required this.speedMenuLabel,
    required this.streams,
    required this.selectedStream,
    required this.backButtonFocusNode,
    required this.logsButtonFocusNode,
    required this.chaptersButtonFocusNode,
    required this.audioTrackButtonFocusNode,
    required this.speedButtonFocusNode,
    required this.qualityButtonFocusNode,
    required this.playButtonFocusNode,
    required this.progressFocusNode,
    required this.onExit,
    required this.onOpenDiagnostics,
    required this.onOpenTvChaptersDialog,
    required this.onOpenTvAudioTrackDialog,
    required this.onSelectAudioTrack,
    required this.onOpenTvSpeedDialog,
    required this.onSelectSpeed,
    required this.onOpenTvQualityDialog,
    required this.onSelectQuality,
    required this.onPauseAutoHide,
    required this.onResumeAutoHide,
  });

  Widget _buildAudioTrackPillContent(AudioTrackOption track) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.audiotrack, color: Colors.white, size: 14),
        if (track.shortCode.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text(
            track.shortCode,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final showQualityPicker = streams.length > 1 && selectedStream != null;
    final tvTopNodes = <FocusNode>[
      backButtonFocusNode,
      logsButtonFocusNode,
      if (showChaptersButton) chaptersButtonFocusNode,
      if (showAudioTrackPicker) audioTrackButtonFocusNode,
      if (showSpeedPicker) speedButtonFocusNode,
      if (showQualityPicker) qualityButtonFocusNode,
    ];
    VoidCallback? tvFocusLeft(FocusNode node) {
      final idx = tvTopNodes.indexOf(node);
      if (idx <= 0) return null;
      return () => tvTopNodes[idx - 1].requestFocus();
    }

    VoidCallback? tvFocusRight(FocusNode node) {
      final idx = tvTopNodes.indexOf(node);
      if (idx < 0 || idx >= tvTopNodes.length - 1) return null;
      return () => tvTopNodes[idx + 1].requestFocus();
    }

    VoidCallback tvFocusDown() =>
        () => (showLoadingCover ? progressFocusNode : playButtonFocusNode).requestFocus();

    final isCustomSpeed = playbackSpeed != defaultPlaybackSpeed;
    final speedColor = isCustomSpeed ? AppColors.accentSky : Colors.white;
    final speedBorderColor = isCustomSpeed ? AppColors.accentSky : Colors.white24;
    final speedLabel = formatSpeed(playbackSpeed);
    final speedPillContent = (!isTv && compact)
        ? Text(
            speedLabel,
            style: TextStyle(color: speedColor, fontSize: 12, fontWeight: FontWeight.bold),
          )
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.speed_rounded, color: speedColor, size: 15),
              const SizedBox(width: 4),
              Text(
                speedLabel,
                style: TextStyle(color: speedColor, fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ],
          );

    final pillPadding = EdgeInsets.symmetric(
      horizontal: compact ? 8 : 10,
      vertical: compact ? 5 : 6,
    );
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Colors.black.withValues(alpha: 0.8),
              Colors.transparent,
            ],
          ),
        ),
        padding: EdgeInsets.fromLTRB(
          compact ? 4 : 12,
          compact ? 4 : MediaQuery.paddingOf(context).top + 8,
          compact ? 6 : 12,
          compact ? 8 : 16,
        ),
        child: Row(
          children: [
            if (isTv)
              TvFocusable(
                key: const Key('player_back_button'),
                focusNode: backButtonFocusNode,
                onRight: tvFocusRight(backButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(24),
                focusedBorderColor: Colors.white,
                padding: const EdgeInsets.all(8),
                onTap: onExit,
                child: const Icon(Icons.arrow_back, color: Colors.white),
              )
            else
              IconButton(
                key: const Key('player_back_button'),
                onPressed: onExit,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                icon: const Icon(Icons.arrow_back, color: Colors.white),
                tooltip: 'Back to videos',
              ),
            SizedBox(width: compact ? 4 : 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    channel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  ),
                ],
              ),
            ),
            if (isTv)
              TvFocusable(
                key: const Key('player_logs_button'),
                focusNode: logsButtonFocusNode,
                onLeft: tvFocusLeft(logsButtonFocusNode),
                onRight: tvFocusRight(logsButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(24),
                focusedBorderColor: Colors.white,
                padding: const EdgeInsets.all(8),
                onTap: onOpenDiagnostics,
                child: const Icon(Icons.bug_report_outlined, color: Colors.white),
              )
            else
              IconButton(
                key: const Key('player_logs_button'),
                onPressed: onOpenDiagnostics,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 36, minHeight: 36) : null,
                padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                icon: const Icon(Icons.bug_report_outlined, color: Colors.white),
                tooltip: 'Diagnostics & Logs',
              ),
            if (showChaptersButton) ...[
              SizedBox(width: compact ? 4 : 6),
              TvFocusable(
                key: const Key('player_chapters_button'),
                focusNode: chaptersButtonFocusNode,
                onLeft: tvFocusLeft(chaptersButtonFocusNode),
                onRight: tvFocusRight(chaptersButtonFocusNode),
                onDown: tvFocusDown(),
                borderRadius: BorderRadius.circular(16),
                normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                normalBorderColor: Colors.white24,
                focusedBorderColor: Colors.white,
                padding: pillPadding,
                onTap: onOpenTvChaptersDialog,
                child: const Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.list_rounded, color: Colors.white, size: 15),
                    SizedBox(width: 4),
                    Text(
                      'Chapters',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (showAudioTrackPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (isTv)
                TvFocusable(
                  key: const Key('player_audio_track_button'),
                  focusNode: audioTrackButtonFocusNode,
                  onLeft: tvFocusLeft(audioTrackButtonFocusNode),
                  onRight: tvFocusRight(audioTrackButtonFocusNode),
                  onDown: tvFocusDown(),
                  borderRadius: BorderRadius.circular(16),
                  normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                  normalBorderColor: Colors.white24,
                  focusedBorderColor: Colors.white,
                  padding: pillPadding,
                  onTap: onOpenTvAudioTrackDialog,
                  child: _buildAudioTrackPillContent(selectedAudioTrack!),
                )
              else
                PopupMenuButton<AudioTrackOption>(
                  key: const Key('player_audio_track_button'),
                  tooltip: 'Audio track',
                  color: AppColors.dialogBg,
                  onOpened: onPauseAutoHide,
                  onCanceled: onResumeAutoHide,
                  onSelected: onSelectAudioTrack,
                  itemBuilder: (_) => audioTracks
                      .map(
                        (track) => PopupMenuItem<AudioTrackOption>(
                          value: track,
                          child: Text(
                            track.displayLabel,
                            style: TextStyle(
                              color: track.formatId == selectedAudioTrack?.formatId
                                  ? AppColors.brandRed
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: pillPadding,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: _buildAudioTrackPillContent(selectedAudioTrack!),
                  ),
                ),
            ],
            if (showSpeedPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (isTv)
                TvFocusable(
                  key: const Key('player_speed_button'),
                  focusNode: speedButtonFocusNode,
                  onLeft: tvFocusLeft(speedButtonFocusNode),
                  onRight: tvFocusRight(speedButtonFocusNode),
                  onDown: tvFocusDown(),
                  borderRadius: BorderRadius.circular(16),
                  normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                  normalBorderColor: speedBorderColor,
                  focusedBorderColor: Colors.white,
                  padding: pillPadding,
                  onTap: onOpenTvSpeedDialog,
                  child: speedPillContent,
                )
              else
                PopupMenuButton<double>(
                  key: const Key('player_speed_button'),
                  tooltip: 'Playback speed',
                  color: AppColors.dialogBg,
                  onOpened: onPauseAutoHide,
                  onCanceled: onResumeAutoHide,
                  onSelected: onSelectSpeed,
                  itemBuilder: (_) => speedOptions
                      .map(
                        (speed) => PopupMenuItem<double>(
                          value: speed,
                          child: Text(
                            speedMenuLabel(speed),
                            style: TextStyle(
                              color: speed == playbackSpeed ? AppColors.brandRed : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: pillPadding,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: speedBorderColor),
                    ),
                    child: speedPillContent,
                  ),
                ),
            ],
            if (showQualityPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (isTv)
                TvFocusable(
                  key: const Key('player_quality_button'),
                  focusNode: qualityButtonFocusNode,
                  onLeft: tvFocusLeft(qualityButtonFocusNode),
                  onRight: tvFocusRight(qualityButtonFocusNode),
                  onDown: tvFocusDown(),
                  borderRadius: BorderRadius.circular(16),
                  normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
                  normalBorderColor: Colors.white24,
                  focusedBorderColor: Colors.white,
                  padding: pillPadding,
                  onTap: onOpenTvQualityDialog,
                  child: Text(
                    '${selectedStream!.height}p',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                )
              else
                PopupMenuButton<VideoStreamOption>(
                  key: const Key('player_quality_button'),
                  color: AppColors.dialogBg,
                  onOpened: onPauseAutoHide,
                  onCanceled: onResumeAutoHide,
                  onSelected: onSelectQuality,
                  itemBuilder: (_) => streams
                      .map(
                        (s) => PopupMenuItem<VideoStreamOption>(
                          value: s,
                          child: Text(
                            '${s.height}p',
                            style: TextStyle(
                              color: s.formatId == selectedStream?.formatId
                                  ? AppColors.brandRed
                                  : Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      )
                      .toList(),
                  child: Container(
                    padding: pillPadding,
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Text(
                      '${selectedStream!.height}p',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
