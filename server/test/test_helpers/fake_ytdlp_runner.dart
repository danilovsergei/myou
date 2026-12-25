import 'dart:async';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/ytdlp_runner.dart';

/// Shared configurable [YtDlpRunner] fake for server unit/integration tests.
class FakeYtDlpRunner implements YtDlpRunner {
  int recommendationsCalls = 0;
  int manifestCalls = 0;
  int? lastLimit;
  List<RecommendedVideo> recommendations;
  FutureOr<Map<String, dynamic>> Function(String videoId, int callIndex)? manifestBuilder;

  FakeYtDlpRunner({
    this.recommendations = const [],
    this.manifestBuilder,
  });

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    recommendationsCalls++;
    lastLimit = limit;
    return recommendations;
  }

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    manifestCalls++;
    if (manifestBuilder != null) {
      return await manifestBuilder!(videoId, manifestCalls);
    }
    return {'id': videoId, 'title': 'Stub Video', 'formats': const []};
  }
}

/// Configurable [FakeYtDlpRunner] implementing [ChannelVideosRunner].
class FakeChannelVideosRunner extends FakeYtDlpRunner implements ChannelVideosRunner {
  int channelCalls = 0;
  String? lastChannelId;
  int? lastChannelLimit;
  final List<String> requestedChannelIds = [];
  Future<ChannelVideosData> Function(String channelId, int limit)? onFetchChannelVideos;

  FakeChannelVideosRunner({
    super.recommendations,
    super.manifestBuilder,
    this.onFetchChannelVideos,
  });

  @override
  Future<ChannelVideosData> fetchChannelVideos(String channelId, {int limit = 30}) async {
    channelCalls++;
    lastChannelId = channelId;
    lastChannelLimit = limit;
    requestedChannelIds.add(channelId);
    if (onFetchChannelVideos != null) {
      return onFetchChannelVideos!(channelId, limit);
    }
    return ChannelVideosData(
      channelId: channelId,
      channelName: 'Channel $channelId',
      avatarUrl: '',
      videos: const [],
    );
  }
}

/// Configurable [FakeYtDlpRunner] implementing [SearchVideosRunner].
class FakeSearchVideosRunner extends FakeYtDlpRunner implements SearchVideosRunner {
  int searchCalls = 0;
  int? lastSearchLimit;
  Future<List<RecommendedVideo>> Function(String query, int limit)? onSearchVideos;

  FakeSearchVideosRunner({
    super.recommendations,
    super.manifestBuilder,
    this.onSearchVideos,
  });

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async {
    searchCalls++;
    lastSearchLimit = limit;
    if (onSearchVideos != null) {
      return onSearchVideos!(query, limit);
    }
    return const [];
  }
}

/// Configurable [FakeYtDlpRunner] implementing [RichSearchRunner].
class FakeRichSearchRunner extends FakeYtDlpRunner implements RichSearchRunner {
  int richCalls = 0;
  SearchResults results;

  FakeRichSearchRunner({
    super.recommendations,
    super.manifestBuilder,
    this.results = const SearchResults(channels: [], videos: []),
  });

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async {
    return (await searchAll(query, limit: limit)).videos;
  }

  @override
  Future<SearchResults> searchAll(String query, {int limit = 30}) async {
    richCalls++;
    return results;
  }
}
