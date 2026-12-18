/// Data models returned by the Myou streaming proxy API.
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

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'channel': channel,
        'thumbnailUrl': thumbnailUrl,
        'durationSeconds': durationSeconds,
        'durationText': durationText,
        'isLive': isLive,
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

class ResolvedManifestStreams {
  final String youtubeId;
  final bool isLive;
  final int? durationSeconds;
  final List<ProxiedVideoStream> videoStreams;
  final String audioUrl;

  const ResolvedManifestStreams({
    required this.youtubeId,
    required this.isLive,
    required this.durationSeconds,
    required this.videoStreams,
    required this.audioUrl,
  });

  Map<String, dynamic> toJson() => {
        'youtubeId': youtubeId,
        'isLive': isLive,
        'durationSeconds': durationSeconds,
        'videoStreams': videoStreams.map((s) => s.toJson()).toList(),
        'audioUrl': audioUrl,
      };
}
