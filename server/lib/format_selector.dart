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
    final manifestLanguage = (manifest['language'] ?? '').toString().trim();

    String audioUrl = '';
    List<ProxiedAudioTrack> audioTracks = const [];
    if (anyVideoLacksAudio) {
      audioTracks = _selectAudioTracks(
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
      audioTracks: audioTracks,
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

  static int? _parseTimestampSeconds(String raw) {
    final parts = raw.split(':');
    if (parts.length != 2 && parts.length != 3) return null;
    final nums = parts.map(int.tryParse).toList();
    if (nums.any((n) => n == null || n < 0)) return null;
    if (parts.length == 2) {
      final minutes = nums[0]!;
      final seconds = nums[1]!;
      if (minutes >= 60 || seconds >= 60) return null;
      return minutes * 60 + seconds;
    }
    final hours = nums[0]!;
    final minutes = nums[1]!;
    final seconds = nums[2]!;
    if (minutes >= 60 || seconds >= 60) return null;
    return hours * 3600 + minutes * 60 + seconds;
  }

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
        final endSeconds = (rawEnd is num && !rawEnd.isNaN && !rawEnd.isInfinite)
            ? rawEnd.toInt()
            : null;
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
      final startSeconds = _parseTimestampSeconds(timestamp);
      if (startSeconds == null) continue;
      parsed.add((startSeconds: startSeconds, endSeconds: null, title: title));
    }

    final normalized = _normalizeChapters(parsed, durationSeconds: durationSeconds);
    return normalized.length >= 2 ? normalized : const [];
  }

  static const Set<String> _nonLanguageNoteTokens = {
    'low',
    'medium',
    'high',
    'ultralow',
    'drc',
    'default',
    'tiny',
    'audio',
    'dash',
    'hls',
  };

  static final RegExp _descriptiveWordRe = RegExp(
    r'\(\s*descriptive\s*\)|\bdescriptive\b',
    caseSensitive: false,
  );
  static final RegExp _originalWordRe = RegExp(
    r'\(\s*original\s*\)|\boriginal\b',
    caseSensitive: false,
  );
  static final RegExp _defaultTagRe = RegExp(r'\(default\)', caseSensitive: false);
  static final RegExp _langSplitRe = RegExp(r'[-_]');
  static final RegExp _multiSpaceRe = RegExp(r'\s+');

  static String _baseItag(String formatId) => formatId.split('-').first;

  static bool _isDescriptiveAudio(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    final track = (f['audio_track'] ?? '').toString();
    return _descriptiveWordRe.hasMatch(note) || _descriptiveWordRe.hasMatch(track);
  }

  static bool _isExplicitOriginalAudio(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    final langPref = (f['language_preference'] as num?)?.toInt();
    return _originalWordRe.hasMatch(note) || (langPref != null && langPref >= 10);
  }

  static bool _isDefaultAudioNote(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    return _defaultTagRe.hasMatch(note);
  }

  static bool _languageMatches(String trackLang, String videoLang) {
    final t = trackLang.trim().toLowerCase();
    final v = videoLang.trim().toLowerCase();
    if (t.isEmpty || v.isEmpty) return false;
    if (t == v) return true;
    return t.split(_langSplitRe).first == v.split(_langSplitRe).first;
  }

  static String _cleanAudioLabel(Map<String, dynamic> f, {required bool isDescriptive}) {
    final rawNote = (f['format_note'] ?? '').toString();
    final firstSeg = rawNote.split(',').first.trim();
    final cleaned = firstSeg
        .replaceAll(_defaultTagRe, '')
        .replaceAll(_originalWordRe, '')
        .replaceAll(_descriptiveWordRe, '')
        .replaceAll(_multiSpaceRe, ' ')
        .trim();

    String baseLabel;
    if (cleaned.isNotEmpty && !_nonLanguageNoteTokens.contains(cleaned.toLowerCase())) {
      baseLabel = cleaned;
    } else {
      final lang = (f['language'] ?? '').toString().trim();
      baseLabel = lang.isNotEmpty ? lang : 'Default';
    }

    if (isDescriptive && !_descriptiveWordRe.hasMatch(baseLabel)) {
      return '$baseLabel (Descriptive)';
    }
    return baseLabel;
  }

  static List<ProxiedAudioTrack> _selectAudioTracks(
    List<Map<String, dynamic>> formats, {
    required String videoId,
    required String baseUrl,
    required bool preferHls,
    required String manifestLanguage,
  }) {
    bool isPlayableAudio(Map<String, dynamic> f) {
      final vcodec = (f['vcodec'] ?? 'none').toString();
      final acodec = f['acodec']?.toString();
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (vcodec != 'none' || url.isEmpty || fId.startsWith('sb')) return false;
      final isLiveItag = _liveAudioItags.contains(_baseItag(fId));
      if (acodec == 'none' && !isLiveItag) return false;
      if (acodec == null && !isLiveItag && !isHlsFormat(f)) return false;
      return true;
    }

    final playable = formats.where(isPlayableAudio).toList();
    if (playable.isEmpty) return const [];

    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final f in playable) {
      final lang = (f['language'] ?? '').toString().trim().toLowerCase();
      final isDesc = _isDescriptiveAudio(f);
      final key = '$lang${isDesc ? ':descriptive' : ''}';
      grouped.putIfAbsent(key, () => []).add(f);
    }

    int compareWithinGroup(Map<String, dynamic> a, Map<String, dynamic> b) {
      final idA = (a['format_id'] ?? '').toString();
      final idB = (b['format_id'] ?? '').toString();
      final baseA = _baseItag(idA);
      final baseB = _baseItag(idB);

      if (preferHls) {
        final liveIdxA = _liveAudioItags.indexOf(baseA);
        final liveIdxB = _liveAudioItags.indexOf(baseB);
        final liveRankA = liveIdxA == -1 ? _liveAudioItags.length : liveIdxA;
        final liveRankB = liveIdxB == -1 ? _liveAudioItags.length : liveIdxB;
        if (liveRankA != liveRankB) return liveRankA.compareTo(liveRankB);
      }

      final idxA = _vodAudioItags.indexOf(baseA);
      final idxB = _vodAudioItags.indexOf(baseB);
      final rankA = idxA == -1 ? _vodAudioItags.length : idxA;
      final rankB = idxB == -1 ? _vodAudioItags.length : idxB;
      if (rankA != rankB) return rankA.compareTo(rankB);

      final descA = _isDescriptiveAudio(a) ? 1 : 0;
      final descB = _isDescriptiveAudio(b) ? 1 : 0;
      if (descA != descB) return descA.compareTo(descB);

      final origA = _isExplicitOriginalAudio(a) ? 0 : 1;
      final origB = _isExplicitOriginalAudio(b) ? 0 : 1;
      if (origA != origB) return origA.compareTo(origB);

      final prefA = (a['language_preference'] as num?)?.toInt() ?? 0;
      final prefB = (b['language_preference'] as num?)?.toInt() ?? 0;
      if (prefA != prefB) return prefB.compareTo(prefA);

      final defA = _isDefaultAudioNote(a) ? 0 : 1;
      final defB = _isDefaultAudioNote(b) ? 0 : 1;
      if (defA != defB) return defA.compareTo(defB);

      final abrA = (a['abr'] as num?)?.toDouble() ?? 0.0;
      final abrB = (b['abr'] as num?)?.toDouble() ?? 0.0;
      return abrB.compareTo(abrA);
    }

    final winners = <({Map<String, dynamic> format, bool isDescriptive})>[];
    for (final group in grouped.values) {
      var candidates = group.where((f) {
        final fId = (f['format_id'] ?? '').toString();
        return !fId.contains('-drc');
      }).toList();
      if (candidates.isEmpty) {
        candidates = List<Map<String, dynamic>>.from(group);
      }
      candidates.sort(compareWithinGroup);
      final winner = candidates.first;
      winners.add((format: winner, isDescriptive: _isDescriptiveAudio(winner)));
    }

    final hasExplicitOriginal = winners.any(
      (w) => !w.isDescriptive && _isExplicitOriginalAudio(w.format),
    );

    final tracks = <({ProxiedAudioTrack track, bool isDescriptive, int langPref, bool isDefault})>[];
    for (final w in winners) {
      final f = w.format;
      final audioId = (f['format_id'] ?? '').toString();
      final language = (f['language'] ?? '').toString().trim();
      final label = _cleanAudioLabel(f, isDescriptive: w.isDescriptive);
      final isOriginal = !w.isDescriptive &&
          (hasExplicitOriginal
              ? _isExplicitOriginalAudio(f)
              : (manifestLanguage.isNotEmpty && _languageMatches(language, manifestLanguage)));
      final url = isHlsFormat(f)
          ? '$baseUrl/hls/$videoId/${Uri.encodeComponent(audioId)}.m3u8'
          : '$baseUrl/stream/$videoId?itag=${Uri.encodeQueryComponent(audioId)}';
      final langPref = (f['language_preference'] as num?)?.toInt() ?? 0;
      tracks.add((
        track: ProxiedAudioTrack(
          formatId: audioId,
          language: language,
          label: label,
          url: url,
          isOriginal: isOriginal,
        ),
        isDescriptive: w.isDescriptive,
        langPref: langPref,
        isDefault: _isDefaultAudioNote(f),
      ));
    }

    tracks.sort((a, b) {
      if (a.track.isOriginal != b.track.isOriginal) {
        return a.track.isOriginal ? -1 : 1;
      }
      if (a.isDescriptive != b.isDescriptive) {
        return a.isDescriptive ? 1 : -1;
      }
      if (a.langPref != b.langPref) {
        return b.langPref.compareTo(a.langPref);
      }
      if (a.isDefault != b.isDefault) {
        return a.isDefault ? -1 : 1;
      }
      return a.track.label.toLowerCase().compareTo(b.track.label.toLowerCase());
    });

    return tracks.map((t) => t.track).toList();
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
  static SearchResultsData parseSearchNdjson(String ndjson) {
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

    return SearchResultsData(channels: channels, videos: videos);
  }

  static bool _isValidRouteChannelId(String candidate) =>
      candidate.isNotEmpty && routeChannelIdRegex.hasMatch(candidate);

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

    final isChannelUrl = lowerUrl.contains('youtube.com/channel/') ||
        lowerUrl.contains('youtube.com/@') ||
        lowerUrl.contains('youtube.com/c/') ||
        lowerUrl.contains('youtube.com/user/');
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

    final subscriberCount = (decoded['channel_follower_count'] as num?)?.toInt();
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

  static final RegExp _channelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{22}$');
  /// Route-accepted channel IDs shared between search parsing and `/api/channel/<id>/videos`.
  static final RegExp routeChannelIdRegex =
      RegExp(r'^(?:@|c:|user:)?(?!\.+$)[A-Za-z0-9._-]{2,64}$');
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
