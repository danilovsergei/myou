class RecommendedVideo {
  final String id;
  final String title;
  final String channel;
  final String thumbnailUrl;
  final int? durationSeconds;
  final String durationText;
  final bool isLive;

  const RecommendedVideo({
    required this.id,
    required this.title,
    required this.channel,
    required this.thumbnailUrl,
    required this.durationSeconds,
    required this.durationText,
    this.isLive = false,
  });

  factory RecommendedVideo.fromJson(Map<String, dynamic> json) {
    return RecommendedVideo(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      channel: (json['channel'] ?? 'YouTube').toString(),
      thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
      durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
      durationText: (json['durationText'] ?? '').toString(),
      isLive: json['isLive'] == true,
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

class ResolvedStreamData {
  final String youtubeId;
  final bool isLive;
  final int? durationSeconds;
  final List<VideoStreamOption> videoStreams;
  final String audioUrl;

  const ResolvedStreamData({
    required this.youtubeId,
    required this.isLive,
    required this.durationSeconds,
    required this.videoStreams,
    required this.audioUrl,
  });

  factory ResolvedStreamData.fromJson(Map<String, dynamic> json) {
    final rawStreams = (json['videoStreams'] as List<dynamic>?) ?? const [];
    return ResolvedStreamData(
      youtubeId: (json['youtubeId'] ?? '').toString(),
      isLive: json['isLive'] == true,
      durationSeconds: (json['durationSeconds'] as num?)?.toInt(),
      videoStreams: rawStreams
          .whereType<Map<String, dynamic>>()
          .map(VideoStreamOption.fromJson)
          .toList(),
      audioUrl: (json['audioUrl'] ?? '').toString(),
    );
  }
}
