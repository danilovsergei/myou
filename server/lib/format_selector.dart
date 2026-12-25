import 'dart:convert';

import 'package:myou_protocol/myou_protocol.dart';

import 'audio_track_selector.dart';
import 'media_format_utils.dart';
import 'subtitle_service.dart';

/// Selects optimal video/audio formats and parses recommendation NDJSON from yt-dlp.
class FormatSelector {
  static const List<String> _codecPriority = ['avc1', 'h264', 'vp9', 'vp09', 'av01'];

  static int _codecRank(String vcodec) {
    final lower = vcodec.toLowerCase();
    for (int i = 0; i < _codecPriority.length; i++) {
      if (lower.startsWith(_codecPriority[i])) return i;
    }
    return _codecPriority.length;
  }

  static ResolvedStreamData selectStreams({
    required String videoId,
    required Map<String, dynamic> manifest,
    required String baseUrl,
  }) {
    final rawFormats =
        manifest['formats'] is List ? manifest['formats'] as List<dynamic> : const [];
    final formats = rawFormats.whereType<Map<String, dynamic>>().toList();
    final isLive = manifest['is_live'] == true || manifest['live_status'] == 'is_live';
    final durationSeconds =
        manifest['duration'] is num ? (manifest['duration'] as num).toInt() : null;
    final title = (manifest['title'] ?? '').toString().trim();
    final rawChannel = (manifest['channel'] ?? manifest['uploader'] ?? '').toString().trim();
    final channelId = (manifest['channel_id'] ?? manifest['uploader_id'] ?? '').toString().trim();
    final description = (manifest['description'] ?? '').toString().trimRight();
    final uploadDate = (manifest['upload_date'] ?? '').toString().trim();

    final videoFormats = formats.where((f) {
      final fId = (f['format_id'] ?? '').toString();
      final rawHeight = f['height'];
      final height = rawHeight is num ? rawHeight.toInt() : 0;
      final url = (f['url'] ?? '').toString();
      final vcodec = (f['vcodec'] ?? 'none').toString();
      return height > 0 && url.isNotEmpty && !fId.startsWith('sb') && vcodec != 'none';
    }).toList();

    final Map<int, Map<String, dynamic>> bestByHeight = {};
    for (final f in videoFormats) {
      final height = (f['height'] as num).toInt();
      final current = bestByHeight[height];
      if (current == null) {
        bestByHeight[height] = f;
        continue;
      }

      final fHls = AudioTrackSelector.isHlsFormat(f);
      final cHls = AudioTrackSelector.isHlsFormat(current);
      if (isLive) {
        if (fHls && !cHls) {
          bestByHeight[height] = f;
          continue;
        }
        if (!fHls && cHls) continue;
      } else {
        // For VOD, prefer direct HTTP(S) over HLS so Range seeking works instantaneously.
        if (!fHls && cHls) {
          bestByHeight[height] = f;
          continue;
        }
        if (fHls && !cHls) continue;
      }

      final fCodecRank = _codecRank((f['vcodec'] ?? '').toString());
      final cCodecRank = _codecRank((current['vcodec'] ?? '').toString());
      if (fCodecRank < cCodecRank) {
        bestByHeight[height] = f;
      }
    }

    final sortedHeights = bestByHeight.keys.toList()..sort((a, b) => b.compareTo(a));
    final videoStreams = <VideoStreamOption>[];
    bool anyVideoLacksAudio = false;
    for (final height in sortedHeights) {
      final f = bestByHeight[height]!;
      final fId = (f['format_id'] ?? '').toString();
      final acodec = (f['acodec'] ?? 'none').toString();
      final hasAudio = acodec != 'none' && acodec.isNotEmpty;
      if (!hasAudio) anyVideoLacksAudio = true;
      final encodedId = Uri.encodeComponent(fId);
      final url = AudioTrackSelector.isHlsFormat(f)
          ? '$baseUrl/hls/$videoId/$encodedId.m3u8'
          : '$baseUrl/stream/$videoId?itag=$encodedId';
      videoStreams.add(
        VideoStreamOption(
          height: height,
          formatId: fId,
          url: url,
          hasAudio: hasAudio,
        ),
      );
    }

    final topFormat = sortedHeights.isNotEmpty ? bestByHeight[sortedHeights.first] : null;
    final topIsHls = topFormat != null && AudioTrackSelector.isHlsFormat(topFormat);
    final manifestLanguage = (manifest['language'] ?? '').toString().trim();

    String audioUrl = '';
    List<AudioTrackOption> audioTracks = const [];
    if (anyVideoLacksAudio) {
      audioTracks = AudioTrackSelector.selectAudioTracks(
        formats,
        videoId: videoId,
        baseUrl: baseUrl,
        preferHls: topIsHls,
        manifestLanguage: manifestLanguage,
      );
      if (audioTracks.isNotEmpty) {
        audioUrl = audioTracks.first.url;
      }
    }

    final chapters = extractChapters(
      manifest: manifest,
      description: description,
      durationSeconds: durationSeconds,
      isLive: isLive,
    );
    final subtitleTracks = SubtitleService.extractSubtitleTracks(
      videoId: videoId,
      manifest: manifest,
      baseUrl: baseUrl,
    );

    return ResolvedStreamData(
      youtubeId: videoId,
      isLive: isLive,
      durationSeconds: durationSeconds,
      title: title,
      channel: rawChannel,
      channelId: channelId,
      description: description,
      uploadDate: uploadDate,
      videoStreams: videoStreams,
      audioUrl: audioUrl,
      audioTracks: audioTracks,
      subtitleTracks: subtitleTracks,
      chapters: chapters,
    );
  }

  static final RegExp _leadingChapterRe = RegExp(
    r'^(?:[-*•]\s*)?(?:(?:\[\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*\]|\(\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*\))\s*(?:[-–—:|]\s*)?|(\d{1,2}:\d{2}(?::\d{2})?)(?:\s*[-–—:|]\s*|\s+))(.+)$',
  );
  static final RegExp _trailingChapterRe = RegExp(
    r'^(.+?)\s+(?:[-–—:|]\s*)?(?:\[\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*\]|\(\s*(\d{1,2}:\d{2}(?::\d{2})?)\s*\)|(\d{1,2}:\d{2}(?::\d{2})?))$',
  );
  static final RegExp _trailingSeparatorRe = RegExp(r'\s*[-–—:|]\s*$');

  static List<VideoChapter> _normalizeChapters(
    List<({int startSeconds, int? endSeconds, String title})> raw, {
    int? durationSeconds,
  }) {
    final hasDuration = durationSeconds != null && durationSeconds > 0;
    final filtered = raw.where((c) {
      if (c.title.isEmpty || c.startSeconds < 0) return false;
      if (hasDuration && c.startSeconds >= durationSeconds) return false;
      return true;
    }).toList()
      ..sort((a, b) => a.startSeconds.compareTo(b.startSeconds));

    final deduped = <({int startSeconds, int? endSeconds, String title})>[];
    final seenStarts = <int>{};
    for (final item in filtered) {
      if (seenStarts.add(item.startSeconds)) {
        deduped.add(item);
      }
    }

    final result = <VideoChapter>[];
    for (int i = 0; i < deduped.length; i++) {
      final item = deduped[i];
      final nextStart = i + 1 < deduped.length ? deduped[i + 1].startSeconds : null;
      int? upperBound = nextStart;
      if (hasDuration && (upperBound == null || durationSeconds < upperBound)) {
        upperBound = durationSeconds;
      }

      int? endSec = item.endSeconds;
      if (endSec == null || endSec <= item.startSeconds) {
        endSec = upperBound;
      } else if (upperBound != null && endSec > upperBound) {
        endSec = upperBound;
      }
      if (endSec != null && endSec <= item.startSeconds) {
        endSec = null;
      }

      result.add(
        VideoChapter(
          title: item.title,
          startSeconds: item.startSeconds,
          endSeconds: endSec,
        ),
      );
    }
    return result;
  }

  static List<VideoChapter> extractChapters({
    required Map<String, dynamic> manifest,
    required String description,
    int? durationSeconds,
    required bool isLive,
  }) {
    if (isLive) return const [];

    final rawChapters = manifest['chapters'];
    if (rawChapters is List && rawChapters.isNotEmpty) {
      final parsed = <({int startSeconds, int? endSeconds, String title})>[];
      for (final entry in rawChapters) {
        if (entry is! Map) continue;
        final rawStart = entry['start_time'];
        if (rawStart is! num || rawStart.isNaN || rawStart.isInfinite) continue;
        final startSeconds = rawStart.toInt();
        final rawEnd = entry['end_time'];
        final endSeconds =
            (rawEnd is num && !rawEnd.isNaN && !rawEnd.isInfinite) ? rawEnd.toInt() : null;
        final title = (entry['title'] ?? '').toString().trim();
        parsed.add((startSeconds: startSeconds, endSeconds: endSeconds, title: title));
      }
      final normalized = _normalizeChapters(parsed, durationSeconds: durationSeconds);
      if (normalized.isNotEmpty) return normalized;
    }

    return parseChaptersFromDescription(description, durationSeconds: durationSeconds);
  }

  static List<VideoChapter> parseChaptersFromDescription(
    String description, {
    int? durationSeconds,
  }) {
    if (description.trim().isEmpty) return const [];
    final parsed = <({int startSeconds, int? endSeconds, String title})>[];
    for (final rawLine in const LineSplitter().convert(description)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;

      String? timestamp;
      String? title;
      final leading = _leadingChapterRe.firstMatch(line);
      if (leading != null) {
        timestamp = leading.group(1) ?? leading.group(2) ?? leading.group(3);
        title = leading.group(4)?.trim();
      } else {
        final trailing = _trailingChapterRe.firstMatch(line);
        if (trailing != null) {
          timestamp = trailing.group(2) ?? trailing.group(3) ?? trailing.group(4);
          title = trailing.group(1)?.replaceAll(_trailingSeparatorRe, '').trim();
        }
      }
      if (timestamp == null || title == null || title.isEmpty) continue;
      final startSeconds = parseTimestampSeconds(timestamp);
      if (startSeconds == null) continue;
      parsed.add((startSeconds: startSeconds, endSeconds: null, title: title));
    }

    final normalized = _normalizeChapters(parsed, durationSeconds: durationSeconds);
    return normalized.length >= 2 ? normalized : const [];
  }

  static List<RecommendedVideo> parseRecommendationsNdjson(String ndjson) {
    final videos = <RecommendedVideo>[];
    final seenIds = <String>{};

    for (final rawLine in const LineSplitter().convert(ndjson)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      dynamic decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;
      final parsed = _parseVideoEntry(decoded, seenIds: seenIds);
      if (parsed != null) videos.add(parsed);
    }

    return videos;
  }

  /// Parses `yt-dlp --flat-playlist` search NDJSON into clickable channels and
  /// playable videos (while skipping playlists and feed tabs).
  static SearchResults parseSearchNdjson(String ndjson) {
    final channels = <SearchChannel>[];
    final videos = <RecommendedVideo>[];
    final seenChannelIds = <String>{};
    final seenHandles = <String>{};
    final seenVideoIds = <String>{};

    for (final rawLine in const LineSplitter().convert(ndjson)) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      dynamic decoded;
      try {
        decoded = jsonDecode(line);
      } catch (_) {
        continue;
      }
      if (decoded is! Map<String, dynamic>) continue;

      final channel = _parseSearchChannelEntry(
        decoded,
        seenChannelIds: seenChannelIds,
        seenHandles: seenHandles,
      );
      if (channel != null) {
        channels.add(channel);
        continue;
      }

      final video = _parseVideoEntry(decoded, seenIds: seenVideoIds);
      if (video != null) {
        videos.add(video);
      }
    }

    return SearchResults(channels: channels, videos: videos);
  }

  static bool _isValidRouteChannelId(String candidate) =>
      candidate.isNotEmpty && kRouteChannelIdRegex.hasMatch(candidate);

  static SearchChannel? _parseSearchChannelEntry(
    Map<String, dynamic> decoded, {
    required Set<String> seenChannelIds,
    required Set<String> seenHandles,
  }) {
    final type = (decoded['_type'] ?? '').toString().trim().toLowerCase();
    final ieKey = (decoded['ie_key'] ?? '').toString().trim().toLowerCase();
    if (type == 'playlist' || type == 'multi_video' || ieKey.contains('playlist')) {
      return null;
    }

    final url = (decoded['url'] ?? '').toString().trim();
    final lowerUrl = url.toLowerCase();
    if (lowerUrl.contains('youtube.com/playlist') || lowerUrl.contains('youtube.com/feed/')) {
      return null;
    }

    final rawId = (decoded['id'] ?? '').toString().trim();
    final rawChannelId = (decoded['channel_id'] ?? '').toString().trim();
    final rawUploaderId = (decoded['uploader_id'] ?? '').toString().trim();
    final rawChannelUrl = (decoded['channel_url'] ?? '').toString().trim();

    final parsedUrl = Uri.tryParse(url);
    final urlHost = parsedUrl?.host.toLowerCase() ?? '';
    final isYouTubeHost = urlHost == 'youtube.com' || urlHost.endsWith('.youtube.com');
    final lowerPath = parsedUrl?.path.toLowerCase() ?? '';
    final isChannelUrl = isYouTubeHost &&
        (lowerPath.startsWith('/channel/') ||
            lowerPath.startsWith('/@') ||
            lowerPath.startsWith('/c/') ||
            lowerPath.startsWith('/user/'));
    final isChannelId = _channelIdRegex.hasMatch(rawId);
    final isChannelTab = ieKey == 'youtubetab' &&
        (rawChannelId.isNotEmpty || rawUploaderId.startsWith('@') || isChannelUrl);
    if (!isChannelUrl && !isChannelId && !isChannelTab) {
      return null;
    }

    String channelId = '';
    for (final candidate in [
      rawChannelId,
      rawId,
      rawUploaderId.startsWith('@') ? rawUploaderId : '',
      _extractChannelIdFromUrl(rawChannelUrl) ?? '',
      _extractChannelIdFromUrl(url) ?? '',
    ]) {
      if (_isValidRouteChannelId(candidate) &&
          (_channelIdRegex.hasMatch(candidate) ||
              candidate.startsWith('@') ||
              candidate.startsWith('c:') ||
              candidate.startsWith('user:'))) {
        channelId = candidate;
        break;
      }
    }
    if (channelId.isEmpty) return null;

    final name = _firstNonEmpty([
      decoded['channel'],
      decoded['uploader'],
      decoded['title'],
    ]);
    if (name.isEmpty) return null;

    final handle = rawUploaderId.startsWith('@') && _isValidRouteChannelId(rawUploaderId)
        ? rawUploaderId
        : (channelId.startsWith('@') ? channelId : '');
    final lowerId = channelId.toLowerCase();
    final lowerHandle = handle.toLowerCase();
    if (seenChannelIds.contains(lowerId) ||
        (lowerHandle.isNotEmpty &&
            (seenHandles.contains(lowerHandle) || seenChannelIds.contains(lowerHandle)))) {
      return null;
    }
    seenChannelIds.add(lowerId);
    if (lowerHandle.isNotEmpty) {
      seenHandles.add(lowerHandle);
    }

    final rawFollowerCount = decoded['channel_follower_count'];
    final subscriberCount = rawFollowerCount is num ? rawFollowerCount.toInt() : null;
    final description = (decoded['description'] ?? '').toString().trim();
    final avatarUrl = _pickChannelAvatar(decoded['thumbnails']);

    return SearchChannel(
      channelId: channelId,
      name: name,
      avatarUrl: avatarUrl,
      handle: handle,
      subscriberCount: subscriberCount,
      description: description,
    );
  }

  static String? _extractChannelIdFromUrl(String rawUrl) {
    if (rawUrl.isEmpty) return null;
    final uri = Uri.tryParse(rawUrl);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (host != 'youtube.com' && !host.endsWith('.youtube.com')) return null;
    final segments = uri.pathSegments;
    if (segments.isEmpty) return null;
    if (segments.first.startsWith('@')) {
      final candidate = segments.first.trim();
      return _isValidRouteChannelId(candidate) ? candidate : null;
    }
    if (segments.length >= 2) {
      final prefix = segments[0].toLowerCase();
      final value = segments[1].trim();
      if (value.isEmpty) return null;
      final String? candidate = switch (prefix) {
        'channel' => value,
        'c' => 'c:$value',
        'user' => 'user:$value',
        _ => null,
      };
      if (candidate != null && _isValidRouteChannelId(candidate)) {
        return candidate;
      }
    }
    return null;
  }

  static ChannelVideosData parseChannelVideosJson(
    String rawJson, {
    required String fallbackChannelId,
  }) {
    final decoded = jsonDecode(rawJson.trim());
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected JSON object for channel videos');
    }

    final channelId =
        ((decoded['channel_id'] ?? decoded['id'] ?? fallbackChannelId) as Object).toString().trim();
    final rawName =
        ((decoded['channel'] ?? decoded['uploader'] ?? decoded['title'] ?? '') as Object)
            .toString()
            .trim();
    final channelName = rawName.endsWith(' - Videos')
        ? rawName.substring(0, rawName.length - ' - Videos'.length).trim()
        : rawName;
    final avatarUrl = _pickChannelAvatar(decoded['thumbnails']);

    final rawEntries = decoded['entries'] is List ? decoded['entries'] as List<dynamic> : const [];
    final videos = <RecommendedVideo>[];
    final seenIds = <String>{};
    for (final entry in rawEntries.whereType<Map<String, dynamic>>()) {
      final parsed = _parseVideoEntry(
        entry,
        seenIds: seenIds,
        fallbackChannel: channelName.isEmpty ? 'YouTube' : channelName,
        fallbackChannelId: channelId.isEmpty ? fallbackChannelId : channelId,
      );
      if (parsed != null) videos.add(parsed);
    }

    return ChannelVideosData(
      channelId: channelId.isEmpty ? fallbackChannelId : channelId,
      channelName: channelName.isEmpty ? fallbackChannelId : channelName,
      avatarUrl: avatarUrl,
      videos: videos,
    );
  }

  static String _firstNonEmpty(List<dynamic> candidates, {String fallback = ''}) {
    for (final item in candidates) {
      if (item == null) continue;
      final str = item.toString().trim();
      if (str.isNotEmpty) return str;
    }
    return fallback;
  }

  static final RegExp _channelIdRegex = kStrictUcChannelIdRegex;
  static const List<String> _nonVideoUrlMarkers = [
    'youtube.com/channel/',
    'youtube.com/@',
    'youtube.com/c/',
    'youtube.com/user/',
    'youtube.com/playlist',
    'youtube.com/feed/',
  ];

  static bool _isNonVideoEntry(Map<String, dynamic> decoded, String id) {
    final ieKey = (decoded['ie_key'] ?? '').toString().trim().toLowerCase();
    if (ieKey == 'youtubetab' || ieKey.contains('playlist')) return true;

    final type = (decoded['_type'] ?? '').toString().trim().toLowerCase();
    if (type == 'playlist' || type == 'multi_video') return true;

    final url = (decoded['url'] ?? '').toString().trim().toLowerCase();
    if (url.isNotEmpty) {
      for (final marker in _nonVideoUrlMarkers) {
        if (url.contains(marker)) return true;
      }
    }

    return _channelIdRegex.hasMatch(id);
  }

  static RecommendedVideo? _parseVideoEntry(
    Map<String, dynamic> decoded, {
    required Set<String> seenIds,
    String fallbackChannel = 'YouTube',
    String fallbackChannelId = '',
  }) {
    final id = (decoded['id'] ?? '').toString().trim();
    final title = (decoded['title'] ?? '').toString().trim();
    if (id.isEmpty || title.isEmpty || _isNonVideoEntry(decoded, id) || !seenIds.add(id)) {
      return null;
    }

    final channel = _firstNonEmpty(
      [decoded['channel'], decoded['uploader']],
      fallback: fallbackChannel,
    );
    final channelId = _firstNonEmpty(
      [decoded['channel_id'], decoded['uploader_id']],
      fallback: fallbackChannelId,
    );
    final rawDuration = decoded['duration'];
    final durationSec = rawDuration is num ? rawDuration.toInt() : null;
    final liveStatus = (decoded['live_status'] ?? '').toString();
    final isLive = liveStatus == 'is_live' || decoded['is_live'] == true;
    final isUpcoming = liveStatus == 'is_upcoming';
    final durationText = isLive
        ? 'LIVE'
        : (durationSec != null && durationSec > 0 ? formatDurationSeconds(durationSec) : '');
    final rawTimestamp = decoded['timestamp'];
    final rawReleaseTimestamp = decoded['release_timestamp'];
    final uploadTimestamp = rawTimestamp is num
        ? rawTimestamp.toInt()
        : (isUpcoming ? null : (rawReleaseTimestamp is num ? rawReleaseTimestamp.toInt() : null));
    final uploadDate = (decoded['upload_date'] ?? '').toString().trim();

    return RecommendedVideo(
      id: id,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: pickLargestThumbnail(
        decoded['thumbnails'],
        fallbackVideoId: id,
      ),
      durationSeconds: durationSec,
      durationText: durationText,
      isLive: isLive,
      uploadTimestamp: uploadTimestamp,
      uploadDate: uploadDate,
    );
  }

  static String _pickChannelAvatar(dynamic rawThumbnails) {
    if (rawThumbnails is! List) return '';
    String normalize(String url) => url.startsWith('//') ? 'https:$url' : url;
    String bestSquareUrl = '';
    int bestWidth = -1;
    String firstNonBannerUrl = '';
    for (final item in rawThumbnails.whereType<Map>()) {
      final rawUrl = (item['url'] ?? '').toString().trim();
      if (rawUrl.isEmpty) continue;
      final url = normalize(rawUrl);
      final id = (item['id'] ?? '').toString().toLowerCase();
      if (id == 'avatar_uncropped') return url;
      if (id.contains('banner')) continue;
      if (firstNonBannerUrl.isEmpty) firstNonBannerUrl = url;
      final rawWidth = item['width'];
      final rawHeight = item['height'];
      final width = rawWidth is num ? rawWidth.toInt() : 0;
      final height = rawHeight is num ? rawHeight.toInt() : 0;
      if (width > 0 && width == height && width >= bestWidth) {
        bestWidth = width;
        bestSquareUrl = url;
      }
    }
    return bestSquareUrl.isNotEmpty ? bestSquareUrl : firstNonBannerUrl;
  }
}
