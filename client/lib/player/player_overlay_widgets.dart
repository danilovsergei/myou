import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/app_settings_service.dart';
import '../ui/app_theme.dart';
import '../ui/resilient_network_image.dart';
import '../ui/tv_focusable.dart';
import '../ui/video_chapters_widgets.dart';
import 'android_playback_pipeline.dart';
import 'player_controller.dart';
import 'player_state.dart';

class PlayerLoadingCover extends StatelessWidget {
  final String thumbnailUrl;

  const PlayerLoadingCover({super.key, required this.thumbnailUrl});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('player_loading_cover'),
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (thumbnailUrl.isNotEmpty)
            ResilientNetworkImage(
              url: thumbnailUrl,
              key: const Key('player_loading_thumbnail'),
              fit: BoxFit.cover,
              gaplessPlayback: true,
              fallbackUrl: youtubeFallbackThumbnailUrl(thumbnailUrl),
              fallbackBuilder: (_) => const SizedBox.shrink(),
            ),
          Container(color: Colors.black.withValues(alpha: 0.45)),
          const Center(child: CircularProgressIndicator(color: AppColors.brandRed)),
        ],
      ),
    );
  }
}

class PlayerDiagnosticsPill extends StatelessWidget {
  final PlayerController controller;
  final AppSettingsService settingsService;
  final bool compact;
  final bool controlsVisible;

  const PlayerDiagnosticsPill({
    super.key,
    required this.controller,
    required this.settingsService,
    required this.compact,
    required this.controlsVisible,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: settingsService,
      builder: (context, _) {
        if (!settingsService.showPlayerDiagnostics || controller.session.error != null) {
          return const SizedBox.shrink();
        }
        final videoHeight = controller.resolvedVideoHeight;
        final badge = AndroidPlaybackPipeline.formatDiagnosticsBadge(
          configuredPipeline: controller.session.effectiveAndroidPipeline,
          hwdecCurrent: controller.diagnostics.hwdec,
          currentVo: controller.diagnostics.vo,
          videoCodec: controller.diagnostics.videoCodec,
          droppedFrames: controller.diagnostics.droppedFrames,
          isAndroid: controller.lifecycleCoordinator.isAndroid,
        );
        final topInset = compact
            ? (controlsVisible ? 52.0 : 8.0)
            : MediaQuery.paddingOf(context).top + (controlsVisible ? 64.0 : 16.0);
        Text diagText(String text, Color color, {FontWeight weight = FontWeight.normal}) => Text(
          text,
          style: TextStyle(color: color, fontWeight: weight, fontSize: 11, fontFamily: 'monospace'),
        );
        final segments = <Widget>[
          if (videoHeight != null && videoHeight > 0)
            diagText('${videoHeight}p', Colors.white, weight: FontWeight.bold),
          diagText(badge.codecLabel, Colors.white70, weight: FontWeight.bold),
          diagText(
            badge.decoderLabel,
            badge.decoderLabel == 'SW' ? AppColors.warningAmber : AppColors.successGreen,
            weight: FontWeight.bold,
          ),
          diagText(badge.voLabel, Colors.grey[300]!),
          diagText(badge.dropsLabel, Colors.grey[400]!),
        ];
        final children = <Widget>[];
        for (var i = 0; i < segments.length; i++) {
          if (i > 0) {
            children.add(const SizedBox(width: 6));
            children.add(Text('•', style: TextStyle(color: Colors.grey[500], fontSize: 11)));
            children.add(const SizedBox(width: 6));
          }
          children.add(segments[i]);
        }
        return Positioned(
          top: topInset,
          left: compact ? 8 : 16,
          right: compact ? 8 : 16,
          child: IgnorePointer(
            child: Align(
              alignment: Alignment.topLeft,
              child: Container(
                key: const Key('player_diagnostics_pill'),
                padding: EdgeInsets.symmetric(
                  horizontal: compact ? 8 : 10,
                  vertical: compact ? 4 : 5,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: Colors.white24),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Row(mainAxisSize: MainAxisSize.min, children: children),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class PlayerCenterPlayButton extends StatelessWidget {
  final bool isTv;
  final bool isPlaying;
  final PlayerFocusNodes focusNodes;
  final VoidCallback onTogglePlayPause;

  const PlayerCenterPlayButton({
    super.key,
    required this.isTv,
    required this.isPlaying,
    required this.focusNodes,
    required this.onTogglePlayPause,
  });

  @override
  Widget build(BuildContext context) {
    final icon = Icon(
      isPlaying ? Icons.pause : Icons.play_arrow,
      color: Colors.white,
      size: isTv ? 46 : 38,
    );

    if (isTv) {
      return Center(
        child: TvFocusable(
          key: const Key('player_play_pause_button'),
          focusNode: focusNodes.play,
          autoFocus: true,
          onUp: () => focusNodes.logs.requestFocus(),
          onDown: () => focusNodes.progress.requestFocus(),
          style: TvFocusableStyle(
            borderRadius: BorderRadius.circular(100),
            normalBackgroundColor: Colors.black.withValues(alpha: 0.65),
            normalBorderColor: Colors.white24,
            focusedBackgroundColor: AppColors.tvFocusBlue,
            focusedBorderColor: Colors.white,
            focusedBorderWidth: 3.0,
            scaleFactor: 1.12,
            padding: const EdgeInsets.all(18),
          ),
          onTap: onTogglePlayPause,
          child: icon,
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.black.withValues(alpha: 0.6),
        shape: const CircleBorder(),
        child: IconButton(
          key: const Key('player_play_pause_button'),
          onPressed: onTogglePlayPause,
          padding: const EdgeInsets.all(16),
          icon: icon,
        ),
      ),
    );
  }
}

class PlayerBottomProgressBar extends StatelessWidget {
  final PlayerController controller;
  final PlayerFocusNodes focusNodes;
  final bool compact;
  final bool showRelatedCarousel;
  final VoidCallback onOpenRelatedCarousel;
  final VoidCallback onOpenChaptersSheet;

  const PlayerBottomProgressBar({
    super.key,
    required this.controller,
    required this.focusNodes,
    required this.compact,
    required this.showRelatedCarousel,
    required this.onOpenRelatedCarousel,
    required this.onOpenChaptersSheet,
  });

  @override
  Widget build(BuildContext context) {
    final isTv = controller.isTv;
    final chapters = controller.session.chapters;
    final hasRelatedVideos = controller.engagement.relatedVideos.isNotEmpty;
    final canSeek = controller.session.canSeek;
    final showLoadingCover = controller.showLoadingCover;
    final showUpNextButton = !compact && hasRelatedVideos && !showRelatedCarousel;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: ListenableBuilder(
        listenable: Listenable.merge([
          controller.positionListenable,
          controller.seek.dragSeekListenable,
        ]),
        builder: (context, _) {
          final rawPos =
              controller.seek.dragSeekListenable.value ??
              controller.seek.tvPendingSeek ??
              controller.positionListenable.value;
          final totalMs = controller.session.duration.inMilliseconds > 0
              ? controller.session.duration.inMilliseconds
              : 1;
          final effectivePos = Duration(milliseconds: rawPos.inMilliseconds.clamp(0, totalMs));
          final progress = (effectivePos.inMilliseconds / totalMs).clamp(0.0, 1.0);
          final activeChapterIndex = VideoChapter.activeIndexAt(chapters, effectivePos);
          final activeChapter = activeChapterIndex >= 0 ? chapters[activeChapterIndex] : null;
          final chapterMarkerFractions = computeChapterMarkerFractions(
            chapters,
            Duration(milliseconds: totalMs),
          );

          return Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.bottomCenter,
                end: Alignment.topCenter,
                colors: [Colors.black.withValues(alpha: 0.88), Colors.transparent],
              ),
            ),
            padding: EdgeInsets.fromLTRB(
              isTv ? 32 : 12,
              compact ? 8 : 16,
              isTv ? 32 : 12,
              compact ? 6 : MediaQuery.paddingOf(context).bottom + (isTv ? 24 : 12),
            ),
            child: isTv
                ? TvFocusable(
                    key: const Key('tv_progress_bar_focusable'),
                    focusNode: focusNodes.progress,
                    onUp: () =>
                        (showLoadingCover ? focusNodes.logs : focusNodes.play).requestFocus(),
                    onDown: hasRelatedVideos ? onOpenRelatedCarousel : null,
                    onLeft: () => controller.seek.tvSeekBy(-10),
                    onRight: () => controller.seek.tvSeekBy(10),
                    onTap: controller.togglePlayPause,
                    style: TvFocusableStyle(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      normalBackgroundColor: Colors.black.withValues(alpha: 0.45),
                      normalBorderColor: Colors.white12,
                      focusedBackgroundColor: Colors.black.withValues(alpha: 0.85),
                      focusedBorderColor: AppColors.tvFocusBlue,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (activeChapter != null) ...[
                          Text(
                            '${formatChapterTimestamp(activeChapter.startSeconds)} • ${activeChapter.title}',
                            key: const Key('tv_active_chapter_label'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                        ],
                        ChapterProgressBar(
                          progress: progress,
                          markerFractions: chapterMarkerFractions,
                        ),
                        const SizedBox(height: 8),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              formatChapterTimestamp(effectivePos.inSeconds),
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                            ),
                            Text(
                              formatChapterTimestamp(controller.session.duration.inSeconds),
                              style: TextStyle(color: Colors.grey[300], fontSize: 13),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (chapters.isNotEmpty || showUpNextButton)
                        Padding(
                          padding: EdgeInsets.only(bottom: compact ? 2 : 4),
                          child: Row(
                            children: [
                              if (chapters.isNotEmpty)
                                Expanded(
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: Material(
                                      color: Colors.black.withValues(alpha: 0.65),
                                      borderRadius: BorderRadius.circular(14),
                                      child: InkWell(
                                        key: const Key('player_chapter_chip'),
                                        borderRadius: BorderRadius.circular(14),
                                        onTap: canSeek ? onOpenChaptersSheet : null,
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(minHeight: 44),
                                          child: Padding(
                                            padding: EdgeInsets.symmetric(
                                              horizontal: compact ? 8 : 10,
                                              vertical: compact ? 3 : 4,
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                const Icon(
                                                  Icons.list_rounded,
                                                  color: Colors.white70,
                                                  size: 14,
                                                ),
                                                const SizedBox(width: 4),
                                                Flexible(
                                                  child: Text(
                                                    activeChapter?.title ??
                                                        'Chapters (${chapters.length})',
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      color: Colors.white,
                                                      fontSize: compact ? 11 : 12,
                                                      fontWeight: FontWeight.w600,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 2),
                                                const Icon(
                                                  Icons.chevron_right_rounded,
                                                  color: Colors.white70,
                                                  size: 15,
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                )
                              else
                                const Spacer(),
                              if (chapters.isNotEmpty && showUpNextButton) const SizedBox(width: 8),
                              if (showUpNextButton)
                                TextButton.icon(
                                  key: const Key('fullscreen_up_next_button'),
                                  onPressed: onOpenRelatedCarousel,
                                  style: TextButton.styleFrom(
                                    backgroundColor: Colors.black.withValues(alpha: 0.65),
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    minimumSize: const Size(44, 44),
                                  ),
                                  icon: const Icon(Icons.keyboard_arrow_up_rounded, size: 18),
                                  label: const Text('Up next', style: TextStyle(fontSize: 12)),
                                ),
                            ],
                          ),
                        ),
                      Row(
                        children: [
                          Text(
                            formatChapterTimestamp(effectivePos.inSeconds),
                            style: const TextStyle(color: Colors.white, fontSize: 12),
                          ),
                          Expanded(
                            child: SliderTheme(
                              data: SliderTheme.of(context).copyWith(
                                activeTrackColor: AppColors.brandRed,
                                inactiveTrackColor: Colors.white24,
                                thumbColor: AppColors.brandRed,
                                thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
                                trackShape: ChapterSliderTrackShape(
                                  markerFractions: chapterMarkerFractions,
                                ),
                                trackHeight: 3,
                              ),
                              child: Slider(
                                value: effectivePos.inMilliseconds.toDouble().clamp(
                                  0,
                                  totalMs.toDouble(),
                                ),
                                min: 0,
                                max: totalMs.toDouble(),
                                onChangeStart: canSeek
                                    ? (v) => controller.seek.beginDragSeek(
                                        Duration(milliseconds: v.round()),
                                      )
                                    : null,
                                onChanged: canSeek
                                    ? (v) => controller.seek.updateDragSeek(
                                        Duration(milliseconds: v.round()),
                                      )
                                    : null,
                                onChangeEnd: canSeek
                                    ? (v) => controller.seek.commitDragSeek(
                                        Duration(milliseconds: v.round()),
                                      )
                                    : null,
                              ),
                            ),
                          ),
                          Text(
                            formatChapterTimestamp(controller.session.duration.inSeconds),
                            style: TextStyle(color: Colors.grey[300], fontSize: 12),
                          ),
                        ],
                      ),
                    ],
                  ),
          );
        },
      ),
    );
  }
}

class PlayerErrorOverlay extends StatelessWidget {
  final bool isTv;
  final bool compact;
  final String error;
  final VoidCallback onExit;
  final VoidCallback onOpenDiagnostics;
  final VoidCallback onRetry;

  const PlayerErrorOverlay({
    super.key,
    required this.isTv,
    required this.compact,
    required this.error,
    required this.onExit,
    required this.onOpenDiagnostics,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      padding: EdgeInsets.all(compact ? 12 : 24),
      child: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.error_outline, color: AppColors.errorRed, size: compact ? 32 : 44),
                SizedBox(height: compact ? 8 : 12),
                Text(
                  error,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, fontSize: compact ? 12 : 14),
                ),
                SizedBox(height: compact ? 12 : 20),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: isTv
                      ? [
                          TvFocusable(
                            key: const Key('player_error_back_button'),
                            style: TvFocusableStyle(
                              borderRadius: BorderRadius.circular(20),
                              normalBackgroundColor: AppColors.surfaceElevated,
                              normalBorderColor: Colors.white24,
                              focusedBackgroundColor: AppColors.tvFocusBlue,
                              focusedBorderColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            ),
                            onTap: onExit,
                            child: const Text(
                              'Back',
                              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                            ),
                          ),
                          TvFocusable(
                            key: const Key('player_error_logs_button'),
                            style: TvFocusableStyle(
                              borderRadius: BorderRadius.circular(20),
                              normalBackgroundColor: AppColors.surfaceElevated,
                              normalBorderColor: Colors.white24,
                              focusedBackgroundColor: AppColors.tvFocusBlue,
                              focusedBorderColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            ),
                            onTap: onOpenDiagnostics,
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.bug_report_outlined, color: Colors.white, size: 18),
                                SizedBox(width: 6),
                                Text(
                                  'Logs',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          TvFocusable(
                            key: const Key('player_error_retry_button'),
                            autoFocus: true,
                            style: TvFocusableStyle(
                              borderRadius: BorderRadius.circular(20),
                              normalBackgroundColor: AppColors.brandRed,
                              focusedBackgroundColor: AppColors.brandRed,
                              focusedBorderColor: Colors.white,
                              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                            ),
                            onTap: onRetry,
                            child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.refresh, color: Colors.white, size: 18),
                                SizedBox(width: 6),
                                Text(
                                  'Retry',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ]
                      : [
                          OutlinedButton(onPressed: onExit, child: const Text('Back')),
                          OutlinedButton.icon(
                            onPressed: onOpenDiagnostics,
                            icon: const Icon(Icons.bug_report_outlined, size: 18),
                            label: const Text('Logs'),
                          ),
                          ElevatedButton.icon(
                            onPressed: onRetry,
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.brandRed,
                              foregroundColor: Colors.white,
                            ),
                            icon: const Icon(Icons.refresh),
                            label: const Text('Retry'),
                          ),
                        ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
