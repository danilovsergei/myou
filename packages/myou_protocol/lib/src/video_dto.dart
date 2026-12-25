import 'subtitle_dto.dart';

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

  factory RecommendedVideo.fromJson(Map<String, dynamic> json) {
    final rawPercent =
        json['watchedPercent'] is num ? (json['watchedPercent'] as num).round() : null;
    final watchedPercent = (rawPercent != null && rawPercent > 0) ? rawPercent.clamp(1, 100) : null;
    final rawResume = json['resumePositionSeconds'] is num
        ? (json['resumePositionSeconds'] as num).round()
        : null;
    final resumePositionSeconds = (rawResume != null && rawResume > 0) ? rawResume : null;
    return RecommendedVideo(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      channel: (json['channel'] ?? 'YouTube').toString(),
      channelId: (json['channelId'] ?? '').toString(),
      thumbnailUrl: (json['thumbnailUrl'] ?? '').toString(),
      durationSeconds:
          json['durationSeconds'] is num ? (json['durationSeconds'] as num).toInt() : null,
      durationText: (json['durationText'] ?? '').toString(),
      isLive: json['isLive'] == true,
      uploadTimestamp:
          json['uploadTimestamp'] is num ? (json['uploadTimestamp'] as num).toInt() : null,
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

  Map<String, dynamic> toJson() => {
        'height': height,
        'formatId': formatId,
        'url': url,
        'hasAudio': hasAudio,
      };

  factory VideoStreamOption.fromJson(Map<String, dynamic> json) {
    return VideoStreamOption(
      height: json['height'] is num ? (json['height'] as num).toInt() : 0,
      formatId: (json['formatId'] ?? '').toString(),
      url: (json['url'] ?? '').toString(),
      hasAudio: json['hasAudio'] == true,
    );
  }
}

class AudioTrackOption {
  static final RegExp _langSplitRe = RegExp(r'[-_]');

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
    final primary = trimmed.split(_langSplitRe).first.toUpperCase();
    return primary.length > 3 ? primary.substring(0, 3) : primary;
  }

  Map<String, dynamic> toJson() => {
        'formatId': formatId,
        'language': language,
        'label': label,
        'url': url,
        'isOriginal': isOriginal,
      };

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

  Map<String, dynamic> toJson() => {
        'title': title,
        'startSeconds': startSeconds,
        'endSeconds': endSeconds,
      };

  factory VideoChapter.fromJson(Map<String, dynamic> json) {
    final rawStart = json['startSeconds'] is num ? (json['startSeconds'] as num).toInt() : -1;
    final rawEnd = json['endSeconds'] is num ? (json['endSeconds'] as num).toInt() : null;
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
  final List<SubtitleTrackOption> subtitleTracks;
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
    this.subtitleTracks = const [],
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
        'subtitleTracks': subtitleTracks.map((s) => s.toJson()).toList(),
        'chapters': chapters.map((c) => c.toJson()).toList(),
      };

  factory ResolvedStreamData.fromJson(Map<String, dynamic> json) {
    final rawStreams =
        json['videoStreams'] is List ? json['videoStreams'] as List<dynamic> : const [];
    final rawAudioTracks =
        json['audioTracks'] is List ? json['audioTracks'] as List<dynamic> : const [];
    final rawSubtitleTracks =
        json['subtitleTracks'] is List ? json['subtitleTracks'] as List<dynamic> : const [];
    final rawChapters = json['chapters'] is List ? json['chapters'] as List<dynamic> : const [];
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
      durationSeconds:
          json['durationSeconds'] is num ? (json['durationSeconds'] as num).toInt() : null,
      title: (json['title'] ?? '').toString(),
      channel: (json['channel'] ?? '').toString(),
      channelId: (json['channelId'] ?? '').toString(),
      description: (json['description'] ?? '').toString(),
      uploadDate: (json['uploadDate'] ?? '').toString(),
      videoStreams:
          rawStreams.whereType<Map<String, dynamic>>().map(VideoStreamOption.fromJson).toList(),
      audioUrl: (json['audioUrl'] ?? '').toString(),
      audioTracks:
          rawAudioTracks.whereType<Map<String, dynamic>>().map(AudioTrackOption.fromJson).toList(),
      subtitleTracks: rawSubtitleTracks
          .whereType<Map<String, dynamic>>()
          .map(SubtitleTrackOption.fromJson)
          .toList(),
      chapters: dedupedChapters,
    );
  }
}
