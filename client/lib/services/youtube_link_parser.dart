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

class ParsedYouTubeChannelLink {
  final String channelId;
  final String displayName;
  final String originalUrl;

  const ParsedYouTubeChannelLink({
    required this.channelId,
    required this.displayName,
    required this.originalUrl,
  });
}

class ParsedYouTubePlaylistLink {
  final String playlistId;
  final String originalUrl;

  const ParsedYouTubePlaylistLink({
    required this.playlistId,
    required this.originalUrl,
  });
}

class YouTubeLinkParser {
  static final RegExp _urlCandidatePattern = RegExp(r'https?://[^\s]+', caseSensitive: false);
  static final RegExp _trailingPunctuationPattern = RegExp(r'''[.,;:!?)\]>}"']+$''');
  static final RegExp _videoIdPattern = RegExp(r'^[A-Za-z0-9_-]{11}$');
  static final RegExp _channelIdSegmentPattern = RegExp(r'^(?!\.+$)[A-Za-z0-9._-]{2,64}$');
  static final RegExp _playlistIdPattern = RegExp(r'^(?!VL$)[A-Za-z0-9_-]{2,80}$');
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

  static const Set<String> _pathPrefixes = {'shorts', 'live', 'embed', 'v', 'e'};

  static const Set<String> _channelTabSegments = {
    'videos',
    'featured',
    'shorts',
    'streams',
    'live',
    'playlists',
    'community',
    'posts',
    'channels',
    'about',
    'releases',
    'podcasts',
    'store',
    'courses',
  };

  static Iterable<({Uri uri, String host, String cleanedUrl})> _iterYouTubeUris(
    String rawText,
  ) sync* {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return;

    for (final match in _urlCandidatePattern.allMatches(trimmed)) {
      final cleaned = match.group(0)!.replaceAll(_trailingPunctuationPattern, '');
      final uri = Uri.tryParse(cleaned);
      if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
        continue;
      }
      final host = uri.host.toLowerCase();
      if (!_allowedHosts.contains(host)) continue;
      yield (uri: uri, host: host, cleanedUrl: cleaned);
    }
  }

  static ParsedYouTubeLink? parse(String rawText) {
    for (final entry in _iterYouTubeUris(rawText)) {
      final videoId = _extractVideoId(entry.uri, entry.host);
      if (videoId == null || !_videoIdPattern.hasMatch(videoId)) continue;
      return ParsedYouTubeLink(
        videoId: videoId,
        originalUrl: entry.cleanedUrl,
        startAt: _extractStartAt(entry.uri),
      );
    }
    return null;
  }

  static ParsedYouTubeChannelLink? parseChannel(String rawText) {
    for (final entry in _iterYouTubeUris(rawText)) {
      if (entry.host == 'youtu.be') continue;
      final segments = entry.uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segments.isEmpty) continue;

      final first = segments[0];
      final firstLower = first.toLowerCase();

      bool hasValidTab(int tabIndex) {
        if (segments.length == tabIndex) return true;
        if (segments.length == tabIndex + 1) {
          return _channelTabSegments.contains(segments[tabIndex].toLowerCase());
        }
        return false;
      }

      if (first.startsWith('@')) {
        final handle = first.substring(1);
        if (_channelIdSegmentPattern.hasMatch(handle) && hasValidTab(1)) {
          return ParsedYouTubeChannelLink(
            channelId: '@$handle',
            displayName: '@$handle',
            originalUrl: entry.cleanedUrl,
          );
        }
        continue;
      }

      if ((firstLower == 'channel' || firstLower == 'c' || firstLower == 'user') &&
          segments.length >= 2) {
        final identifier = segments[1];
        if (!_channelIdSegmentPattern.hasMatch(identifier) || !hasValidTab(2)) {
          continue;
        }
        final channelId = firstLower == 'channel' ? identifier : '$firstLower:$identifier';
        final displayName = firstLower == 'channel' ? '' : identifier;
        return ParsedYouTubeChannelLink(
          channelId: channelId,
          displayName: displayName,
          originalUrl: entry.cleanedUrl,
        );
      }
    }
    return null;
  }

  static ParsedYouTubePlaylistLink? parsePlaylist(String rawText) {
    for (final entry in _iterYouTubeUris(rawText)) {
      if (entry.host == 'youtu.be') continue;
      if (entry.uri.path != '/playlist' && entry.uri.path != '/playlist/') continue;
      final listId = entry.uri.queryParameters['list']?.trim() ?? '';
      if (!_playlistIdPattern.hasMatch(listId)) continue;
      return ParsedYouTubePlaylistLink(
        playlistId: listId,
        originalUrl: entry.cleanedUrl,
      );
    }
    return null;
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
