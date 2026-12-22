import 'package:flutter/material.dart';

import '../models/video_models.dart';

/// Formats a chapter start timestamp as `MM:SS` or `HH:MM:SS`.
String formatChapterTimestamp(int totalSeconds) {
  final safe = totalSeconds < 0 ? 0 : totalSeconds;
  final hours = safe ~/ 3600;
  final minutes = (safe % 3600) ~/ 60;
  final seconds = safe % 60;
  if (hours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
  }
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// Computes normalized interior chapter boundary positions in `(0.0, 1.0)`.
/// Excludes `0:00` and timestamps at or past [totalDuration].
List<double> computeChapterMarkerFractions(
  List<VideoChapter> chapters,
  Duration totalDuration,
) {
  final totalMs = totalDuration.inMilliseconds;
  if (chapters.isEmpty || totalMs <= 0) return const [];
  final fractions = <double>[];
  final seen = <int>{};
  for (final chapter in chapters) {
    final startMs = chapter.startSeconds * 1000;
    if (startMs <= 0 || startMs >= totalMs) continue;
    if (!seen.add(startMs)) continue;
    fractions.add(startMs / totalMs);
  }
  fractions.sort();
  return fractions;
}

/// Slider track shape that overlays crisp chapter dots along the progress track.
class ChapterSliderTrackShape extends RoundedRectSliderTrackShape {
  final List<double> markerFractions;
  final Color markerColor;
  final Color markerBorderColor;

  const ChapterSliderTrackShape({
    this.markerFractions = const [],
    this.markerColor = Colors.white,
    this.markerBorderColor = const Color(0xCC000000),
  });

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isDiscrete = false,
    bool isEnabled = false,
    double additionalActiveTrackHeight = 2,
  }) {
    super.paint(
      context,
      offset,
      parentBox: parentBox,
      sliderTheme: sliderTheme,
      enableAnimation: enableAnimation,
      textDirection: textDirection,
      thumbCenter: thumbCenter,
      secondaryOffset: secondaryOffset,
      isDiscrete: isDiscrete,
      isEnabled: isEnabled,
      additionalActiveTrackHeight: additionalActiveTrackHeight,
    );

    if (markerFractions.isEmpty) return;
    final trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    if (trackRect.width <= 0) return;

    final canvas = context.canvas;
    final borderPaint = Paint()
      ..color = markerBorderColor
      ..style = PaintingStyle.fill;
    final fillPaint = Paint()
      ..color = markerColor
      ..style = PaintingStyle.fill;
    final cy = trackRect.center.dy;
    for (final fraction in markerFractions) {
      if (fraction <= 0.0 || fraction >= 1.0) continue;
      final cx = trackRect.left + trackRect.width * fraction;
      canvas.drawCircle(Offset(cx, cy), 3.3, borderPaint);
      canvas.drawCircle(Offset(cx, cy), 2.1, fillPaint);
    }
  }
}

/// Linear progress bar for Google TV with optional chapter marker dots.
class ChapterProgressBar extends StatelessWidget {
  final double progress;
  final List<double> markerFractions;
  final double minHeight;

  const ChapterProgressBar({
    super.key,
    required this.progress,
    this.markerFractions = const [],
    this.minHeight = 6,
  });

  @override
  Widget build(BuildContext context) {
    final bar = LinearProgressIndicator(
      value: progress.clamp(0.0, 1.0),
      minHeight: minHeight,
      backgroundColor: Colors.white24,
      color: const Color(0xFFFF0033),
    );
    if (markerFractions.isEmpty) return bar;

    return SizedBox(
      height: minHeight + 4,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth;
          return Stack(
            key: const Key('tv_chapter_markers'),
            alignment: Alignment.centerLeft,
            clipBehavior: Clip.none,
            children: [
              bar,
              if (width > 0)
                for (final fraction in markerFractions)
                  if (fraction > 0.0 && fraction < 1.0)
                    Positioned(
                      left: (width * fraction - 3.5).clamp(0.0, (width - 7.0).clamp(0.0, width)),
                      child: Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.black87, width: 1.2),
                        ),
                      ),
                    ),
            ],
          );
        },
      ),
    );
  }
}

/// Shared chapter row used by both the portrait list and the modal bottom sheet.
class _ChapterListRow extends StatelessWidget {
  final Key? rowKey;
  final VideoChapter chapter;
  final bool isActive;
  final VoidCallback onTap;

  const _ChapterListRow({
    this.rowKey,
    required this.chapter,
    required this.isActive,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: isActive ? const Color(0x28FF0033) : const Color(0xFF202029),
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: rowKey,
          borderRadius: BorderRadius.circular(8),
          onTap: onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isActive ? const Color(0x99FF0033) : Colors.transparent,
              ),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: isActive ? const Color(0xFFFF0033) : const Color(0xFF2C2C38),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    formatChapterTimestamp(chapter.startSeconds),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isActive ? Colors.white : Colors.grey[200],
                      fontSize: 13,
                      fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                    ),
                  ),
                ),
                if (isActive) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.play_arrow_rounded, color: Color(0xFFFF335C), size: 18),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Collapsible chapters card displayed above the description in phone portrait mode.
class PortraitChaptersSection extends StatefulWidget {
  final List<VideoChapter> chapters;
  final int activeIndex;
  final ValueChanged<VideoChapter> onSelectChapter;

  const PortraitChaptersSection({
    super.key,
    required this.chapters,
    required this.activeIndex,
    required this.onSelectChapter,
  });

  @override
  State<PortraitChaptersSection> createState() => _PortraitChaptersSectionState();
}

class _PortraitChaptersSectionState extends State<PortraitChaptersSection> {
  static const int _collapsedCount = 6;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final canCollapse = widget.chapters.length > _collapsedCount;
    final visibleCount = (!_expanded && canCollapse) ? _collapsedCount : widget.chapters.length;

    return Container(
      key: const Key('portrait_chapters_section'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF18181F),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.list_rounded, color: Colors.white, size: 18),
              const SizedBox(width: 6),
              const Text(
                'Chapters',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFF2A2A35),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  '${widget.chapters.length}',
                  style: TextStyle(
                    color: Colors.grey[300],
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          for (int i = 0; i < visibleCount; i++)
            _ChapterListRow(
              rowKey: Key('portrait_chapter_item_$i'),
              chapter: widget.chapters[i],
              isActive: i == widget.activeIndex,
              onTap: () => widget.onSelectChapter(widget.chapters[i]),
            ),
          if (canCollapse)
            Align(
              alignment: Alignment.center,
              child: TextButton.icon(
                key: const Key('portrait_chapters_toggle'),
                onPressed: () => setState(() => _expanded = !_expanded),
                icon: Icon(
                  _expanded ? Icons.expand_less_rounded : Icons.expand_more_rounded,
                  size: 18,
                ),
                label: Text(
                  _expanded
                      ? 'Show fewer chapters'
                      : 'Show all ${widget.chapters.length} chapters',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.grey[300],
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Modal bottom sheet showing video chapters for phone landscape/fullscreen seeking.
class ChaptersBottomSheet extends StatelessWidget {
  final List<VideoChapter> chapters;
  final int activeIndex;
  final ValueChanged<VideoChapter> onSelectChapter;

  const ChaptersBottomSheet({
    super.key,
    required this.chapters,
    required this.activeIndex,
    required this.onSelectChapter,
  });

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: ConstrainedBox(
        key: const Key('chapters_bottom_sheet'),
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.list_rounded, color: Colors.white, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Chapters (${chapters.length})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                    tooltip: 'Close',
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: chapters.length,
                  itemBuilder: (context, i) => _ChapterListRow(
                    rowKey: Key('sheet_chapter_item_$i'),
                    chapter: chapters[i],
                    isActive: i == activeIndex,
                    onTap: () => onSelectChapter(chapters[i]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
