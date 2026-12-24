import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';

/// Shared configurable [ProxyClient] fake for client widget/unit tests.
class FakeProxyClient extends ProxyClient {
  Future<ResolvedStreamData> Function(String videoId, bool refresh)? onResolve;
  Future<List<RecommendedVideo>> Function(String videoId, int limit, bool refresh)? onRelated;
  Future<ChannelVideosData> Function(String channelId, int limit, bool refresh)? onChannelVideos;
  Future<PlaylistVideosData> Function(String playlistId, int limit, bool refresh)? onPlaylistVideos;
  Future<List<RecommendedVideo>> Function(int limit, bool refresh)? onRecommendations;
  Future<ChannelSubscriptionInfo> Function(String channelId, bool refresh)? onFetchSubscription;
  Future<void> Function(
    String channelId,
    bool subscribed,
    String channelName,
    String avatarUrl,
  )? onSetSubscription;

  FakeProxyClient({
    super.baseUrl = 'http://127.0.0.1:8090',
    this.onResolve,
    this.onRelated,
    this.onChannelVideos,
    this.onPlaylistVideos,
    this.onRecommendations,
    this.onFetchSubscription,
    this.onSetSubscription,
  }) : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (onResolve != null) return onResolve!(videoId, refresh);
    return super.resolveVideo(videoId, refresh: refresh);
  }

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 15,
    bool refresh = false,
  }) async {
    if (onRelated != null) return onRelated!(videoId, limit, refresh);
    return const [];
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    if (onChannelVideos != null) return onChannelVideos!(channelId, limit, refresh);
    return ChannelVideosData(channelId: channelId, channelName: '', avatarUrl: '', videos: const []);
  }

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    if (onPlaylistVideos != null) return onPlaylistVideos!(playlistId, limit, refresh);
    return super.fetchPlaylistVideos(playlistId, limit: limit, refresh: refresh);
  }

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    if (onRecommendations != null) return onRecommendations!(limit, refresh);
    return const [];
  }

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool refresh = false,
  }) async {
    if (onFetchSubscription != null) return onFetchSubscription!(channelId, refresh);
    return const ChannelSubscriptionInfo(channelId: '', subscribed: false, authenticated: false);
  }

  @override
  Future<void> setChannelSubscription({
    required String channelId,
    required bool subscribed,
    String channelName = '',
    String avatarUrl = '',
  }) async {
    if (onSetSubscription != null) {
      await onSetSubscription!(channelId, subscribed, channelName, avatarUrl);
    }
  }
}
