import 'package:flutter/material.dart';

import '../ui/app_theme.dart';
import '../ui/tv_focusable.dart';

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
  return showDialog<T>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      key: dialogKey,
      backgroundColor: AppColors.dialogBg,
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
              for (final item in items)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: TvFocusable(
                    key: item.key,
                    autoFocus: item.autoFocus,
                    borderRadius: BorderRadius.circular(8),
                    normalBackgroundColor: (highlightActiveBackground && item.isActive)
                        ? const Color(0x33FF0033)
                        : AppColors.surfaceOption,
                    focusedBackgroundColor: AppColors.tvFocusBlue,
                    focusedBorderColor: Colors.white,
                    padding: EdgeInsets.symmetric(horizontal: 14, vertical: itemVerticalPadding),
                    onTap: () => Navigator.of(dialogContext).pop(item.value),
                    child: Row(
                      children: [
                        if (item.leadingText != null) ...[
                          Text(
                            item.leadingText!,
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
                            item.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                              fontSize: 15,
                            ),
                          ),
                        ),
                        if (item.isActive) const Icon(Icons.check, color: Colors.white, size: 18),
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
