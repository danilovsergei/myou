/// Data models returned by the Myou streaming proxy API.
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

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'channel': channel,
        'channelId': channelId,
        'thumbnailUrl': thumbnailUrl,
        'durationSeconds': durationSeconds,
        'durationText': durationText,
        'isLive': isLive,
        'uploadTimestamp': uploadTimestamp,
        'uploadDate': uploadDate,
        'watchedPercent': watchedPercent,
        'resumePositionSeconds': resumePositionSeconds,
        'canMarkNotInterested': canMarkNotInterested,
        'canDontRecommendChannel': canDontRecommendChannel,
      };
}

class ProxiedVideoStream {
  final int height;
  final String formatId;
  final String url;
  final bool hasAudio;

  const ProxiedVideoStream({
    required this.height,
    required this.formatId,
    required this.url,
    this.hasAudio = false,
  });

  Map<String, dynamic> toJson() => {
        'height': height,
        'formatId': formatId,
        'url': url,
        'hasAudio': hasAudio,
      };
}

class ProxiedAudioTrack {
  final String formatId;
  final String language;
  final String label;
  final String url;
  final bool isOriginal;

  const ProxiedAudioTrack({
    required this.formatId,
    required this.language,
    required this.label,
    required this.url,
    this.isOriginal = false,
  });

  Map<String, dynamic> toJson() => {
        'formatId': formatId,
        'language': language,
        'label': label,
        'url': url,
        'isOriginal': isOriginal,
      };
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

  Map<String, dynamic> toJson() => {
        'title': title,
        'startSeconds': startSeconds,
        'endSeconds': endSeconds,
      };
}

class ResolvedManifestStreams {
  final String youtubeId;
  final bool isLive;
  final int? durationSeconds;
  final String title;
  final String channel;
  final String channelId;
  final String description;
  final String uploadDate;
  final List<ProxiedVideoStream> videoStreams;
  final String audioUrl;
  final List<ProxiedAudioTrack> audioTracks;
  final List<VideoChapter> chapters;

  const ResolvedManifestStreams({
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

  Map<String, dynamic> toJson() => {
        'youtubeId': youtubeId,
        'isLive': isLive,
        'durationSeconds': durationSeconds,
        'title': title,
        'channel': channel,
        'channelId': channelId,
        'description': description,
        'uploadDate': uploadDate,
        'videoStreams': videoStreams.map((s) => s.toJson()).toList(),
        'audioUrl': audioUrl,
        'audioTracks': audioTracks.map((a) => a.toJson()).toList(),
        'chapters': chapters.map((c) => c.toJson()).toList(),
      };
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

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'channelName': channelName,
        'avatarUrl': avatarUrl,
        'videos': videos.map((v) => v.toJson()).toList(),
      };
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

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'subtitle': subtitle,
        'thumbnailUrl': thumbnailUrl,
        'videoCountText': videoCountText,
      };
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

  Map<String, dynamic> toJson() => {
        'playlistId': playlistId,
        'title': title,
        'subtitle': subtitle,
        'videos': videos.map((v) => v.toJson()).toList(),
      };
}

class ChannelSummary {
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

  const ChannelSummary({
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

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'name': name,
        'avatarUrl': avatarUrl,
        'isSubscribed': isSubscribed,
        'watchCount': watchCount,
        'lastWatchedAt': lastWatchedAt?.toUtc().toIso8601String(),
        'hasNewVideos': hasNewVideos,
        'newVideoCount': newVideoCount,
        'latestUploadAt': latestUploadAt?.toUtc().toIso8601String(),
        'isPinned': isPinned,
      };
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

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'name': name,
        'avatarUrl': avatarUrl,
        'handle': handle,
        'subscriberCount': subscriberCount,
        'description': description,
      };
}

class SearchResultsData {
  final List<SearchChannel> channels;
  final List<RecommendedVideo> videos;

  const SearchResultsData({
    this.channels = const [],
    this.videos = const [],
  });
}

class VideoLikeInfo {
  final String videoId;
  final String status; // 'like' | 'dislike' | 'none'
  final String likeCountText;
  final String likedCountText;
  final bool authenticated;

  const VideoLikeInfo({
    required this.videoId,
    this.status = 'none',
    this.likeCountText = '',
    this.likedCountText = '',
    this.authenticated = false,
  });

  VideoLikeInfo copyWith({
    String? status,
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

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'status': status,
        'likeCountText': likeCountText,
        'likedCountText': likedCountText,
        'authenticated': authenticated,
      };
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

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'subscribed': subscribed,
        'authenticated': authenticated,
      };
}
