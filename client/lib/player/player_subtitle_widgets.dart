import 'package:flutter/material.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../ui/app_theme.dart';
import '../ui/tv_focusable.dart';
import 'player_controller.dart';
import 'player_dialogs.dart';

sealed class SubtitlePickerChoice {
  const SubtitlePickerChoice();
}

final class SubtitleOffChoice extends SubtitlePickerChoice {
  const SubtitleOffChoice();
}

final class SubtitleTrackChoice extends SubtitlePickerChoice {
  final SubtitleTrackOption track;
  const SubtitleTrackChoice(this.track);
}

final class SubtitleOpenTranslateChoice extends SubtitlePickerChoice {
  const SubtitleOpenTranslateChoice();
}

List<SubtitlePickerChoice> buildSubtitlePrimaryChoices({
  required List<SubtitleTrackOption> primaryTracks,
  required bool hasTranslatedTracks,
}) => [
  const SubtitleOffChoice(),
  for (final track in primaryTracks) SubtitleTrackChoice(track),
  if (hasTranslatedTracks) const SubtitleOpenTranslateChoice(),
];

class PlayerSubtitleOverlay extends StatelessWidget {
  final PlayerController controller;
  final bool compact;
  final bool controlsVisible;
  final bool hidden;

  const PlayerSubtitleOverlay({
    super.key,
    required this.controller,
    required this.compact,
    required this.controlsVisible,
    this.hidden = false,
  });

  @override
  Widget build(BuildContext context) {
    final subtitles = controller.subtitles;
    return ListenableBuilder(
      listenable: subtitles,
      builder: (context, _) {
        if (hidden ||
            !subtitles.isEnabled ||
            controller.showLoadingCover ||
            controller.session.error != null) {
          return const SizedBox.shrink();
        }
        return ValueListenableBuilder<Duration>(
          valueListenable: controller.positionListenable,
          builder: (context, position, _) {
            final text = subtitles.activeTextAt(position);
            if (text.isEmpty) return const SizedBox.shrink();

            final isTv = controller.isTv;
            final bottomInset = compact
                ? (controlsVisible ? 58.0 : 10.0)
                : (controlsVisible ? (isTv ? 96.0 : 88.0) : (isTv ? 32.0 : 24.0));
            final fontSize = isTv ? 22.0 : (compact ? 13.0 : 16.0);

            return Positioned(
              left: compact ? 12 : 36,
              right: compact ? 12 : 36,
              bottom: bottomInset,
              child: IgnorePointer(
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Container(
                    padding: EdgeInsets.symmetric(
                      horizontal: compact ? 8 : 12,
                      vertical: compact ? 3 : 5,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      text,
                      key: const Key('player_subtitle_text'),
                      textAlign: TextAlign.center,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: fontSize,
                        fontWeight: FontWeight.w500,
                        height: 1.25,
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}

Future<SubtitlePickerChoice?> showPlayerTvSubtitlesDialog(
  BuildContext context, {
  required List<SubtitleTrackOption> primaryTracks,
  required List<SubtitleTrackOption> translatedTracks,
  required SubtitleTrackOption? selectedTrack,
}) {
  final isTranslatedActive = selectedTrack?.isTranslated ?? false;
  return showTvOptionDialog<SubtitlePickerChoice>(
    context: context,
    dialogKey: const Key('tv_subtitles_dialog'),
    title: 'Subtitles',
    minWidth: 280,
    maxWidth: 420,
    items: [
      TvOptionItem<SubtitlePickerChoice>(
        value: const SubtitleOffChoice(),
        label: 'Off',
        key: const Key('tv_subtitle_item_off'),
        isActive: selectedTrack == null,
      ),
      for (final track in primaryTracks)
        TvOptionItem<SubtitlePickerChoice>(
          value: SubtitleTrackChoice(track),
          label: track.displayLabel,
          key: Key('tv_subtitle_item_${track.id}'),
          isActive: selectedTrack?.id == track.id,
        ),
      if (translatedTracks.isNotEmpty)
        TvOptionItem<SubtitlePickerChoice>(
          value: const SubtitleOpenTranslateChoice(),
          label: isTranslatedActive
              ? 'Auto-translate… (${selectedTrack!.label})'
              : 'Auto-translate…',
          key: const Key('tv_subtitle_item_translate'),
          isActive: isTranslatedActive,
          autoFocus: isTranslatedActive,
        ),
    ],
  );
}

Future<SubtitleTrackOption?> showPlayerTvAutoTranslateDialog(
  BuildContext context, {
  required List<SubtitleTrackOption> translatedTracks,
  required SubtitleTrackOption? selectedTrack,
}) {
  final activeIndex = selectedTrack == null
      ? -1
      : translatedTracks.indexWhere((t) => t.id == selectedTrack.id);
  final initialFocusIndex = activeIndex >= 0 ? activeIndex : 0;
  return showDialog<SubtitleTrackOption>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: const Key('tv_subtitles_translate_dialog'),
      backgroundColor: AppColors.surfaceElevated,
      title: const Text(
        'Auto-translate',
        style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
      ),
      content: SizedBox(
        width: 340,
        height: MediaQuery.sizeOf(dialogContext).height * 0.65,
        child: ListView.builder(
          itemCount: translatedTracks.length,
          itemBuilder: (context, index) {
            final track = translatedTracks[index];
            final isActive = selectedTrack?.id == track.id;
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: TvFocusable(
                key: Key('tv_subtitle_translate_${track.language}'),
                autoFocus: index == initialFocusIndex,
                style: TvFocusableStyle(
                  borderRadius: BorderRadius.circular(8),
                  normalBackgroundColor: AppColors.surfaceHover,
                  focusedBackgroundColor: AppColors.tvFocusBlue,
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                ),
                onTap: () => Navigator.of(dialogContext).pop(track),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        track.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    if (isActive) const Icon(Icons.check, color: Colors.white, size: 18),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ),
  );
}

Future<SubtitleTrackOption?> showPlayerPhoneAutoTranslateSheet(
  BuildContext context, {
  required List<SubtitleTrackOption> translatedTracks,
  required SubtitleTrackOption? selectedTrack,
}) {
  return showModalBottomSheet<SubtitleTrackOption>(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.surfaceBg,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
    ),
    builder: (sheetContext) =>
        _PhoneAutoTranslateSheet(translatedTracks: translatedTracks, selectedTrack: selectedTrack),
  );
}

class _PhoneAutoTranslateSheet extends StatefulWidget {
  final List<SubtitleTrackOption> translatedTracks;
  final SubtitleTrackOption? selectedTrack;

  const _PhoneAutoTranslateSheet({required this.translatedTracks, required this.selectedTrack});

  @override
  State<_PhoneAutoTranslateSheet> createState() => _PhoneAutoTranslateSheetState();
}

class _PhoneAutoTranslateSheetState extends State<_PhoneAutoTranslateSheet> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final lower = _query.trim().toLowerCase();
    final filtered = lower.isEmpty
        ? widget.translatedTracks
        : widget.translatedTracks
              .where(
                (t) =>
                    t.label.toLowerCase().contains(lower) ||
                    t.language.toLowerCase().contains(lower),
              )
              .toList(growable: false);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SizedBox(
          key: const Key('phone_subtitles_translate_sheet'),
          height:
              (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * 0.65,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 14, 16, 8),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Auto-translate',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: TextField(
                  key: const Key('phone_subtitles_translate_search'),
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: 'Filter languages…',
                    hintStyle: TextStyle(color: Colors.grey[400]),
                    prefixIcon: Icon(Icons.search, color: Colors.grey[400], size: 20),
                    filled: true,
                    fillColor: AppColors.surfaceElevated,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(10),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                  ),
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? Center(
                        child: Text(
                          'No matching languages',
                          style: TextStyle(color: Colors.grey[400]),
                        ),
                      )
                    : ListView.builder(
                        itemCount: filtered.length,
                        itemBuilder: (context, index) {
                          final track = filtered[index];
                          final active = widget.selectedTrack?.id == track.id;
                          return ListTile(
                            title: Text(
                              track.label,
                              style: TextStyle(
                                color: active ? AppColors.accentSky : Colors.white,
                                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                              ),
                            ),
                            trailing: active
                                ? const Icon(Icons.check, color: AppColors.accentSky, size: 18)
                                : null,
                            onTap: () => Navigator.of(context).pop(track),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
