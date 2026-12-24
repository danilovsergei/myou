import 'dart:async';

import 'channel_feed_checker.dart';
import 'channel_stats_store.dart';
import 'models.dart';
import 'voice_transcriber.dart';

typedef VoiceRecommendationsFetcher = Future<List<RecommendedVideo>> Function({required int limit});
typedef VoiceHistoryWithStatusFetcher = Future<({List<RecommendedVideo> videos, bool isPartial})>
    Function({required int limit});
typedef VoiceSubscribedChannelsFetcher = Future<List<String>> Function({required int limit});
typedef VoiceSubscribedChannelDetailsFetcher = Future<List<ChannelSummary>> Function({
  required int limit,
});

/// Coordinates periodic background sync of subscribed channels, watch history,
/// channel RSS upload checks, and the sanitized voice-search vocabulary list.
class VoiceContextCoordinator {
  static const int subscribedChannelsLimit = 500;
  static const int _historyBackfillLimit = 1000;
  static const int _historyIncrementalLimit = 100;
  static const int _vocabularyMaxTerms = 500;
  static const int _channelFeedCheckLimit = 60;

  final ChannelStatsStore channelStats;
  final VoiceTranscriber? voiceTranscriber;
  final Duration refreshInterval;
  final void Function(String) log;

  VoiceRecommendationsFetcher? subscriptionsFetcher;
  VoiceSubscribedChannelsFetcher? subscribedChannelsFetcher;
  VoiceSubscribedChannelDetailsFetcher? subscribedChannelDetailsFetcher;
  VoiceRecommendationsFetcher? historyFetcher;
  VoiceHistoryWithStatusFetcher? historyWithStatusFetcher;
  ChannelFeedChecker? channelFeedChecker;

  Timer? _refreshTimer;
  Future<void>? _inFlightRefresh;
  Future<void>? _inFlightFeedRefresh;
  bool _stopped = false;
  List<String> _vocabulary = const [];

  VoiceContextCoordinator({
    required this.channelStats,
    required this.voiceTranscriber,
    required this.refreshInterval,
    required this.log,
    this.subscriptionsFetcher,
    this.subscribedChannelsFetcher,
    this.subscribedChannelDetailsFetcher,
    this.historyFetcher,
    this.historyWithStatusFetcher,
    this.channelFeedChecker,
  });

  List<String> get voiceVocabulary => _vocabulary;

  bool get hasAnyStatsFetcher =>
      subscribedChannelDetailsFetcher != null ||
      subscribedChannelsFetcher != null ||
      subscriptionsFetcher != null ||
      historyWithStatusFetcher != null ||
      historyFetcher != null;

  bool get isVoiceVocabularyActive {
    final transcriber = voiceTranscriber;
    return transcriber is VocabularyAwareVoiceTranscriber && transcriber.isConfigured;
  }

  bool get isChannelTrackingActive =>
      isVoiceVocabularyActive || channelStats.storagePath != null;

  bool get shouldRefresh => isChannelTrackingActive && hasAnyStatsFetcher;

  void start() {
    _stopped = false;
    rebuildVocabulary();
    if (shouldRefresh) {
      unawaited(refresh());
      if (refreshInterval > Duration.zero) {
        _refreshTimer = Timer.periodic(refreshInterval, (_) {
          unawaited(refresh());
        });
      }
    }
  }

  void stop() {
    _stopped = true;
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  void recordPassiveChannels(
    Iterable<({String channelId, String name, String avatarUrl})> channels,
  ) {
    if (!isChannelTrackingActive) return;
    channelStats.recordPassiveChannels(channels);
    rebuildVocabulary();
  }

  void rebuildVocabulary() {
    if (channelStats.isEmpty) {
      _vocabulary = const [];
      return;
    }
    final rankedNames = channelStats
        .orderedChannels(limit: _vocabularyMaxTerms)
        .map((c) => c.name);
    _vocabulary = List.unmodifiable(
      GeminiVoiceTranscriber.sanitizeCustomVocabulary(
        rankedNames,
        maxTerms: _vocabularyMaxTerms,
      ),
    );
  }

  Future<void> refresh({bool refreshChannelFeeds = true}) {
    if (_stopped) return Future.value();
    final existing = _inFlightRefresh;
    if (existing != null) return existing;

    final future = _doRefresh(refreshChannelFeeds: refreshChannelFeeds).whenComplete(() {
      _inFlightRefresh = null;
    });
    _inFlightRefresh = future;
    return future;
  }

  Future<void> _doRefresh({required bool refreshChannelFeeds}) async {
    final sw = Stopwatch()..start();
    final isBackfill = !channelStats.historyBackfillCompleted;
    final historyLimit = isBackfill ? _historyBackfillLimit : _historyIncrementalLimit;

    Future<List<ChannelSummary>> fetchSubscribed() async {
      final detailsFetcher = subscribedChannelDetailsFetcher;
      if (detailsFetcher != null) {
        try {
          final channels = await detailsFetcher(limit: subscribedChannelsLimit);
          if (channels.isNotEmpty) {
            return channels;
          }
          log('[VOICE_CTX] Subscribed channel details returned empty; trying fallback');
        } catch (e) {
          log('[VOICE_CTX] Subscribed channel details fetch failed ($e); trying fallback');
        }
      }
      final subChannelsFetcher = subscribedChannelsFetcher;
      if (subChannelsFetcher != null) {
        try {
          final names = await subChannelsFetcher(limit: subscribedChannelsLimit);
          if (names.isNotEmpty) {
            return names.map((name) => ChannelSummary(name: name, isSubscribed: true)).toList();
          }
          log('[VOICE_CTX] Subscribed channels returned empty; trying subscriptions feed fallback');
        } catch (e) {
          log('[VOICE_CTX] Subscribed channels fetch failed ($e); trying subscriptions feed fallback');
        }
      }
      final subsFetcher = subscriptionsFetcher;
      if (subsFetcher != null) {
        try {
          final videos = await subsFetcher(limit: _historyIncrementalLimit);
          return videos
              .map((v) => ChannelSummary(channelId: v.channelId, name: v.channel, isSubscribed: true))
              .toList();
        } catch (e) {
          log('[VOICE_CTX] Subscriptions feed fallback failed ($e)');
        }
      }
      return const [];
    }

    Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistory() async {
      final statusFetcher = historyWithStatusFetcher;
      if (statusFetcher != null) {
        try {
          return await statusFetcher(limit: historyLimit);
        } catch (e) {
          log('[VOICE_CTX] Watch history fetch failed ($e)');
          return (videos: const <RecommendedVideo>[], isPartial: true);
        }
      }
      final hf = historyFetcher;
      if (hf == null) {
        return (videos: const <RecommendedVideo>[], isPartial: false);
      }
      try {
        return (videos: await hf(limit: historyLimit), isPartial: false);
      } catch (e) {
        log('[VOICE_CTX] Watch history fetch failed ($e)');
        return (videos: const <RecommendedVideo>[], isPartial: true);
      }
    }

    final results = await Future.wait([fetchSubscribed(), fetchHistory()]);
    if (_stopped) return;

    final subscribed = results[0] as List<ChannelSummary>;
    final historyResult = results[1] as ({List<RecommendedVideo> videos, bool isPartial});
    final history = historyResult.videos;
    var changed = false;
    if (subscribed.isNotEmpty) {
      channelStats.recordSubscribedChannels(subscribed);
      changed = true;
    }
    if (history.isNotEmpty) {
      channelStats.recordWatchHistory(
        history,
        markBackfillCompleted: isBackfill && !historyResult.isPartial,
      );
      changed = true;
    }
    if (changed) {
      rebuildVocabulary();
      channelStats.save();
    }
    log(
      '[VOICE_CTX] Refreshed channels: ${channelStats.length} tracked, '
      '${_vocabulary.length} in voice vocab '
      '(backfill=$isBackfill, partial=${historyResult.isPartial}, historyFetched=${history.length}) '
      'in ${sw.elapsedMilliseconds}ms',
    );
    if (refreshChannelFeeds) {
      try {
        await refreshChannelNewVideos();
      } catch (e) {
        log('[CHANNEL_FEED] Refresh failed: $e');
      }
    }
  }

  Future<void> refreshChannelNewVideos({bool forceRefresh = false}) {
    final checker = channelFeedChecker;
    if (_stopped || checker == null) return Future.value();
    final existing = _inFlightFeedRefresh;
    if (existing != null) return existing;

    final future = _doRefreshChannelNewVideos(checker, forceRefresh: forceRefresh).whenComplete(() {
      _inFlightFeedRefresh = null;
    });
    _inFlightFeedRefresh = future;
    return future;
  }

  Future<void> _doRefreshChannelNewVideos(
    ChannelFeedChecker checker, {
    required bool forceRefresh,
  }) async {
    final sw = Stopwatch()..start();
    final eligibleIds = channelStats
        .orderedChannels(
          limit: subscribedChannelsLimit,
          prioritizeNew: true,
          excludeHidden: true,
        )
        .where(
          (c) =>
              (c.isPinned || c.watchCount >= 2 || c.isSubscribed) &&
              ChannelFeedChecker.isValidChannelId(c.channelId),
        )
        .take(_channelFeedCheckLimit)
        .map((c) => c.channelId)
        .toList();

    if (eligibleIds.isEmpty) {
      return;
    }

    final feeds = await checker.fetchLatestUploads(eligibleIds, forceRefresh: forceRefresh);
    if (_stopped) return;
    for (final entry in feeds.entries) {
      channelStats.recordRecentUploads(entry.key, entry.value);
    }
    log(
      '[CHANNEL_FEED] Checked ${eligibleIds.length} channels, '
      'updated ${feeds.length} feeds (force=$forceRefresh) in ${sw.elapsedMilliseconds}ms',
    );
  }
}
