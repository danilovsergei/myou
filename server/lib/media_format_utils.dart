export 'package:myou_protocol/myou_protocol.dart' show formatDurationSeconds;

final RegExp _digitsOnlyRegex = RegExp(r'^\d+$');

/// Parses `"M:SS"`, `"MM:SS"`, or `"H:MM:SS"` into integer seconds, rejecting
/// seconds `>= 60` (and minutes `>= 60` when hours are present).
int? parseTimestampSeconds(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final parts = trimmed.split(':');
  if (parts.length != 2 && parts.length != 3) return null;
  if (parts.any((p) => !_digitsOnlyRegex.hasMatch(p))) return null;
  final nums = parts.map(int.tryParse).toList();
  if (nums.any((n) => n == null || n < 0)) return null;
  if (parts.length == 2) {
    final minutes = nums[0]!;
    final seconds = nums[1]!;
    if (seconds >= 60) return null;
    return minutes * 60 + seconds;
  }
  final hours = nums[0]!;
  final minutes = nums[1]!;
  final seconds = nums[2]!;
  if (minutes >= 60 || seconds >= 60) return null;
  return hours * 3600 + minutes * 60 + seconds;
}

/// Picks the widest valid thumbnail URL from [sources], normalizing protocol-relative URLs.
String pickLargestThumbnail(dynamic sources, {String? fallbackVideoId}) {
  var bestUrl = '';
  var bestWidth = -1;
  if (sources is List) {
    for (final item in sources) {
      if (item is! Map) continue;
      final rawUrl = (item['url'] ?? '').toString().trim();
      if (rawUrl.isEmpty) continue;
      final width = (item['width'] as num?)?.toInt() ?? 0;
      if (width >= bestWidth) {
        bestWidth = width;
        bestUrl = rawUrl.startsWith('//') ? 'https:$rawUrl' : rawUrl;
      }
    }
  }
  if (bestUrl.isNotEmpty) return bestUrl;
  if (fallbackVideoId != null && fallbackVideoId.isNotEmpty) {
    return 'https://i.ytimg.com/vi/$fallbackVideoId/hqdefault.jpg';
  }
  return '';
}
