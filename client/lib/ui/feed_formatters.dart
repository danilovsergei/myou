import 'package:myou_protocol/myou_protocol.dart';

/// Computes the new channel list and ordered pinned IDs after a drag-and-drop reorder.
/// Dragging an unpinned channel into the pinned top zone pins it; dragging a pinned
/// channel below the pinned zone unpins it.
({List<WatchedChannelSummary> channels, List<String> pinnedIds}) computeReorderedPinnedChannels(
  List<WatchedChannelSummary> current,
  int oldIndex,
  int newIndex,
) {
  if (current.isEmpty || oldIndex < 0 || oldIndex >= current.length) {
    return (
      channels: current,
      pinnedIds: current.where((c) => c.isPinned).map((c) => c.stableKey).toList(),
    );
  }
  var targetIndex = newIndex;
  if (targetIndex > oldIndex) {
    targetIndex -= 1;
  }
  targetIndex = targetIndex.clamp(0, current.length - 1);
  if (targetIndex == oldIndex) {
    return (
      channels: current,
      pinnedIds: current.where((c) => c.isPinned).map((c) => c.stableKey).toList(),
    );
  }

  final list = List<WatchedChannelSummary>.from(current);
  final moved = list.removeAt(oldIndex);
  final remainingPinnedCount = list.where((c) => c.isPinned).length;
  if (moved.isPinned) {
    final staysPinned = targetIndex <= remainingPinnedCount;
    list.insert(targetIndex, moved.copyWith(isPinned: staysPinned));
  } else if (targetIndex < oldIndex) {
    // Intentional UX: dragging an unpinned channel upward anywhere promotes and pins it.
    final insertIndex = targetIndex.clamp(0, remainingPinnedCount);
    list.insert(insertIndex, moved.copyWith(isPinned: true));
  } else {
    return (
      channels: current,
      pinnedIds: current.where((c) => c.isPinned).map((c) => c.stableKey).toList(),
    );
  }

  final pinnedIds = list.where((c) => c.isPinned).map((c) => c.stableKey).toList();
  return (channels: list, pinnedIds: pinnedIds);
}

(int year, int month, int day)? _parseYyyymmdd(String rawYyyymmdd) {
  final s = rawYyyymmdd.trim();
  if (!RegExp(r'^\d{8}$').hasMatch(s)) return null;
  final year = int.tryParse(s.substring(0, 4));
  final month = int.tryParse(s.substring(4, 6));
  final day = int.tryParse(s.substring(6, 8));
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  final dt = DateTime.utc(year, month, day);
  if (dt.year != year || dt.month != month || dt.day != day) return null;
  return (year, month, day);
}

/// Formats a yt-dlp `YYYYMMDD` upload date as e.g. `Oct 25, 2009`, or `''` if invalid.
String formatUploadDate(String rawYyyymmdd) {
  final parts = _parseYyyymmdd(rawYyyymmdd);
  if (parts == null) return '';
  final (year, month, day) = parts;
  return '${kShortMonthNames[month - 1]} $day, $year';
}

final RegExp _relativeAgoRegex = RegExp(r'\bago\b', caseSensitive: false);

/// Formats a video upload time relative to [now] in YouTube style (e.g. `2 days ago`).
/// Prefers [uploadTimestamp] (Unix seconds), then [uploadDate] (`YYYYMMDD`),
/// and passes through pre-formatted relative strings from Innertube (e.g. `11 hours ago`).
String formatRelativeUploadTime({int? uploadTimestamp, String uploadDate = '', DateTime? now}) {
  DateTime? uploadedAt;
  if (uploadTimestamp != null && uploadTimestamp > 0) {
    uploadedAt = DateTime.fromMillisecondsSinceEpoch(uploadTimestamp * 1000, isUtc: true);
  } else {
    final parts = _parseYyyymmdd(uploadDate);
    if (parts != null) {
      final (year, month, day) = parts;
      uploadedAt = DateTime.utc(year, month, day);
    } else {
      final trimmed = uploadDate.trim();
      if (trimmed.isNotEmpty && _relativeAgoRegex.hasMatch(trimmed)) {
        return trimmed;
      }
    }
  }
  if (uploadedAt == null) return '';

  final reference = (now ?? DateTime.now()).toUtc();
  final rawDiff = reference.difference(uploadedAt);
  final diff = rawDiff.isNegative ? Duration.zero : rawDiff;

  if (diff.inMinutes < 1) return 'Just now';
  if (diff.inHours < 1) {
    final mins = diff.inMinutes;
    return mins == 1 ? '1 minute ago' : '$mins minutes ago';
  }
  if (diff.inDays < 1) {
    final hours = diff.inHours;
    return hours == 1 ? '1 hour ago' : '$hours hours ago';
  }
  if (diff.inDays < 30) {
    final days = diff.inDays;
    return days == 1 ? '1 day ago' : '$days days ago';
  }
  if (diff.inDays < 365) {
    final months = (diff.inDays ~/ 30).clamp(1, 11);
    return months == 1 ? '1 month ago' : '$months months ago';
  }
  final years = diff.inDays ~/ 365;
  return years == 1 ? '1 year ago' : '$years years ago';
}
