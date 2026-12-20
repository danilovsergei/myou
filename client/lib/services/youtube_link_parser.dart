import '../models/video_models.dart';

class ParsedYouTubeLink {
  final String videoId;
  final String originalUrl;
  final Duration? startAt;

  const ParsedYouTubeLink({
    required this.videoId,
    required this.originalUrl,
    this.startAt,
  });

  RecommendedVideo toPlaceholderVideo() {
    return RecommendedVideo(
      id: videoId,
      title: 'Loading video...',
      channel: 'YouTube',
      thumbnailUrl: 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg',
      durationSeconds: null,
      durationText: '',
    );
  }
}

class YouTubeLinkParser {
  static final RegExp _urlCandidatePattern = RegExp(r'https?://[^\s]+', caseSensitive: false);
  static final RegExp _trailingPunctuationPattern = RegExp(r'''[.,;:!?)\]>}"']+$''');
  static final RegExp _videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final RegExp _pureDigitsPattern = RegExp(r'^\d+$');
  static final RegExp _digitsSecondsPattern = RegExp(r'^(\d+)s$', caseSensitive: false);
  static final RegExp _hmsPattern = RegExp(
    r'^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$',
    caseSensitive: false,
  );
  static final RegExp _fragmentTimePattern = RegExp(
    r'(?:^|&)t=([^&]+)',
    caseSensitive: false,
  );

  static const Set<String> _allowedHosts = {
    'youtube.com',
    'www.youtube.com',
    'm.youtube.com',
    'music.youtube.com',
    'youtu.be',
  };

  static const Set<String> _pathPrefixes = {'shorts', 'live', 'embed', 'v'};

  static ParsedYouTubeLink? parse(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null;

    for (final match in _urlCandidatePattern.allMatches(trimmed)) {
      final cleaned = match.group(0)!.replaceAll(_trailingPunctuationPattern, '');
      final parsed = _parseUrl(cleaned);
      if (parsed != null) return parsed;
    }
    return null;
  }

  static ParsedYouTubeLink? _parseUrl(String rawUrl) {
    final uri = Uri.tryParse(rawUrl);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return null;
    }

    final host = uri.host.toLowerCase();
    if (!_allowedHosts.contains(host)) return null;

    final videoId = _extractVideoId(uri, host);
    if (videoId == null || !_videoIdPattern.hasMatch(videoId)) return null;

    final startAt = _extractStartAt(uri);
    return ParsedYouTubeLink(
      videoId: videoId,
      originalUrl: rawUrl,
      startAt: startAt,
    );
  }

  static String? _extractVideoId(Uri uri, String host) {
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (host == 'youtu.be') {
      return segments.isNotEmpty ? segments.first : null;
    }
    if (uri.path == '/watch' || uri.path == '/watch/') {
      return uri.queryParameters['v'];
    }
    if (segments.length >= 2 && _pathPrefixes.contains(segments.first.toLowerCase())) {
      return segments[1];
    }
    return null;
  }

  static Duration? _extractStartAt(Uri uri) {
    final rawQuery = uri.queryParameters['t'] ?? uri.queryParameters['start'];
    if (rawQuery != null) {
      final parsed = parseTimestamp(rawQuery);
      if (parsed != null) return parsed;
    }
    if (uri.fragment.isNotEmpty) {
      final match = _fragmentTimePattern.firstMatch(uri.fragment);
      if (match != null) {
        return parseTimestamp(match.group(1)!);
      }
    }
    return null;
  }

  static Duration? parseTimestamp(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    int totalSeconds = 0;
    if (_pureDigitsPattern.hasMatch(trimmed)) {
      totalSeconds = int.tryParse(trimmed) ?? 0;
    } else {
      final secMatch = _digitsSecondsPattern.firstMatch(trimmed);
      if (secMatch != null) {
        totalSeconds = int.tryParse(secMatch.group(1)!) ?? 0;
      } else {
        final hmsMatch = _hmsPattern.firstMatch(trimmed);
        if (hmsMatch == null) return null;
        final hours = int.tryParse(hmsMatch.group(1) ?? '') ?? 0;
        final minutes = int.tryParse(hmsMatch.group(2) ?? '') ?? 0;
        final seconds = int.tryParse(hmsMatch.group(3) ?? '') ?? 0;
        totalSeconds = hours * 3600 + minutes * 60 + seconds;
      }
    }

    return totalSeconds > 0 ? Duration(seconds: totalSeconds) : null;
  }
}
