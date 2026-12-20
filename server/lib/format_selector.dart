import 'dart:convert';
import 'models.dart';

/// Selects optimal video/audio formats and parses recommendation NDJSON from yt-dlp.
class FormatSelector {
  static const List<String> _codecPriority = ['avc1', 'h264', 'vp9', 'vp09', 'av01'];
  static const List<String> _liveAudioItags = ['234', '233'];
  static const List<String> _vodAudioItags = ['140', '251'];

  static bool isHlsFormat(Map<String, dynamic> format) {
    final protocol = (format['protocol'] ?? '').toString().toLowerCase();
    final url = (format['url'] ?? '').toString().toLowerCase();
    return protocol.contains('m3u8') || url.contains('manifest.googlevideo.com');
  }

  static int _codecRank(String vcodec) {
    final lower = vcodec.toLowerCase();
    for (int i = 0; i < _codecPriority.length; i++) {
      if (lower.startsWith(_codecPriority[i])) return i;
    }
    return _codecPriority.length;
  }

  static ResolvedManifestStreams selectStreams({
    required String videoId,
    required Map<String, dynamic> manifest,
    required String baseUrl,
  }) {
    final rawFormats = (manifest['formats'] as List<dynamic>?) ?? const [];
    final formats = rawFormats.whereType<Map<String, dynamic>>().toList();
    final isLive = manifest['is_live'] == true || manifest['live_status'] == 'is_live';
    final durationSeconds = (manifest['duration'] as num?)?.toInt();
    final title = (manifest['title'] ?? '').toString().trim();
    final rawChannel = (manifest['channel'] ?? manifest['uploader'] ?? '').toString().trim();
    final channelId = (manifest['channel_id'] ?? manifest['uploader_id'] ?? '').toString().trim();
    final description = (manifest['description'] ?? '').toString().trimRight();
    final uploadDate = (manifest['upload_date'] ?? '').toString().trim();

    final videoFormats = formats.where((f) {
      final fId = (f['format_id'] ?? '').toString();
      final height = (f['height'] as num?)?.toInt() ?? 0;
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

      final fHls = isHlsFormat(f);
      final cHls = isHlsFormat(current);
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
    final videoStreams = <ProxiedVideoStream>[];
    bool anyVideoLacksAudio = false;
    for (final height in sortedHeights) {
      final f = bestByHeight[height]!;
      final fId = (f['format_id'] ?? '').toString();
      final acodec = (f['acodec'] ?? 'none').toString();
      final hasAudio = acodec != 'none' && acodec.isNotEmpty;
      if (!hasAudio) anyVideoLacksAudio = true;
      final url = isHlsFormat(f)
          ? '$baseUrl/hls/$videoId/$fId.m3u8'
          : '$baseUrl/stream/$videoId?itag=$fId';
      videoStreams.add(
        ProxiedVideoStream(
          height: height,
          formatId: fId,
          url: url,
          hasAudio: hasAudio,
        ),
      );
    }

    final topFormat = sortedHeights.isNotEmpty ? bestByHeight[sortedHeights.first] : null;
    final topIsHls = topFormat != null && isHlsFormat(topFormat);

    String audioUrl = '';
    if (anyVideoLacksAudio) {
      final bestAudio = _selectBestAudio(formats, preferHls: topIsHls);
      if (bestAudio != null) {
        final audioId = (bestAudio['format_id'] ?? '').toString();
        audioUrl = isHlsFormat(bestAudio)
            ? '$baseUrl/hls/$videoId/$audioId.m3u8'
            : '$baseUrl/stream/$videoId?itag=$audioId';
      }
    }

    return ResolvedManifestStreams(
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
    );
  }

  static Map<String, dynamic>? _selectBestAudio(
    List<Map<String, dynamic>> formats, {
    required bool preferHls,
  }) {
    bool isPlayableAudio(Map<String, dynamic> f) {
      final vcodec = (f['vcodec'] ?? 'none').toString();
      final acodec = f['acodec']?.toString();
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (vcodec != 'none' || url.isEmpty || fId.startsWith('sb')) return false;
      final isLiveItag = _liveAudioItags.contains(fId);
      if (acodec == 'none' && !isLiveItag) return false;
      if (acodec == null && !isLiveItag && !isHlsFormat(f)) return false;
      return true;
    }

    var candidates = formats.where((f) {
      if (!isPlayableAudio(f)) return false;
      final fId = (f['format_id'] ?? '').toString();
      return !fId.contains('-drc');
    }).toList();

    if (candidates.isEmpty) {
      candidates = formats.where(isPlayableAudio).toList();
    }
    if (candidates.isEmpty) return null;

    if (preferHls) {
      for (final itag in _liveAudioItags) {
        final match = candidates.where((f) => (f['format_id'] ?? '').toString() == itag);
        if (match.isNotEmpty) return match.first;
      }
    }

    candidates.sort((a, b) {
      final idA = (a['format_id'] ?? '').toString();
      final idB = (b['format_id'] ?? '').toString();
      final idxA = _vodAudioItags.indexOf(idA);
      final idxB = _vodAudioItags.indexOf(idB);
      final rankA = idxA == -1 ? _vodAudioItags.length : idxA;
      final rankB = idxB == -1 ? _vodAudioItags.length : idxB;
      if (rankA != rankB) return rankA.compareTo(rankB);

      final abrA = (a['abr'] as num?)?.toDouble() ?? 0.0;
      final abrB = (b['abr'] as num?)?.toDouble() ?? 0.0;
      return abrB.compareTo(abrA);
    });

    return candidates.first;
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

  static ChannelVideosData parseChannelVideosJson(
    String rawJson, {
    required String fallbackChannelId,
  }) {
    final decoded = jsonDecode(rawJson.trim());
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Expected JSON object for channel videos');
    }

    final channelId =
        ((decoded['channel_id'] ?? decoded['id'] ?? fallbackChannelId) as Object)
            .toString()
            .trim();
    final rawName =
        ((decoded['channel'] ?? decoded['uploader'] ?? decoded['title'] ?? '') as Object)
            .toString()
            .trim();
    final channelName = rawName.endsWith(' - Videos')
        ? rawName.substring(0, rawName.length - ' - Videos'.length).trim()
        : rawName;
    final avatarUrl = _pickChannelAvatar(decoded['thumbnails']);

    final rawEntries = (decoded['entries'] as List<dynamic>?) ?? const [];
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

  static RecommendedVideo? _parseVideoEntry(
    Map<String, dynamic> decoded, {
    required Set<String> seenIds,
    String fallbackChannel = 'YouTube',
    String fallbackChannelId = '',
  }) {
    final id = (decoded['id'] ?? '').toString().trim();
    final title = (decoded['title'] ?? '').toString().trim();
    if (id.isEmpty || title.isEmpty || !seenIds.add(id)) return null;

    final channel = _firstNonEmpty(
      [decoded['channel'], decoded['uploader']],
      fallback: fallbackChannel,
    );
    final channelId = _firstNonEmpty(
      [decoded['channel_id'], decoded['uploader_id']],
      fallback: fallbackChannelId,
    );
    final durationSec = (decoded['duration'] as num?)?.toInt();
    final liveStatus = (decoded['live_status'] ?? '').toString();
    final isLive = liveStatus == 'is_live' || decoded['is_live'] == true;
    final isUpcoming = liveStatus == 'is_upcoming';
    final durationText = isLive
        ? 'LIVE'
        : (durationSec != null && durationSec > 0 ? formatDuration(durationSec) : '');
    final uploadTimestamp = (decoded['timestamp'] as num?)?.toInt() ??
        (isUpcoming ? null : (decoded['release_timestamp'] as num?)?.toInt());
    final uploadDate = (decoded['upload_date'] ?? '').toString().trim();

    return RecommendedVideo(
      id: id,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: _pickBestThumbnail(id, decoded['thumbnails']),
      durationSeconds: durationSec,
      durationText: durationText,
      isLive: isLive,
      uploadTimestamp: uploadTimestamp,
      uploadDate: uploadDate,
    );
  }

  static String _pickChannelAvatar(dynamic rawThumbnails) {
    if (rawThumbnails is! List) return '';
    String bestSquareUrl = '';
    int bestWidth = -1;
    String firstNonBannerUrl = '';
    for (final item in rawThumbnails.whereType<Map>()) {
      final url = (item['url'] ?? '').toString().trim();
      if (url.isEmpty) continue;
      final id = (item['id'] ?? '').toString().toLowerCase();
      if (id == 'avatar_uncropped') return url;
      if (id.contains('banner')) continue;
      if (firstNonBannerUrl.isEmpty) firstNonBannerUrl = url;
      final width = (item['width'] as num?)?.toInt() ?? 0;
      final height = (item['height'] as num?)?.toInt() ?? 0;
      if (width > 0 && width == height && width >= bestWidth) {
        bestWidth = width;
        bestSquareUrl = url;
      }
    }
    return bestSquareUrl.isNotEmpty ? bestSquareUrl : firstNonBannerUrl;
  }

  static String _pickBestThumbnail(String videoId, dynamic rawThumbnails) {
    if (rawThumbnails is List) {
      String bestUrl = '';
      int bestWidth = -1;
      for (final item in rawThumbnails) {
        if (item is Map) {
          final url = (item['url'] ?? '').toString().trim();
          final width = (item['width'] as num?)?.toInt() ?? 0;
          if (url.isNotEmpty && width >= bestWidth) {
            bestWidth = width;
            bestUrl = url;
          }
        }
      }
      if (bestUrl.isNotEmpty) return bestUrl;
    }
    return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
  }

  static String formatDuration(int totalSeconds) {
    if (totalSeconds <= 0) return '0:00';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }
}
