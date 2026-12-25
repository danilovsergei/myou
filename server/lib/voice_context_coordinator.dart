import 'dart:async';

import 'package:myou_protocol/myou_protocol.dart';

import 'channel_feed_checker.dart';
import 'channel_stats_store.dart';
import 'http_client_utils.dart';
import 'voice_transcriber.dart';

typedef VoiceRecommendationsFetcher = Future<List<RecommendedVideo>> Function({required int limit});
typedef VoiceHistoryFetcher = Future<({List<RecommendedVideo> videos, bool isPartial})> Function({
  required int limit,
});
typedef VoiceSubscribedChannelsFetcher = Future<List<String>> Function({required int limit});
typedef VoiceSubscribedChannelDetailsFetcher
    = Future<({List<WatchedChannelSummary> channels, bool isPartial})> Function({
  required int limit,
});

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

  final VoiceRecommendationsFetcher? subscriptionsFetcher;
  final VoiceSubscribedChannelsFetcher? subscribedChannelsFetcher;
  final VoiceSubscribedChannelDetailsFetcher? subscribedChannelDetailsFetcher;
  final VoiceHistoryFetcher? historyFetcher;
  final ChannelFeedChecker? channelFeedChecker;

  Timer? _refreshTimer;
  Future<void>? _inFlightRefresh;
  bool _inFlightRefreshIncludesFeeds = false;
  Future<void>? _inFlightFeedRefresh;
  bool _inFlightFeedRefreshForced = false;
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
    this.channelFeedChecker,
  });

  List<String> get voiceVocabulary => _vocabulary;

  bool get hasAnyStatsFetcher =>
      subscribedChannelDetailsFetcher != null ||
      subscribedChannelsFetcher != null ||
      subscriptionsFetcher != null ||
      historyFetcher != null;

  bool get isVoiceVocabularyActive {
    final transcriber = voiceTranscriber;
    return transcriber is VocabularyAwareVoiceTranscriber && transcriber.isConfigured;
  }

  bool get isChannelTrackingActive => isVoiceVocabularyActive || channelStats.storagePath != null;

  bool get shouldRefresh => isChannelTrackingActive && hasAnyStatsFetcher;

  void start() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _lifecycleEpoch++;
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
    _lifecycleEpoch++;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _inFlightRefresh = null;
    _inFlightFeedRefresh = null;
    _inFlightFeedRefreshForced = false;
  }

  void recordPassiveChannels(
    Iterable<({String channelId, String name, String avatarUrl})> channels,
  ) {
    if (!isChannelTrackingActive) return;
    if (channelStats.recordPassiveChannels(channels)) {
      rebuildVocabulary();
    }
  }

  void rebuildVocabulary() {
    if (channelStats.isEmpty) {
      _vocabulary = const [];
      return;
    }
    final rankedNames = channelStats.orderedChannels(limit: _vocabularyMaxTerms).map((c) => c.name);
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
    if (existing != null) {
      if (refreshChannelFeeds && !_inFlightRefreshIncludesFeeds) {
        return existing.then((_) => _stopped ? Future.value() : refreshChannelNewVideos());
      }
      return existing;
    }

    _inFlightRefreshIncludesFeeds = refreshChannelFeeds;
    late final Future<void> future;
    future = _doRefresh(refreshChannelFeeds: refreshChannelFeeds).whenComplete(() {
      if (identical(_inFlightRefresh, future)) {
        _inFlightRefresh = null;
        _inFlightRefreshIncludesFeeds = false;
      }
    });
    _inFlightRefresh = future;
    return future;
  }

  int _lifecycleEpoch = 0;

  Future<void> _doRefresh({required bool refreshChannelFeeds}) async {
    final sw = Stopwatch()..start();
    final epoch = _lifecycleEpoch;
    final subMutationSeq = channelStats.subscriptionMutationSeq;
    final isBackfill = !channelStats.historyBackfillCompleted;
    final historyLimit = isBackfill ? _historyBackfillLimit : _historyIncrementalLimit;

    Future<({List<WatchedChannelSummary> channels, bool authoritative})> fetchSubscribed() async {
      final detailsFetcher = subscribedChannelDetailsFetcher;
      if (detailsFetcher != null) {
        try {
          final result = await detailsFetcher(limit: subscribedChannelsLimit);
          if (result.channels.isNotEmpty) {
            return (channels: result.channels, authoritative: !result.isPartial);
          }
          log('[VOICE_CTX] Subscribed channel details returned empty; trying fallback');
        } catch (e) {
          log(
            '[VOICE_CTX] Subscribed channel details fetch failed (${formatSafeUpstreamError(e)}); '
            'trying fallback',
          );
        }
      }
      final subChannelsFetcher = subscribedChannelsFetcher;
      if (subChannelsFetcher != null) {
        try {
          final names = await subChannelsFetcher(limit: subscribedChannelsLimit);
          if (names.isNotEmpty) {
            return (
              channels: names
                  .map((name) => WatchedChannelSummary(name: name, isSubscribed: true))
                  .toList(),
              authoritative: false,
            );
          }
          log('[VOICE_CTX] Subscribed channels returned empty; trying subscriptions feed fallback');
        } catch (e) {
          log(
            '[VOICE_CTX] Subscribed channels fetch failed (${formatSafeUpstreamError(e)}); '
            'trying subscriptions feed fallback',
          );
        }
      }
      final subsFetcher = subscriptionsFetcher;
      if (subsFetcher != null) {
        try {
          final videos = await subsFetcher(limit: _historyIncrementalLimit);
          return (
            channels: videos
                .map((v) => WatchedChannelSummary(
                    channelId: v.channelId, name: v.channel, isSubscribed: true))
                .toList(),
            authoritative: false,
          );
        } catch (e) {
          log('[VOICE_CTX] Subscriptions feed fallback failed (${formatSafeUpstreamError(e)})');
        }
      }
      return (channels: const <WatchedChannelSummary>[], authoritative: false);
    }

    Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistory() async {
      final hf = historyFetcher;
      if (hf == null) {
        return (videos: const <RecommendedVideo>[], isPartial: false);
      }
      try {
        return await hf(limit: historyLimit);
      } catch (e) {
        log('[VOICE_CTX] Watch history fetch failed (${formatSafeUpstreamError(e)})');
        return (videos: const <RecommendedVideo>[], isPartial: true);
      }
    }

    final (subscribedResult, historyResult) = await (fetchSubscribed(), fetchHistory()).wait;
    if (_stopped || epoch != _lifecycleEpoch) return;

    final history = historyResult.videos;
    var changed = false;
    if (subscribedResult.channels.isNotEmpty) {
      channelStats.recordSubscribedChannels(
        subscribedResult.channels,
        authoritative: subscribedResult.authoritative,
        sinceSubscriptionMutationSeq: subMutationSeq,
      );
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
        log('[CHANNEL_FEED] Refresh failed: ${formatSafeUpstreamError(e)}');
      }
    }
  }

  Future<void> refreshChannelNewVideos({bool forceRefresh = false}) {
    final checker = channelFeedChecker;
    if (_stopped || checker == null) return Future.value();
    final existing = _inFlightFeedRefresh;
    if (existing != null) {
      if (forceRefresh && !_inFlightFeedRefreshForced) {
        return existing.then(
          (_) => _stopped ? Future.value() : refreshChannelNewVideos(forceRefresh: true),
        );
      }
      return existing;
    }

    _inFlightFeedRefreshForced = forceRefresh;
    late final Future<void> future;
    future = _doRefreshChannelNewVideos(checker, forceRefresh: forceRefresh).whenComplete(() {
      if (identical(_inFlightFeedRefresh, future)) {
        _inFlightFeedRefresh = null;
        _inFlightFeedRefreshForced = false;
      }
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

    final epoch = _lifecycleEpoch;
    final feeds = await checker.fetchLatestUploads(eligibleIds, forceRefresh: forceRefresh);
    if (_stopped || epoch != _lifecycleEpoch) return;
    for (final entry in feeds.entries) {
      channelStats.recordRecentUploads(entry.key, entry.value);
    }
    log(
      '[CHANNEL_FEED] Checked ${eligibleIds.length} channels, '
      'updated ${feeds.length} feeds (force=$forceRefresh) in ${sw.elapsedMilliseconds}ms',
    );
  }
}
