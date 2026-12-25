import 'dart:convert';

final RegExp kUcChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{2,62}$');
final RegExp kStrictUcChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
final RegExp kRouteChannelIdRegex = RegExp(r'^(?:@|c:|user:)?(?!\.+$)[A-Za-z0-9._-]{2,64}$');
final RegExp _htmlTitleRegex = RegExp(
  r'<title[^>]*>(.*?)</title>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _whitespaceRunRegex = RegExp(r'\s+');
final RegExp _surroundingQuotesRegex = RegExp(r'''^["']+|["']+$''');
final RegExp _anyWhitespaceRegex = RegExp(r'\s');

const List<String> kShortMonthNames = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// Formats integer seconds as `"M:SS"` or `"H:MM:SS"`.
String formatDurationSeconds(int seconds) {
  final safe = seconds < 0 ? 0 : seconds;
  final h = safe ~/ 3600;
  final m = (safe % 3600) ~/ 60;
  final s = safe % 60;
  if (h > 0) {
    return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
  return '$m:${s.toString().padLeft(2, '0')}';
}

String formatEpochTimestamp(int epochSeconds) {
  if (epochSeconds <= 1000000000) return '';
  final dt = DateTime.fromMillisecondsSinceEpoch(epochSeconds * 1000).toLocal();
  final month = kShortMonthNames[dt.month - 1];
  final hour = dt.hour.toString().padLeft(2, '0');
  final minute = dt.minute.toString().padLeft(2, '0');
  return '$month ${dt.day}, $hour:$minute';
}

String formatHttpError(int statusCode, String body) {
  final trimmed = body.trim();
  if (trimmed.isEmpty) return 'HTTP $statusCode';

  final lower = trimmed.toLowerCase();
  if (lower.startsWith('<!doctype') ||
      lower.startsWith('<html') ||
      lower.contains('<head') ||
      lower.contains('<body')) {
    final match = _htmlTitleRegex.firstMatch(trimmed);
    final title = (match?.group(1) ?? '').replaceAll(_whitespaceRunRegex, ' ').trim();
    if (title.isNotEmpty) {
      final capped = title.length > 80 ? '${title.substring(0, 77)}...' : title;
      return 'HTTP $statusCode ($capped)';
    }
    return 'HTTP $statusCode (HTML error response)';
  }

  final collapsed = trimmed.replaceAll(_whitespaceRunRegex, ' ');
  final capped = collapsed.length > 160 ? '${collapsed.substring(0, 157)}...' : collapsed;
  return 'HTTP $statusCode: $capped';
}

String? parseValidHttpUrl(String raw) {
  final cleaned = raw.trim().replaceAll(_surroundingQuotesRegex, '').trim();
  if (cleaned.isEmpty || _anyWhitespaceRegex.hasMatch(cleaned)) return null;
  final parsed = Uri.tryParse(cleaned);
  if (parsed == null) return null;
  if ((parsed.scheme != 'http' && parsed.scheme != 'https') ||
      parsed.host.isEmpty ||
      parsed.userInfo.isNotEmpty) {
    return null;
  }
  return cleaned;
}

String extractJsonErrorMessage(
  String body, {
  String fallback = 'Request failed',
  bool useRawBodyOnPlainText = true,
}) {
  try {
    final decoded = jsonDecode(body);
    if (decoded is Map && decoded['error'] != null) {
      return decoded['error'].toString();
    }
  } catch (_) {
    // Non-JSON HTTP error body; fall back to raw text or generic message below.
  }
  if (useRawBodyOnPlainText && body.isNotEmpty) {
    return body;
  }
  return fallback;
}
