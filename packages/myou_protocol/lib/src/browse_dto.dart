import 'video_dto.dart';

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

  factory ChannelVideosData.fromJson(Map<String, dynamic> json) {
    final rawVideos = json['videos'] is List ? json['videos'] as List<dynamic> : const [];
    return ChannelVideosData(
      channelId: (json['channelId'] ?? '').toString(),
      channelName: (json['channelName'] ?? '').toString(),
      avatarUrl: (json['avatarUrl'] ?? '').toString(),
      videos: rawVideos.whereType<Map<String, dynamic>>().map(RecommendedVideo.fromJson).toList(),
    );
  }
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

  Map<String, dynamic> toJson() => {
        'playlistId': playlistId,
        'title': title,
        'subtitle': subtitle,
        'videos': videos.map((v) => v.toJson()).toList(),
      };

  factory PlaylistVideosData.fromJson(Map<String, dynamic> json) {
    final rawVideos = json['videos'] is List ? json['videos'] as List<dynamic> : const [];
    return PlaylistVideosData(
      playlistId: (json['playlistId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      subtitle: (json['subtitle'] ?? '').toString(),
      videos: rawVideos.whereType<Map<String, dynamic>>().map(RecommendedVideo.fromJson).toList(),
    );
  }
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

  factory WatchedChannelSummary.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final avatarUrl = rawAvatar.startsWith('//') ? 'https:$rawAvatar' : rawAvatar;
    final lastRaw = json['lastWatchedAt'];
    final latestRaw = json['latestUploadAt'];
    final rawNewCount = json['newVideoCount'] is num ? (json['newVideoCount'] as num).toInt() : 0;
    final newVideoCount = rawNewCount < 0 ? 0 : rawNewCount;
    final rawWatchCount = json['watchCount'] is num ? (json['watchCount'] as num).toInt() : 0;
    final watchCount = rawWatchCount < 0 ? 0 : rawWatchCount;
    return WatchedChannelSummary(
      channelId: (json['channelId'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      avatarUrl: avatarUrl,
      isSubscribed: json['isSubscribed'] == true,
      watchCount: watchCount,
      lastWatchedAt: lastRaw is String ? DateTime.tryParse(lastRaw) : null,
      hasNewVideos: json['hasNewVideos'] == true && newVideoCount > 0,
      newVideoCount: newVideoCount,
      latestUploadAt: latestRaw is String ? DateTime.tryParse(latestRaw) : null,
      isPinned: json['isPinned'] == true,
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

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'name': name,
        'avatarUrl': avatarUrl,
        'handle': handle,
        'subscriberCount': subscriberCount,
        'description': description,
      };

  factory SearchChannel.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final avatarUrl = rawAvatar.startsWith('//') ? 'https:$rawAvatar' : rawAvatar;
    return SearchChannel(
      channelId: (json['channelId'] ?? '').toString().trim(),
      name: (json['name'] ?? '').toString().trim(),
      avatarUrl: avatarUrl,
      handle: (json['handle'] ?? '').toString().trim(),
      subscriberCount:
          json['subscriberCount'] is num ? (json['subscriberCount'] as num).toInt() : null,
      description: (json['description'] ?? '').toString().trim(),
    );
  }

  static String _formatCompact(double value, String suffix) {
    final formatted = value.toStringAsFixed(1);
    final trimmed =
        formatted.endsWith('.0') ? formatted.substring(0, formatted.length - 2) : formatted;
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
