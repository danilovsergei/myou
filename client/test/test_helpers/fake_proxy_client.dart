import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/proxy_client.dart';

/// Shared configurable [ProxyClient] fake for client widget and unit tests.
class FakeProxyClient extends ProxyClient {
  Future<bool> Function(Duration timeout)? onCheckHealth;
  Future<ResolvedStreamData> Function(String videoId, bool refresh)? onResolve;
  Future<ChannelVideosData> Function(String channelId, int limit, bool refresh)? onChannelVideos;
  Future<List<PlaylistSummary>> Function(int limit, bool refresh)? onPlaylists;
  Future<PlaylistVideosData> Function(String playlistId, int limit, bool refresh)? onPlaylistVideos;
  Future<List<RecommendedVideo>> Function(int limit, bool refresh)? onRecommendations;
  Future<List<RecommendedVideo>> Function(int limit, bool refresh)? onHistory;
  Future<List<RecommendedVideo>> Function(int limit, bool refresh)? onSubscriptions;
  Future<SearchResults> Function(String query, int limit, bool refresh)? onSearch;
  Future<List<RecommendedVideo>> Function(String videoId, int limit, bool refresh)? onRelatedVideos;
  Future<String> Function(Uint8List audioBytes, String mimeType)? onTranscribe;
  Future<void> Function(String videoId, Map<String, dynamic> payload)? onReportWatchProgress;
  Future<void> Function(String videoId, VideoLikeStatus status)? onSetVideoLikeStatus;

  FakeProxyClient({
    super.baseUrl = 'http://127.0.0.1:8090',
    http.Client? httpClient,
    this.onCheckHealth,
    this.onResolve,
    this.onChannelVideos,
    this.onPlaylists,
    this.onPlaylistVideos,
    this.onRecommendations,
    this.onHistory,
    this.onSubscriptions,
    this.onSearch,
    this.onRelatedVideos,
    this.onTranscribe,
    this.onReportWatchProgress,
    this.onSetVideoLikeStatus,
  }) : super(httpClient: httpClient ?? MockClient((_) async => http.Response('{}', 200)));

  factory FakeProxyClient.resolving(ResolvedStreamData resolved) =>
      FakeProxyClient(onResolve: (_, _) async => resolved);

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3), int? maxRetries}) async {
    if (onCheckHealth != null) return onCheckHealth!(timeout);
    return super.checkHealth(timeout: timeout, maxRetries: maxRetries);
  }

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (onResolve != null) return onResolve!(videoId, refresh);
    return super.resolveVideo(videoId, refresh: refresh);
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    if (onChannelVideos != null) return onChannelVideos!(channelId, limit, refresh);
    return ChannelVideosData(
      channelId: channelId,
      channelName: '',
      avatarUrl: '',
      videos: const [],
    );
  }

  @override
  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50, bool refresh = false}) async {
    if (onPlaylists != null) return onPlaylists!(limit, refresh);
    return const [];
  }

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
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
  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, bool refresh = false}) async {
    if (onHistory != null) return onHistory!(limit, refresh);
    return const [];
  }

  @override
  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30, bool refresh = false}) async {
    if (onSubscriptions != null) return onSubscriptions!(limit, refresh);
    return const [];
  }

  @override
  Future<String> transcribeAudio(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    Duration timeout = const Duration(seconds: 20),
  }) async {
    if (onTranscribe != null) return onTranscribe!(audioBytes, mimeType);
    return '';
  }

  @override
  Future<SearchResults> search(String query, {int limit = 30, bool refresh = false}) async {
    if (onSearch != null) return onSearch!(query, limit, refresh);
    return const SearchResults();
  }

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async {
    if (onRelatedVideos != null) return onRelatedVideos!(videoId, limit, refresh);
    return const [];
  }

  @override
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (onReportWatchProgress != null) return onReportWatchProgress!(videoId, payload);
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) async {
    if (onSetVideoLikeStatus != null) return onSetVideoLikeStatus!(videoId, status);
    return super.setVideoLikeStatus(videoId, status);
  }
}
