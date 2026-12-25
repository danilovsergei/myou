import 'package:myou_protocol/myou_protocol.dart';

import 'channel_feed_checker.dart';
import 'innertube_client.dart';
import 'log_uploader.dart';
import 'voice_context_coordinator.dart';
import 'voice_transcriber.dart';
import 'watch_progress_reporter.dart';
import 'ytdlp_runner.dart';

const String kDesktopUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

typedef PlaylistsFetcher = Future<List<PlaylistSummary>> Function({required int limit});
typedef PlaylistVideosFetcher = Future<PlaylistVideosData> Function(
  String playlistId, {
  required int limit,
});

/// Upstream streaming, chunking, and retry settings for [StreamProxyHandler].
class StreamProxyConfig {
  final Duration transientRetryDelay;
  final Duration chunkRetryDelay;
  final Set<String> extraAllowedUpstreamHosts;
  final int streamChunkBytes;
  final Duration upstreamConnectTimeout;
  final Duration upstreamReadTimeout;
  final int maxStreamChunkRetries;

  const StreamProxyConfig({
    this.transientRetryDelay = const Duration(milliseconds: 1750),
    this.chunkRetryDelay = const Duration(milliseconds: 50),
    this.extraAllowedUpstreamHosts = const {},
    this.streamChunkBytes = 4 * 1024 * 1024,
    this.upstreamConnectTimeout = const Duration(seconds: 8),
    this.upstreamReadTimeout = const Duration(seconds: 7),
    this.maxStreamChunkRetries = 3,
  });
}

/// Runtime network, polling, and storage settings for [MyouProxyServer].
class MyouServerConfig {
  final int httpPort;
  final int udpPort;
  final int defaultRecommendationsLimit;
  final Duration voiceContextRefreshInterval;
  final String? channelStatsPath;
  final Duration bodyReadTimeout;
  final List<String>? binDirs;
  final StreamProxyConfig stream;

  const MyouServerConfig({
    this.httpPort = 8090,
    this.udpPort = 8091,
    this.defaultRecommendationsLimit = 30,
    this.voiceContextRefreshInterval = const Duration(hours: 1),
    this.bodyReadTimeout = const Duration(seconds: 15),
    this.channelStatsPath,
    this.binDirs,
    this.stream = const StreamProxyConfig(),
  });
}

/// Authenticated Innertube browse fetchers wired into [MyouProxyServer] and [VoiceContextCoordinator].
class MyouBrowseFetchers {
  final VoiceRecommendationsFetcher? recommendations;
  final VoiceRecommendationsFetcher? subscriptions;
  final VoiceSubscribedChannelsFetcher? subscribedChannels;
  final VoiceSubscribedChannelDetailsFetcher? subscribedChannelDetails;
  final VoiceRecommendationsFetcher? history;
  final PlaylistsFetcher? playlists;
  final PlaylistVideosFetcher? playlistVideos;

  const MyouBrowseFetchers({
    this.recommendations,
    this.subscriptions,
    this.subscribedChannels,
    this.subscribedChannelDetails,
    this.history,
    this.playlists,
    this.playlistVideos,
  });
}

/// Collaborator dependencies injected into [MyouProxyServer].
class MyouServerDeps {
  final YtDlpRunner? runner;
  final ChannelVideosRunner? channel;
  final SearchVideosRunner? search;
  final RelatedVideosRunner? related;
  final VideoLikeRunner? videoLike;
  final VideoFeedbackRunner? videoFeedback;
  final ChannelSubscriptionRunner? channelSubscription;
  final MyouBrowseFetchers browse;
  final WatchProgressReporter? watchProgressReporter;
  final LogUploader? logUploader;
  final VoiceTranscriber? voiceTranscriber;
  final ChannelFeedChecker? channelFeedChecker;

  const MyouServerDeps({
    this.runner,
    this.channel,
    this.search,
    this.related,
    this.videoLike,
    this.videoFeedback,
    this.channelSubscription,
    this.browse = const MyouBrowseFetchers(),
    this.watchProgressReporter,
    this.logUploader,
    this.voiceTranscriber,
    this.channelFeedChecker,
  });
}
