enum VideoFeedbackAction {
  notInterested('not_interested'),
  dontRecommendChannel('dont_recommend_channel');

  final String apiValue;
  const VideoFeedbackAction(this.apiValue);
}

class RecommendedVideo {
  final String id;
  final String title;
  final String channel;
  final String channelId;
  final String thumbnailUrl;
  final int? durationSeconds;
  final String durationText;
  final bool isLive;
  final int? uploadTimestamp;
  final String uploadDate;
  final int? watchedPercent;
  final int? resumePositionSeconds;
  final bool canMarkNotInterested;
  final bool canDontRecommendChannel;

  const RecommendedVideo({
    required this.id,
    required this.title,
    required this.channel,
    this.channelId = '',
    required this.thumbnailUrl,
    required this.durationSeconds,
    required this.durationText,
    this.isLive = false,
    this.uploadTimestamp,
    this.uploadDate = '',
    this.watchedPercent,
    this.resumePositionSeconds,
    this.canMarkNotInterested = false,
    this.canDontRecommendChannel = false,
  });

  /// Returns a safe initial playback position from YouTube watch progress,
  /// or `null` for live, unwatched, or nearly-finished videos.
  Duration? get effectiveResumePosition {
    if (isLive) return null;
    if (watchedPercent != null && watchedPercent! >= 95) return null;
    final sec = resumePositionSeconds;
    if (sec == null || sec <= 0) return null;
    final dur = durationSeconds;
    if (dur != null && dur > 0 && sec >= dur - 5) return null;
    return Duration(seconds: sec);
  }

  RecommendedVideo withWatchProgress({
    required int? resumePositionSeconds,
    required int? watchedPercent,
    int? durationSeconds,
  }) {
    if (isLive) return this;
    final normalizedResume =
        (resumePositionSeconds != null && resumePositionSeconds > 0) ? resumePositionSeconds : null;
    final normalizedPercent =
        (watchedPercent != null && watchedPercent > 0) ? watchedPercent.clamp(1, 100) : null;
    final normalizedDuration =
        (durationSeconds != null && durationSeconds > 0) ? durationSeconds : this.durationSeconds;
    return RecommendedVideo(
      id: id,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: thumbnailUrl,
      durationSeconds: normalizedDuration,
      durationText: durationText,
      isLive: isLive,
      uploadTimestamp: uploadTimestamp,
      uploadDate: uploadDate,
      watchedPercent: normalizedPercent,
      resumePositionSeconds: normalizedResume,
      canMarkNotInterested: canMarkNotInterested,
      canDontRecommendChannel: canDontRecommendChannel,
    );
  }

  factory RecommendedVideo.fromJson(Map<String, dynamic> json) {
    final rawPercent = (json['watchedPercent'] as num?)?.round();
    final watchedPercent =
        (rawPercent != null && rawPercent > 0) ? rawPercent.clamp(1, 100) : null;
    final rawResume = (json['resumePositionSeconds'] as num?)?.round();
    final resumePositionSeconds = (rawResume != null && rawResume > 0) ? rawResume : null;
    return RecommendedVideo(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      channel: (json['channel'] ?? 'YouTube').toString(),
      channelId: (json['channelId'] ?? '').toString(),
      thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
      durationText: (json['durationText'] ?? '').toString(),
      isLive: json['isLive'] == true,
      uploadTimestamp: (json['uploadTimestamp'] as num?)?.toInt(),
      uploadDate: (json['uploadDate'] ?? '').toString(),
      watchedPercent: watchedPercent,
      resumePositionSeconds: resumePositionSeconds,
      canMarkNotInterested: json['canMarkNotInterested'] == true,
      canDontRecommendChannel: json['canDontRecommendChannel'] == true,
    );
  }
}

class VideoStreamOption {
  final int height;
  final String formatId;
  final String url;
  final bool hasAudio;

  const VideoStreamOption({
    required this.height,
    required this.formatId,
    required this.url,
    this.hasAudio = false,
  });

  factory VideoStreamOption.fromJson(Map<String, dynamic> json) {
    return VideoStreamOption(
      height: (json['height'] as num?)?.toInt() ?? 0,
      formatId: (json['formatId'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      hasAudio: json['hasAudio'] == true,
    );
  }
}

class AudioTrackOption {
  final String formatId;
  final String language;
  final String label;
  final String url;
  final bool isOriginal;

  const AudioTrackOption({
    required this.formatId,
    required this.language,
    required this.label,
    required this.url,
    this.isOriginal = false,
  });

  String get displayLabel {
    final base = label.isNotEmpty ? label : (language.isNotEmpty ? language : 'Default');
    return isOriginal ? '$base (Original)' : base;
  }

  String get shortCode {
    final trimmed = language.trim();
    if (trimmed.isEmpty) return '';
    final primary = trimmed.split(RegExp(r'[-_]')).first.toUpperCase();
    return primary.length > 3 ? primary.substring(0, 3) : primary;
  }

  factory AudioTrackOption.fromJson(Map<String, dynamic> json) {
    return AudioTrackOption(
      formatId: (json['formatId'] ?? '').toString(),
      language: (json['language'] ?? '').toString(),
      label: (json['label'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      isOriginal: json['isOriginal'] == true,
    );
  }
}

class VideoChapter {
  final String title;
  final int startSeconds;
  final int? endSeconds;

  const VideoChapter({
    required this.title,
    required this.startSeconds,
    this.endSeconds,
  });

  factory VideoChapter.fromJson(Map<String, dynamic> json) {
    final rawStart = (json['startSeconds'] as num?)?.toInt() ?? -1;
    final rawEnd = (json['endSeconds'] as num?)?.toInt();
    return VideoChapter(
      title: (json['title'] ?? '').toString().trim(),
      startSeconds: rawStart,
      endSeconds: (rawEnd != null && rawEnd > rawStart) ? rawEnd : null,
    );
  }

  /// Returns the index of the active chapter at [position], or `-1` if none applies yet.
  static int activeIndexAt(List<VideoChapter> chapters, Duration position) {
    if (chapters.isEmpty) return -1;
    final sec = position.inSeconds;
    int active = -1;
    for (int i = 0; i < chapters.length; i++) {
      if (chapters[i].startSeconds <= sec) {
        active = i;
      } else {
        break;
      }
    }
    return active;
  }
}

class ResolvedStreamData {
  final String youtubeId;
  final bool isLive;
  final int? durationSeconds;
  final String title;
  final String channel;
  final String channelId;
  final String description;
  final String uploadDate;
  final List<VideoStreamOption> videoStreams;
  final String audioUrl;
  final List<AudioTrackOption> audioTracks;
  final List<VideoChapter> chapters;

  const ResolvedStreamData({
    required this.youtubeId,
    required this.isLive,
    required this.durationSeconds,
    this.title = '',
    this.channel = '',
    this.channelId = '',
    this.description = '',
    this.uploadDate = '',
    required this.videoStreams,
    required this.audioUrl,
    this.audioTracks = const [],
    this.chapters = const [],
  });

  factory ResolvedStreamData.fromJson(Map<String, dynamic> json) {
    final rawStreams = (json['videoStreams'] as List<dynamic>?) ?? const [];
    final rawAudioTracks = (json['audioTracks'] as List<dynamic>?) ?? const [];
    final rawChapters = (json['chapters'] as List<dynamic>?) ?? const [];
    final parsedChapters = rawChapters
        .whereType<Map<String, dynamic>>()
        .map(VideoChapter.fromJson)
        .where((c) => c.title.isNotEmpty && c.startSeconds >= 0)
        .toList()
      ..sort((a, b) => a.startSeconds.compareTo(b.startSeconds));
    final dedupedChapters = <VideoChapter>[];
    final seenStarts = <int>{};
    for (final chapter in parsedChapters) {
      if (seenStarts.add(chapter.startSeconds)) {
        dedupedChapters.add(chapter);
      }
    }
    return ResolvedStreamData(
      youtubeId: (json['youtubeId'] ?? '').toString(),
      isLive: json['isLive'] == true,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
      title: (json['title'] ?? '').toString(),
      channel: (json['channel'] ?? '').toString(),
      channelId: (json['channelId'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      uploadDate: (json['uploadDate'] ?? '').toString(),
      videoStreams: rawStreams
          .whereType<Map<String, dynamic>>()
          .map(VideoStreamOption.fromJson)
          .toList(),
      audioUrl: (json['audioUrl'] ?? '').toString(),
      audioTracks: rawAudioTracks
          .whereType<Map<String, dynamic>>()
          .map(AudioTrackOption.fromJson)
          .toList(),
      chapters: dedupedChapters,
    );
  }
}

class ChannelVideosData {
  final String channelId;
  final String channelName;
  final String avatarUrl;
  final List<RecommendedVideo> videos;

  const ChannelVideosData({
    required this.channelId,
    required this.channelName,
    required this.avatarUrl,
    required this.videos,
  });

  factory ChannelVideosData.fromJson(Map<String, dynamic> json) {
    final rawVideos = (json['videos'] as List<dynamic>?) ?? const [];
    return ChannelVideosData(
      channelId: (json['channelId'] ?? '').toString(),
      channelName: (json['channelName'] ?? '').toString(),
      avatarUrl: (json['avatarUrl'] ?? '').toString(),
      videos: rawVideos
          .whereType<Map<String, dynamic>>()
          .map(RecommendedVideo.fromJson)
          .toList(),
    );
  }
}

class SearchChannel {
  final String channelId;
  final String name;
  final String avatarUrl;
  final String handle;
  final int? subscriberCount;
  final String description;

  const SearchChannel({
    required this.channelId,
    required this.name,
    this.avatarUrl = '',
    this.handle = '',
    this.subscriberCount,
    this.description = '',
  });

  factory SearchChannel.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final avatarUrl = rawAvatar.startsWith('//') ? 'https:$rawAvatar' : rawAvatar;
    return SearchChannel(
      channelId: (json['channelId'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      avatarUrl: avatarUrl,
      handle: (json['handle'] ?? '').toString().trim(),
      subscriberCount: (json['subscriberCount'] as num?)?.toInt(),
      description: (json['description'] ?? '').toString().trim(),
    );
  }

  static String _formatCompact(double value, String suffix) {
    final formatted = value.toStringAsFixed(1);
    final trimmed = formatted.endsWith('.0')
        ? formatted.substring(0, formatted.length - 2)
        : formatted;
    return '$trimmed$suffix';
  }

  String get formattedSubscriberCount {
    final count = subscriberCount;
    if (count == null || count < 0) return '';
    if (count == 1) return '1 subscriber';
    if (count >= 999950) {
      return '${_formatCompact(count / 1000000, 'M')} subscribers';
    }
    if (count >= 1000) {
      return '${_formatCompact(count / 1000, 'K')} subscribers';
    }
    return '$count subscribers';
  }
}

class SearchResults {
  final List<SearchChannel> channels;
  final List<RecommendedVideo> videos;

  const SearchResults({
    this.channels = const [],
    this.videos = const [],
  });
}

enum VideoLikeStatus {
  none('none'),
  like('like'),
  dislike('dislike');

  final String apiValue;
  const VideoLikeStatus(this.apiValue);

  static VideoLikeStatus fromApi(String? raw) {
    switch (raw?.trim().toLowerCase()) {
      case 'like':
        return VideoLikeStatus.like;
      case 'dislike':
        return VideoLikeStatus.dislike;
      default:
        return VideoLikeStatus.none;
    }
  }
}

class VideoLikeInfo {
  final String videoId;
  final VideoLikeStatus status;
  final String likeCountText;
  final String likedCountText;
  final bool authenticated;

  const VideoLikeInfo({
    required this.videoId,
    this.status = VideoLikeStatus.none,
    this.likeCountText = '',
    this.likedCountText = '',
    this.authenticated = false,
  });

  String get displayLikeCount =>
      status == VideoLikeStatus.like && likedCountText.isNotEmpty ? likedCountText : likeCountText;

  VideoLikeInfo copyWith({
    VideoLikeStatus? status,
    String? likeCountText,
    String? likedCountText,
    bool? authenticated,
  }) =>
      VideoLikeInfo(
        videoId: videoId,
        status: status ?? this.status,
        likeCountText: likeCountText ?? this.likeCountText,
        likedCountText: likedCountText ?? this.likedCountText,
        authenticated: authenticated ?? this.authenticated,
      );

  factory VideoLikeInfo.fromJson(Map<String, dynamic> json) => VideoLikeInfo(
        videoId: (json['videoId'] ?? '').toString().trim(),
        status: VideoLikeStatus.fromApi(json['status']?.toString()),
        likeCountText: (json['likeCountText'] ?? '').toString().trim(),
        likedCountText: (json['likedCountText'] ?? '').toString().trim(),
        authenticated: json['authenticated'] == true,
      );
}

class WatchedChannelSummary {
  final String channelId;
  final String name;
  final String avatarUrl;
  final bool isSubscribed;
  final int watchCount;
  final DateTime? lastWatchedAt;
  final bool hasNewVideos;
  final int newVideoCount;
  final DateTime? latestUploadAt;
  final bool isPinned;

  const WatchedChannelSummary({
    this.channelId = '',
    required this.name,
    this.avatarUrl = '',
    this.isSubscribed = false,
    this.watchCount = 0,
    this.lastWatchedAt,
    this.hasNewVideos = false,
    this.newVideoCount = 0,
    this.latestUploadAt,
    this.isPinned = false,
  });

  String get stableKey => channelId.isNotEmpty ? channelId : name;

  WatchedChannelSummary copyWith({bool? isPinned}) => WatchedChannelSummary(
        channelId: channelId,
        name: name,
        avatarUrl: avatarUrl,
        isSubscribed: isSubscribed,
        watchCount: watchCount,
        lastWatchedAt: lastWatchedAt,
        hasNewVideos: hasNewVideos,
        newVideoCount: newVideoCount,
        latestUploadAt: latestUploadAt,
        isPinned: isPinned ?? this.isPinned,
      );

  factory WatchedChannelSummary.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final avatarUrl = rawAvatar.startsWith('//') ? 'https:$rawAvatar' : rawAvatar;
    final lastRaw = json['lastWatchedAt'];
    final latestRaw = json['latestUploadAt'];
    final rawNewCount = (json['newVideoCount'] as num?)?.toInt() ?? 0;
    final newVideoCount = rawNewCount < 0 ? 0 : rawNewCount;
    return WatchedChannelSummary(
      channelId: (json['channelId'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      avatarUrl: avatarUrl,
      isSubscribed: json['isSubscribed'] == true,
      watchCount: (json['watchCount'] as num?)?.toInt() ?? 0,
      lastWatchedAt: lastRaw is String ? DateTime.tryParse(lastRaw) : null,
      hasNewVideos: json['hasNewVideos'] == true && newVideoCount > 0,
      newVideoCount: newVideoCount,
      latestUploadAt: latestRaw is String ? DateTime.tryParse(latestRaw) : null,
      isPinned: json['isPinned'] == true,
    );
  }
}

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
    // Dragging an unpinned channel upward promotes it into the pinned zone so it
    // stays where the user put it instead of reverting on the next refresh.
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

class PlaylistSummary {
  final String id;
  final String title;
  final String subtitle;
  final String thumbnailUrl;
  final String videoCountText;

  const PlaylistSummary({
    required this.id,
    required this.title,
    this.subtitle = '',
    this.thumbnailUrl = '',
    this.videoCountText = '',
  });

  factory PlaylistSummary.fromJson(Map<String, dynamic> json) {
    return PlaylistSummary(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
      videoCountText: (json['videoCountText'] ?? '').toString(),
    );
  }
}

class PlaylistVideosData {
  final String playlistId;
  final String title;
  final String subtitle;
  final List<RecommendedVideo> videos;

  const PlaylistVideosData({
    required this.playlistId,
    required this.title,
    this.subtitle = '',
    required this.videos,
  });

  factory PlaylistVideosData.fromJson(Map<String, dynamic> json) {
    final rawVideos = (json['videos'] as List<dynamic>?) ?? const [];
    return PlaylistVideosData(
      playlistId: (json['playlistId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      videos: rawVideos
          .whereType<Map<String, dynamic>>()
          .map(RecommendedVideo.fromJson)
          .toList(),
    );
  }
}

const List<String> _uploadMonths = [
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

(int year, int month, int day)? _parseYyyymmdd(String rawYyyymmdd) {
  final s = rawYyyymmdd.trim();
  if (!RegExp(r'^\d{8}$').hasMatch(s)) return null;
  final year = int.tryParse(s.substring(0, 4));
  final month = int.tryParse(s.substring(4, 6));
  final day = int.tryParse(s.substring(6, 8));
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return (year, month, day);
}

/// Formats a yt-dlp `YYYYMMDD` upload date as e.g. `Oct 25, 2009`, or `''` if invalid.
String formatUploadDate(String rawYyyymmdd) {
  final parts = _parseYyyymmdd(rawYyyymmdd);
  if (parts == null) return '';
  final (year, month, day) = parts;
  return '${_uploadMonths[month - 1]} $day, $year';
}

final RegExp _relativeAgoRegex = RegExp(r'\bago\b', caseSensitive: false);

/// Formats a video upload time relative to [now] in YouTube style (e.g. `2 days ago`).
/// Prefers [uploadTimestamp] (Unix seconds), then [uploadDate] (`YYYYMMDD`),
/// and passes through pre-formatted relative strings from Innertube (e.g. `11 hours ago`).
String formatRelativeUploadTime({
  int? uploadTimestamp,
  String uploadDate = '',
  DateTime? now,
}) {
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

class ChannelSubscriptionInfo {
  final String channelId;
  final bool subscribed;
  final bool authenticated;

  const ChannelSubscriptionInfo({
    required this.channelId,
    this.subscribed = false,
    this.authenticated = false,
  });

  ChannelSubscriptionInfo copyWith({
    bool? subscribed,
    bool? authenticated,
  }) =>
      ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: subscribed ?? this.subscribed,
        authenticated: authenticated ?? this.authenticated,
      );

  factory ChannelSubscriptionInfo.fromJson(Map<String, dynamic> json) {
    return ChannelSubscriptionInfo(
      channelId: (json['channelId'] ?? '').toString(),
      subscribed: json['subscribed'] == true,
      authenticated: json['authenticated'] == true,
    );
  }
}
