import 'dart:async';

import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../ui/app_theme.dart';
import '../ui/tv_focusable.dart';
import 'player_controller.dart';
import 'player_state.dart';
import 'player_subtitle_widgets.dart';

enum PlayerTvPicker { chapters, audioTrack, subtitles, speed, quality }

class PlayerTopBar extends StatelessWidget {
  final PlayerController controller;
  final PlayerFocusNodes focusNodes;
  final bool compact;
  final VoidCallback onExit;
  final VoidCallback onOpenDiagnostics;
  final ValueChanged<PlayerTvPicker> onOpenTvPicker;

  const PlayerTopBar({
    super.key,
    required this.controller,
    required this.focusNodes,
    required this.compact,
    required this.onExit,
    required this.onOpenDiagnostics,
    required this.onOpenTvPicker,
  });

  Future<void> _openPhoneAutoTranslateSheet(BuildContext context) async {
    if (controller.isExiting || controller.subtitles.translatedTracks.isEmpty) return;
    controller.pauseControlsAutoHide();
    final selected = await showPlayerPhoneAutoTranslateSheet(
      context,
      translatedTracks: controller.subtitles.translatedTracks,
      selectedTrack: controller.subtitles.selectedTrack,
    );
    if (selected != null && context.mounted && !controller.isExiting) {
      await controller.subtitles.selectTrack(selected);
    }
    if (context.mounted && !controller.isExiting) {
      controller.scheduleControlsAutoHide();
    }
  }

  Widget _buildAudioTrackPillContent(AudioTrackOption track) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.audiotrack, color: Colors.white, size: 14),
        if (track.shortCode.isNotEmpty) ...[
          const SizedBox(width: 4),
          Text(
            track.shortCode,
            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isTv = controller.isTv;
    final showChaptersButton = isTv && controller.session.chapters.isNotEmpty;
    final showAudioTrackPicker = controller.session.showAudioTrackPicker;
    final showSubtitlesPicker =
        controller.subtitles.hasSubtitles &&
        !controller.session.loading &&
        !controller.session.isLive;
    final showSpeedPicker = controller.session.showSpeedPicker;
    final showQualityPicker = controller.session.showQualityPicker;
    final showLoadingCover = controller.showLoadingCover;

    final tvTopNodes = <FocusNode>[
      focusNodes.back,
      focusNodes.logs,
      if (showChaptersButton) focusNodes.chapters,
      if (showAudioTrackPicker) focusNodes.audioTrack,
      if (showSubtitlesPicker) focusNodes.subtitles,
      if (showSpeedPicker) focusNodes.speed,
      if (showQualityPicker) focusNodes.quality,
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
        () => (showLoadingCover ? focusNodes.progress : focusNodes.play).requestFocus();

    final isCustomSpeed = controller.session.playbackSpeed != kDefaultPlaybackSpeed;
    final speedColor = isCustomSpeed ? AppColors.accentSky : Colors.white;
    final speedBorderColor = isCustomSpeed ? AppColors.accentSky : Colors.white24;
    final speedLabel = formatPlaybackSpeed(controller.session.playbackSpeed);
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
            colors: [Colors.black.withValues(alpha: 0.8), Colors.transparent],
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
              Tooltip(
                message: 'Back to videos',
                excludeFromSemantics: true,
                child: Semantics(
                  label: 'Back to videos',
                  button: true,
                  child: TvFocusable(
                    key: const Key('player_back_button'),
                    focusNode: focusNodes.back,
                    onRight: tvFocusRight(focusNodes.back),
                    onDown: tvFocusDown(),
                    style: TvFocusableStyle(
                      borderRadius: BorderRadius.circular(24),
                      focusedBorderColor: Colors.white,
                      padding: const EdgeInsets.all(8),
                    ),
                    onTap: onExit,
                    child: const Icon(Icons.arrow_back, color: Colors.white),
                  ),
                ),
              )
            else
              IconButton(
                key: const Key('player_back_button'),
                onPressed: onExit,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 44, minHeight: 44) : null,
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
                    controller.session.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    controller.session.channel,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey[300], fontSize: 12),
                  ),
                ],
              ),
            ),
            if (isTv)
              Tooltip(
                message: 'Diagnostics & Logs',
                excludeFromSemantics: true,
                child: Semantics(
                  label: 'Diagnostics & Logs',
                  button: true,
                  child: TvFocusable(
                    key: const Key('player_logs_button'),
                    focusNode: focusNodes.logs,
                    onLeft: tvFocusLeft(focusNodes.logs),
                    onRight: tvFocusRight(focusNodes.logs),
                    onDown: tvFocusDown(),
                    style: TvFocusableStyle(
                      borderRadius: BorderRadius.circular(24),
                      focusedBorderColor: Colors.white,
                      padding: const EdgeInsets.all(8),
                    ),
                    onTap: onOpenDiagnostics,
                    child: const Icon(Icons.bug_report_outlined, color: Colors.white),
                  ),
                ),
              )
            else
              IconButton(
                key: const Key('player_logs_button'),
                onPressed: onOpenDiagnostics,
                visualDensity: compact ? VisualDensity.compact : VisualDensity.standard,
                constraints: compact ? const BoxConstraints(minWidth: 44, minHeight: 44) : null,
                padding: compact ? const EdgeInsets.all(6) : const EdgeInsets.all(8),
                icon: const Icon(Icons.bug_report_outlined, color: Colors.white),
                tooltip: 'Diagnostics & Logs',
              ),
            if (showChaptersButton) ...[
              SizedBox(width: compact ? 4 : 6),
              TvFocusable(
                key: const Key('player_chapters_button'),
                focusNode: focusNodes.chapters,
                onLeft: tvFocusLeft(focusNodes.chapters),
                onRight: tvFocusRight(focusNodes.chapters),
                onDown: tvFocusDown(),
                style: _tvTopBarPillStyle(padding: pillPadding, borderColor: Colors.white24),
                onTap: () => onOpenTvPicker(PlayerTvPicker.chapters),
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
                  focusNode: focusNodes.audioTrack,
                  onLeft: tvFocusLeft(focusNodes.audioTrack),
                  onRight: tvFocusRight(focusNodes.audioTrack),
                  onDown: tvFocusDown(),
                  style: _tvTopBarPillStyle(padding: pillPadding, borderColor: Colors.white24),
                  onTap: () => onOpenTvPicker(PlayerTvPicker.audioTrack),
                  child: _buildAudioTrackPillContent(controller.session.selectedAudioTrack!),
                )
              else
                _PhoneTopBarMenu<AudioTrackOption>(
                  buttonKey: const Key('player_audio_track_button'),
                  controller: controller,
                  padding: pillPadding,
                  borderColor: Colors.white24,
                  tooltip: 'Audio track',
                  items: controller.session.audioTracks,
                  labelOf: (t) => t.displayLabel,
                  isActive: (t) => t.formatId == controller.session.selectedAudioTrack?.formatId,
                  onSelected: controller.session.selectAudioTrack,
                  child: _buildAudioTrackPillContent(controller.session.selectedAudioTrack!),
                ),
            ],
            if (showSubtitlesPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              ListenableBuilder(
                listenable: controller.subtitles,
                builder: (context, _) {
                  final activeSub = controller.subtitles.selectedTrack;
                  final subColor = activeSub != null ? AppColors.accentSky : Colors.white;
                  final subBorderColor = activeSub != null ? AppColors.accentSky : Colors.white24;
                  final pillContent = Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        activeSub != null ? Icons.closed_caption : Icons.closed_caption_outlined,
                        color: subColor,
                        size: 15,
                      ),
                      if (activeSub != null) ...[
                        const SizedBox(width: 4),
                        Text(
                          activeSub.shortCode,
                          style: TextStyle(
                            color: subColor,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ],
                  );
                  if (isTv) {
                    return TvFocusable(
                      key: const Key('player_subtitles_button'),
                      focusNode: focusNodes.subtitles,
                      onLeft: tvFocusLeft(focusNodes.subtitles),
                      onRight: tvFocusRight(focusNodes.subtitles),
                      onDown: tvFocusDown(),
                      style: _tvTopBarPillStyle(padding: pillPadding, borderColor: subBorderColor),
                      onTap: () => onOpenTvPicker(PlayerTvPicker.subtitles),
                      child: pillContent,
                    );
                  }
                  final translated = controller.subtitles.translatedTracks;
                  final choices = buildSubtitlePrimaryChoices(
                    primaryTracks: controller.subtitles.primaryTracks,
                    hasTranslatedTracks: translated.isNotEmpty,
                  );
                  return _PhoneTopBarMenu<SubtitlePickerChoice>(
                    buttonKey: const Key('player_subtitles_button'),
                    controller: controller,
                    padding: pillPadding,
                    borderColor: subBorderColor,
                    tooltip: 'Subtitles',
                    items: choices,
                    labelOf: (choice) => switch (choice) {
                      SubtitleOffChoice() => 'Off',
                      SubtitleTrackChoice(:final track) => track.displayLabel,
                      SubtitleOpenTranslateChoice() =>
                        (activeSub != null && activeSub.isTranslated)
                            ? 'Auto-translate… (${activeSub.label})'
                            : 'Auto-translate…',
                    },
                    isActive: (choice) => switch (choice) {
                      SubtitleOffChoice() => activeSub == null,
                      SubtitleTrackChoice(:final track) => activeSub?.id == track.id,
                      SubtitleOpenTranslateChoice() => activeSub?.isTranslated ?? false,
                    },
                    onSelected: (choice) {
                      switch (choice) {
                        case SubtitleOffChoice():
                          unawaited(controller.subtitles.selectTrack(null));
                        case SubtitleTrackChoice(:final track):
                          unawaited(controller.subtitles.selectTrack(track));
                        case SubtitleOpenTranslateChoice():
                          unawaited(_openPhoneAutoTranslateSheet(context));
                      }
                    },
                    child: pillContent,
                  );
                },
              ),
            ],
            if (showSpeedPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (isTv)
                TvFocusable(
                  key: const Key('player_speed_button'),
                  focusNode: focusNodes.speed,
                  onLeft: tvFocusLeft(focusNodes.speed),
                  onRight: tvFocusRight(focusNodes.speed),
                  onDown: tvFocusDown(),
                  style: _tvTopBarPillStyle(padding: pillPadding, borderColor: speedBorderColor),
                  onTap: () => onOpenTvPicker(PlayerTvPicker.speed),
                  child: speedPillContent,
                )
              else
                _PhoneTopBarMenu<double>(
                  buttonKey: const Key('player_speed_button'),
                  controller: controller,
                  padding: pillPadding,
                  borderColor: speedBorderColor,
                  tooltip: 'Playback speed',
                  items: kPlaybackSpeedOptions,
                  labelOf: playbackSpeedMenuLabel,
                  isActive: (speed) => speed == controller.session.playbackSpeed,
                  onSelected: controller.session.selectPlaybackSpeed,
                  child: speedPillContent,
                ),
            ],
            if (showQualityPicker) ...[
              SizedBox(width: compact ? 4 : 6),
              if (isTv)
                TvFocusable(
                  key: const Key('player_quality_button'),
                  focusNode: focusNodes.quality,
                  onLeft: tvFocusLeft(focusNodes.quality),
                  onRight: tvFocusRight(focusNodes.quality),
                  onDown: tvFocusDown(),
                  style: _tvTopBarPillStyle(padding: pillPadding, borderColor: Colors.white24),
                  onTap: () => onOpenTvPicker(PlayerTvPicker.quality),
                  child: Text(
                    '${controller.session.selectedStream!.height}p',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                )
              else
                _PhoneTopBarMenu<VideoStreamOption>(
                  buttonKey: const Key('player_quality_button'),
                  controller: controller,
                  padding: pillPadding,
                  borderColor: Colors.white24,
                  tooltip: 'Video quality',
                  items: controller.session.streams,
                  labelOf: (s) => '${s.height}p',
                  isActive: (s) => s.formatId == controller.session.selectedStream?.formatId,
                  onSelected: controller.session.selectQuality,
                  child: Text(
                    '${controller.session.selectedStream!.height}p',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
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

TvFocusableStyle _tvTopBarPillStyle({required EdgeInsets padding, required Color borderColor}) =>
    TvFocusableStyle(
      borderRadius: BorderRadius.circular(16),
      normalBackgroundColor: Colors.black.withValues(alpha: 0.6),
      normalBorderColor: borderColor,
      focusedBorderColor: Colors.white,
      padding: padding,
    );

class _PhoneTopBarMenu<T> extends StatelessWidget {
  final Key buttonKey;
  final PlayerController controller;
  final EdgeInsets padding;
  final Color borderColor;
  final String? tooltip;
  final List<T> items;
  final String Function(T item) labelOf;
  final bool Function(T item) isActive;
  final ValueChanged<T> onSelected;
  final Widget child;

  const _PhoneTopBarMenu({
    required this.buttonKey,
    required this.controller,
    required this.padding,
    required this.borderColor,
    this.tooltip,
    required this.items,
    required this.labelOf,
    required this.isActive,
    required this.onSelected,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      key: buttonKey,
      tooltip: tooltip,
      color: AppColors.surfaceElevated,
      onOpened: controller.pauseControlsAutoHide,
      onCanceled: controller.scheduleControlsAutoHide,
      onSelected: (value) {
        controller.scheduleControlsAutoHide();
        onSelected(value);
      },
      itemBuilder: (_) => items
          .map(
            (item) => PopupMenuItem<T>(
              value: item,
              child: Text(
                labelOf(item),
                style: TextStyle(
                  color: isActive(item) ? AppColors.brandRed : Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          )
          .toList(),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.6),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderColor),
          ),
          child: Center(widthFactor: 1.0, child: child),
        ),
      ),
    );
  }
}
