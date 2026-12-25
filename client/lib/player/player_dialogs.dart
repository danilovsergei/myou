import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/video_share_service.dart';
import '../ui/app_theme.dart';
import '../ui/tv_focusable.dart';
import '../ui/video_chapters_widgets.dart';
import 'player_state.dart';

/// Single row specification for [showTvOptionDialog].
class TvOptionItem<T> {
  final T value;
  final String label;
  final String? leadingText;
  final Key? key;
  final bool isActive;
  final bool autoFocus;

  const TvOptionItem({
    required this.value,
    required this.label,
    this.leadingText,
    this.key,
    required this.isActive,
    bool? autoFocus,
  }) : autoFocus = autoFocus ?? isActive;
}

/// Shared D-pad friendly option dialog used by Google TV player pickers
/// (Audio Track, Playback Speed, Chapters, and Quality).
Future<T?> showTvOptionDialog<T>({
  required BuildContext context,
  Key? dialogKey,
  required String title,
  required List<TvOptionItem<T>> items,
  double minWidth = 280,
  double maxWidth = 420,
  double itemVerticalPadding = 11,
  bool highlightActiveBackground = false,
}) {
  final hasExplicitFocus = items.any((it) => it.autoFocus);
  return showDialog<T>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: dialogKey,
      backgroundColor: AppColors.surfaceElevated,
      title: Text(
        title,
        style: const TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
      ),
      content: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: minWidth,
          maxWidth: maxWidth,
          maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.65,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (int i = 0; i < items.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: TvFocusable(
                    key: items[i].key,
                    autoFocus: items[i].autoFocus || (!hasExplicitFocus && i == 0),
                    style: TvFocusableStyle(
                      borderRadius: BorderRadius.circular(8),
                      normalBackgroundColor: (highlightActiveBackground && items[i].isActive)
                          ? AppColors.brandRed.withValues(alpha: 0.2)
                          : AppColors.surfaceHover,
                      focusedBackgroundColor: AppColors.tvFocusBlue,
                      focusedBorderColor: Colors.white,
                      padding: EdgeInsets.symmetric(horizontal: 14, vertical: itemVerticalPadding),
                    ),
                    onTap: () => Navigator.of(dialogContext).pop(items[i].value),
                    child: Row(
                      children: [
                        if (items[i].leadingText != null) ...[
                          Text(
                            items[i].leadingText!,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: Text(
                            items[i].label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (items[i].isActive)
                          const Icon(Icons.check, color: Colors.white, size: 18),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<VideoStreamOption?> showPlayerTvQualityDialog(
  BuildContext context, {
  required List<VideoStreamOption> streams,
  required VideoStreamOption? selectedStream,
}) => showTvOptionDialog<VideoStreamOption>(
  context: context,
  dialogKey: const Key('tv_quality_dialog'),
  title: 'Quality',
  minWidth: 220,
  maxWidth: 340,
  itemVerticalPadding: 10,
  items: streams
      .map(
        (s) => TvOptionItem<VideoStreamOption>(
          value: s,
          label: '${s.height}p',
          key: Key('tv_quality_item_${s.height}p'),
          isActive: s.formatId == selectedStream?.formatId,
        ),
      )
      .toList(),
);

Future<AudioTrackOption?> showPlayerTvAudioTrackDialog(
  BuildContext context, {
  required List<AudioTrackOption> audioTracks,
  required AudioTrackOption? selectedAudioTrack,
}) => showTvOptionDialog<AudioTrackOption>(
  context: context,
  title: 'Audio Track',
  itemVerticalPadding: 12,
  items: audioTracks
      .map(
        (track) => TvOptionItem<AudioTrackOption>(
          value: track,
          label: track.displayLabel,
          isActive: track.formatId == selectedAudioTrack?.formatId,
        ),
      )
      .toList(),
);

Future<double?> showPlayerTvSpeedDialog(BuildContext context, {required double playbackSpeed}) =>
    showTvOptionDialog<double>(
      context: context,
      dialogKey: const Key('tv_playback_speed_dialog'),
      title: 'Playback Speed',
      minWidth: 240,
      maxWidth: 360,
      itemVerticalPadding: 10,
      items: kPlaybackSpeedOptions.map((speed) {
        final formatted = formatPlaybackSpeed(speed);
        return TvOptionItem<double>(
          value: speed,
          label: playbackSpeedMenuLabel(speed),
          key: Key('tv_speed_item_$formatted'),
          isActive: speed == playbackSpeed,
        );
      }).toList(),
    );

Future<VideoChapter?> showPlayerChaptersBottomSheet(
  BuildContext context, {
  required List<VideoChapter> chapters,
  required Duration position,
}) {
  final activeIndex = VideoChapter.activeIndexAt(chapters, position);
  return showModalBottomSheet<VideoChapter>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => ChaptersBottomSheet(
      chapters: chapters,
      activeIndex: activeIndex,
      onSelectChapter: (chapter) => Navigator.of(sheetContext).pop(chapter),
    ),
  );
}

Future<VideoChapter?> showPlayerTvChaptersDialog(
  BuildContext context, {
  required List<VideoChapter> chapters,
  required Duration position,
}) {
  final activeIndex = VideoChapter.activeIndexAt(chapters, position);
  return showTvOptionDialog<VideoChapter>(
    context: context,
    dialogKey: const Key('tv_chapters_dialog'),
    title: 'Chapters (${chapters.length})',
    minWidth: 320,
    maxWidth: 520,
    highlightActiveBackground: true,
    items: [
      for (int i = 0; i < chapters.length; i++)
        TvOptionItem<VideoChapter>(
          value: chapters[i],
          leadingText: formatChapterTimestamp(chapters[i].startSeconds),
          label: chapters[i].title,
          key: Key('tv_chapter_item_$i'),
          isActive: i == activeIndex,
          autoFocus: i == activeIndex || (activeIndex == -1 && i == 0),
        ),
    ],
  );
}

Future<Duration?> showPlayerShareDialog(
  BuildContext context, {
  required String videoId,
  required Duration currentPosition,
}) {
  final plainUrl = buildYouTubeUrl(videoId);
  final timestampUrl = buildYouTubeUrl(videoId, timestamp: currentPosition);
  return showModalBottomSheet<Duration>(
    context: context,
    backgroundColor: AppColors.surfaceBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            key: const Key('share_option_plain'),
            leading: const Icon(Icons.link, color: Colors.white),
            title: const Text('Share link', style: TextStyle(color: Colors.white)),
            subtitle: Text(
              plainUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.grey[400], fontSize: 12),
            ),
            onTap: () => Navigator.of(sheetContext).pop(Duration.zero),
          ),
          ListTile(
            key: const Key('share_option_timestamp'),
            leading: const Icon(Icons.schedule, color: Colors.white),
            title: Text(
              'Share starting at ${formatChapterTimestamp(currentPosition.inSeconds)}',
              style: const TextStyle(color: Colors.white),
            ),
            subtitle: Text(
              timestampUrl,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Colors.grey[400], fontSize: 12),
            ),
            onTap: () => Navigator.of(sheetContext).pop(currentPosition),
          ),
        ],
      ),
    ),
  );
}
