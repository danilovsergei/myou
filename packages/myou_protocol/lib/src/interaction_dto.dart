enum VideoFeedbackAction {
  notInterested('not_interested'),
  dontRecommendChannel('dont_recommend_channel');

  static final Set<String> apiValues = {for (final v in values) v.apiValue};

  final String apiValue;
  const VideoFeedbackAction(this.apiValue);
}

enum VideoLikeStatus {
  none('none'),
  like('like'),
  dislike('dislike');

  static final Set<String> apiValues = {for (final v in values) v.apiValue};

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

  Map<String, dynamic> toJson() => {
        'videoId': videoId,
        'status': status.apiValue,
        'likeCountText': likeCountText,
        'likedCountText': likedCountText,
        'authenticated': authenticated,
      };

  factory VideoLikeInfo.fromJson(Map<String, dynamic> json) => VideoLikeInfo(
        videoId: (json['videoId'] ?? '').toString().trim(),
        status: VideoLikeStatus.fromApi(json['status']?.toString()),
        likeCountText: (json['likeCountText'] ?? '').toString().trim(),
        likedCountText: (json['likedCountText'] ?? '').toString().trim(),
        authenticated: json['authenticated'] == true,
      );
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

  factory ChannelSubscriptionInfo.fromJson(Map<String, dynamic> json) => ChannelSubscriptionInfo(
        channelId: (json['channelId'] ?? '').toString(),
        subscribed: json['subscribed'] == true,
        authenticated: json['authenticated'] == true,
      );
}
