import 'dart:async';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import 'browse_cache.dart';
import 'innertube_auth.dart';
import 'innertube_browse_client.dart';
import 'innertube_item_parsers.dart';
import 'innertube_parsers.dart';
import 'innertube_transport.dart';

/// Interface for runners that fetch related / "Up Next" videos for a specific video ID.
abstract interface class RelatedVideosRunner {
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20});
}

/// Interface for reading and updating a user's YouTube like/dislike state for a video.
abstract interface class VideoLikeRunner {
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId);
  Future<void> setVideoLikeStatus(String videoId, String status);
}

/// Interface for submitting Home feed feedback actions ("Not interested" / "Don't recommend channel").
abstract interface class VideoFeedbackRunner {
  Future<void> submitVideoFeedback(String videoId, String action);
}

/// Interface for reading and updating a user's subscription state for a YouTube channel.
abstract interface class ChannelSubscriptionRunner {
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  });

  Future<void> setChannelSubscription(String channelId, {required bool subscribed});
}

typedef _SubscriptionCacheData = ({
  ChannelSubscriptionInfo info,
  String subscribeParams,
  String unsubscribeParams,
});

/// Fetches related ("Up Next") videos and authenticated browse feeds directly
/// from YouTube Innertube APIs (`/youtubei/v1/next`, `/youtubei/v1/browse`).
class InnertubeClient
    implements
        RelatedVideosRunner,
        VideoLikeRunner,
        VideoFeedbackRunner,
        ChannelSubscriptionRunner {
  static const String _nextUrl = 'https://www.youtube.com/youtubei/v1/next?prettyPrint=false';
  static const String _subscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false';
  static const String _unsubscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/unsubscribe?prettyPrint=false';
  static const Duration _subscriptionInfoTtl = Duration(minutes: 2);
  static const int _maxSubscriptionCacheEntries = 64;
  static const String _feedbackUrl =
      'https://www.youtube.com/youtubei/v1/feedback?prettyPrint=false';
  static const int _maxFeedbackTokenEntries = 256;
  static const String _likeUrl = 'https://www.youtube.com/youtubei/v1/like/like?prettyPrint=false';
  static const String _dislikeUrl =
      'https://www.youtube.com/youtubei/v1/like/dislike?prettyPrint=false';
  static const String _removeLikeUrl =
      'https://www.youtube.com/youtubei/v1/like/removelike?prettyPrint=false';
  static const Duration _likeInfoTtl = Duration(minutes: 2);
  static const int _maxLikeCacheEntries = 64;

  final InnertubeTransport _transport;
  late final InnertubeBrowseClient browse;
  final BoundedTtlMap<String, VideoLikeInfo> _likeInfoCache =
      BoundedTtlMap(maxEntries: _maxLikeCacheEntries);
  final Map<String, int> _likeMutationGen = {};
  final Map<String, Future<void>> _likeMutationQueues = {};
  int _likeMutationFloor = 0;
  final BoundedTtlMap<String, _SubscriptionCacheData> _subscriptionInfoCache =
      BoundedTtlMap(maxEntries: _maxSubscriptionCacheEntries);
  final Map<String, int> _subscriptionMutationGen = {};
  final Map<String, Future<void>> _subscriptionMutationQueues = {};
  int _subscriptionMutationFloor = 0;

  Future<void> _serializeKeyedMutation(
    Map<String, Future<void>> queues,
    String key,
    Future<void> Function() action,
  ) {
    final prev = queues[key] ?? Future<void>.value();
    late final Future<void> current;
    current = prev.catchError((_) {}).then((_) => action());
    queues[key] = current;
    return current.whenComplete(() {
      if (identical(queues[key], current)) {
        queues.remove(key);
      }
    });
  }

  final Map<String, VideoFeedbackTokens> _feedbackTokens = {};
  int _mutationSeq = 0;

  InnertubeClient({
    YouTubeCookieProvider? cookieProvider,
    InnertubePostTransport? transport,
    HttpClient? httpClient,
    void Function(String)? logger,
    Duration timeout = const Duration(seconds: 10),
  }) : _transport = InnertubeTransport(
          cookieProvider: cookieProvider,
          transport: transport,
          httpClient: httpClient,
          logger: logger,
          timeout: timeout,
        ) {
    browse = InnertubeBrowseClient(
      transport: _transport,
      onFeedbackTokens: _cacheFeedbackTokens,
    );
  }

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20}) async {
    final safeLimit = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    final provider = _transport.cookieProvider;
    if (provider != null) {
      final snapshot = await provider.getCookies();
      if (snapshot != null && snapshot.cookieHeader.isNotEmpty) {
        try {
          final authed = await _transport.withAuthRetry(
            logTag: 'RELATED',
            cookies: snapshot,
            action: (s) => _attemptFetch(videoId, limit: safeLimit, cookies: s),
            onAuthFailure: (_) async => const <RecommendedVideo>[],
          );
          if (authed.isNotEmpty) {
            return authed;
          }
          _transport.logger?.call(
              '[RELATED] Authenticated /next returned empty for $videoId; falling back to cookieless');
        } catch (e) {
          _transport.logger?.call(
              '[RELATED] Authenticated /next failed for $videoId ($e); falling back to cookieless');
        }
      }
    }

    return _attemptFetch(videoId, limit: safeLimit);
  }

  int _bumpBoundedGen(Map<String, int> genMap, String key,
      {required int maxEntries, required bool isLike}) {
    final next = ++_mutationSeq;
    genMap.remove(key);
    while (genMap.length >= maxEntries) {
      final oldestKey = genMap.keys.first;
      final evictedGen = genMap.remove(oldestKey) ?? 0;
      if (isLike) {
        if (evictedGen > _likeMutationFloor) _likeMutationFloor = evictedGen;
      } else {
        if (evictedGen > _subscriptionMutationFloor) _subscriptionMutationFloor = evictedGen;
      }
    }
    genMap[key] = next;
    return next;
  }

  bool _isGenCurrent(Map<String, int> genMap, String key, int readSeq, int floor) {
    final current = genMap[key];
    if (current != null) return current <= readSeq;
    return readSeq >= floor;
  }

  Future<List<RecommendedVideo>> _attemptFetch(
    String videoId, {
    required int limit,
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/watch?v=$videoId',
      cookies: cookies,
    );
    final readSeq = _mutationSeq;
    final decoded = (await _transport.postEndpointJson(
      uri: Uri.parse(_nextUrl),
      headers: headers,
      payload: {'videoId': videoId, 'context': InnertubeTransport.clientContext},
      logTag: 'RELATED',
      contextLabel: 'Innertube /next for $videoId (auth=${cookies != null})',
      checkAuth: cookies != null,
    ))!;
    if (cookies != null) {
      _maybeCacheLikeInfo(
        InnertubeParsers.parseLikeInfoFromNextResponse(
          decoded,
          videoId: videoId,
          authenticated: true,
        ),
        readSeq: readSeq,
      );
    }
    return InnertubeParsers.parseNextResponse(decoded, excludeVideoId: videoId, limit: limit);
  }

  void _maybeCacheLikeInfo(VideoLikeInfo info, {required int readSeq}) {
    if (!_isGenCurrent(_likeMutationGen, info.videoId, readSeq, _likeMutationFloor)) return;
    if (info.likeCountText.isEmpty && info.status == VideoLikeStatus.none) return;
    _cacheLikeInfo(info);
  }

  void _cacheLikeInfo(VideoLikeInfo info) => _likeInfoCache.put(
        info.videoId,
        info,
        _likeInfoTtl,
      );

  Future<VideoLikeInfo> _fetchLikeStatusOnce(
    String videoId, {
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/watch?v=$videoId',
      cookies: cookies,
    );
    final readSeq = _mutationSeq;
    final decoded = (await _transport.postEndpointJson(
      uri: Uri.parse(_nextUrl),
      headers: headers,
      payload: {'videoId': videoId, 'context': InnertubeTransport.clientContext},
      logTag: 'LIKE',
      contextLabel: 'Innertube /next like status for $videoId',
      checkAuth: cookies != null,
    ))!;
    final info = InnertubeParsers.parseLikeInfoFromNextResponse(
      decoded,
      videoId: videoId,
      authenticated: cookies != null,
    );
    if (info.authenticated) {
      _maybeCacheLikeInfo(info, readSeq: readSeq);
    }
    return info;
  }

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final cached = _likeInfoCache.getFresh(videoId);
    if (cached != null) {
      return cached.value;
    }

    final provider = _transport.cookieProvider;
    final snapshot = provider != null ? await provider.getCookies() : null;
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return _fetchLikeStatusOnce(videoId);
    }
    return _transport.withAuthRetry(
      logTag: 'LIKE',
      cookies: snapshot,
      action: (s) => _fetchLikeStatusOnce(videoId, cookies: s),
      onAuthFailure: (_) => _fetchLikeStatusOnce(videoId),
    );
  }

  Future<void> _setLikeStatusOnce(
    String videoId,
    String status,
    YouTubeCookieSnapshot cookies,
  ) async {
    final url = switch (VideoLikeStatus.fromApi(status)) {
      VideoLikeStatus.like => _likeUrl,
      VideoLikeStatus.dislike => _dislikeUrl,
      VideoLikeStatus.none => _removeLikeUrl,
    };
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/watch?v=$videoId',
      cookies: cookies,
    );
    await _transport.postEndpointJson(
      uri: Uri.parse(url),
      headers: headers,
      payload: {
        'context': InnertubeTransport.clientContext,
        'target': {'videoId': videoId},
      },
      logTag: 'LIKE',
      contextLabel: 'Innertube /like/$status for $videoId',
      allowNonJsonOnOk: true,
    );
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, String status) {
    if (!VideoLikeStatus.apiValues.contains(status)) {
      return Future.error(
        ArgumentError.value(status, 'status', 'must be one of: like, dislike, none'),
      );
    }
    return _serializeKeyedMutation(_likeMutationQueues, videoId, () async {
      final snapshot = await _transport.requireCookies('[LIKE]');
      await _transport.withAuthRetry(
        logTag: 'LIKE',
        cookies: snapshot,
        action: (s) => _setLikeStatusOnce(videoId, status, s),
      );

      _bumpBoundedGen(_likeMutationGen, videoId,
          maxEntries: _maxLikeCacheEntries * 4, isLike: true);
      final existing = _likeInfoCache.getFresh(videoId);
      if (existing != null) {
        _cacheLikeInfo(
          existing.value.copyWith(status: VideoLikeStatus.fromApi(status), authenticated: true),
        );
      }
    });
  }

  void _cacheFeedbackTokens(Map<String, VideoFeedbackTokens> tokens) {
    for (final entry in tokens.entries) {
      if (entry.value.isEmpty) continue;
      _feedbackTokens.remove(entry.key);
      _feedbackTokens[entry.key] = entry.value;
    }
    while (_feedbackTokens.length > _maxFeedbackTokenEntries) {
      _feedbackTokens.remove(_feedbackTokens.keys.first);
    }
  }

  Future<void> _submitFeedbackOnce(
    String videoId,
    String action,
    String token,
    YouTubeCookieSnapshot cookies,
  ) async {
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/',
      cookies: cookies,
    );
    final decoded = await _transport.postEndpointJson(
      uri: Uri.parse(_feedbackUrl),
      headers: headers,
      payload: {
        'context': InnertubeTransport.clientContext,
        'feedbackTokens': [token],
        'isFeedbackTokenUnencrypted': false,
        'shouldMerge': false,
      },
      logTag: 'FEEDBACK',
      contextLabel: 'Innertube /feedback ($action) for $videoId',
      allowNonJsonOnOk: true,
    );
    if (decoded != null) {
      final responses = asList(decoded['feedbackResponses']);
      if (responses.isNotEmpty) {
        final first = asMap(responses.first);
        if (first['isProcessed'] == false) {
          throw HttpException(
            'Innertube /feedback ($action) rejected token for $videoId (isProcessed=false)',
          );
        }
      }
    }
  }

  @override
  Future<void> submitVideoFeedback(String videoId, String action) async {
    if (!VideoFeedbackAction.apiValues.contains(action)) {
      throw ArgumentError.value(
        action,
        'action',
        'must be one of: ${VideoFeedbackAction.apiValues.join(", ")}',
      );
    }
    final existing = _feedbackTokens[videoId];
    final token = existing?.tokenForAction(action);
    if (token == null || token.isEmpty) {
      throw FeedbackTokenUnavailableException(
        'No cached $action feedback token for $videoId (refresh Home feed and try again)',
      );
    }

    final snapshot = await _transport.requireCookies('[FEEDBACK]');
    await _transport.withAuthRetry(
      logTag: 'FEEDBACK',
      cookies: snapshot,
      action: (s) => _submitFeedbackOnce(videoId, action, token, s),
    );

    // Consume token only after YouTube accepts it and only if it was not refreshed mid-flight.
    if (_feedbackTokens[videoId]?.tokenForAction(action) == token) {
      final updated = _feedbackTokens[videoId]?.withoutAction(action);
      if (updated == null || updated.isEmpty) {
        _feedbackTokens.remove(videoId);
      } else {
        _feedbackTokens[videoId] = updated;
      }
    }
  }

  void _cacheSubscriptionInfo({
    required ChannelSubscriptionInfo info,
    required String subscribeParams,
    required String unsubscribeParams,
  }) =>
      _subscriptionInfoCache.put(
        info.channelId,
        (
          info: info,
          subscribeParams: subscribeParams,
          unsubscribeParams: unsubscribeParams,
        ),
        _subscriptionInfoTtl,
      );

  Future<ChannelSubscriptionInfo> _fetchChannelSubscriptionOnce(
    String channelId,
    YouTubeCookieSnapshot cookies,
  ) async {
    final readSeq = _mutationSeq;
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/channel/$channelId',
      cookies: cookies,
    );
    final decoded = (await _transport.postEndpointJson(
      uri: Uri.parse(InnertubeTransport.browseUrl),
      headers: headers,
      payload: {'browseId': channelId, 'context': InnertubeTransport.clientContext},
      logTag: 'SUB',
      contextLabel: 'Innertube /browse subscription status for $channelId',
    ))!;
    final parsed = InnertubeParsers.parseBrowseChannelSubscription(
      decoded,
      channelId: channelId,
      authenticated: true,
    );
    if (_isGenCurrent(_subscriptionMutationGen, channelId, readSeq, _subscriptionMutationFloor)) {
      _cacheSubscriptionInfo(
        info: parsed.info,
        subscribeParams: parsed.subscribeParams,
        unsubscribeParams: parsed.unsubscribeParams,
      );
    }
    return parsed.info;
  }

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      final cached = _subscriptionInfoCache.getFresh(channelId);
      if (cached != null) {
        return cached.value.info;
      }
    }

    final provider = _transport.cookieProvider;
    final snapshot = provider != null ? await provider.getCookies() : null;
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return ChannelSubscriptionInfo(channelId: channelId, authenticated: false);
    }

    return _transport.withAuthRetry(
      logTag: 'SUB',
      cookies: snapshot,
      action: (s) => _fetchChannelSubscriptionOnce(channelId, s),
    );
  }

  Future<void> _setChannelSubscriptionOnce(
    String channelId, {
    required bool subscribed,
    required String params,
    required YouTubeCookieSnapshot cookies,
  }) async {
    final url = subscribed ? _subscribeUrl : _unsubscribeUrl;
    final action = subscribed ? 'subscribe' : 'unsubscribe';
    final headers = _transport.buildHeaders(
      referer: '${InnertubeTransport.origin}/channel/$channelId',
      cookies: cookies,
    );
    await _transport.postEndpointJson(
      uri: Uri.parse(url),
      headers: headers,
      payload: {
        'context': InnertubeTransport.clientContext,
        'channelIds': [channelId],
        'params': params,
      },
      logTag: 'SUB',
      contextLabel: 'Innertube /subscription/$action for $channelId',
      allowNonJsonOnOk: true,
    );
  }

  @override
  Future<void> setChannelSubscription(String channelId, {required bool subscribed}) {
    return _serializeKeyedMutation(_subscriptionMutationQueues, channelId, () async {
      final existing = _subscriptionInfoCache.getFresh(channelId)?.value;
      final params = subscribed
          ? (existing?.subscribeParams ?? InnertubeParsers.defaultSubscribeParams)
          : (existing?.unsubscribeParams ?? InnertubeParsers.defaultUnsubscribeParams);
      final snapshot = await _transport.requireCookies('[SUB]');
      await _transport.withAuthRetry(
        logTag: 'SUB',
        cookies: snapshot,
        action: (s) => _setChannelSubscriptionOnce(
          channelId,
          subscribed: subscribed,
          params: params,
          cookies: s,
        ),
      );

      _bumpBoundedGen(
        _subscriptionMutationGen,
        channelId,
        maxEntries: _maxSubscriptionCacheEntries * 4,
        isLike: false,
      );
      final latest = _subscriptionInfoCache.getFresh(channelId)?.value;
      _cacheSubscriptionInfo(
        info: ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: subscribed,
          authenticated: true,
        ),
        subscribeParams: latest?.subscribeParams ??
            existing?.subscribeParams ??
            InnertubeParsers.defaultSubscribeParams,
        unsubscribeParams: latest?.unsubscribeParams ??
            existing?.unsubscribeParams ??
            InnertubeParsers.defaultUnsubscribeParams,
      );
    });
  }

  void close() {
    _transport.close();
  }
}
