import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'innertube_auth.dart';
import 'innertube_parsers.dart';
import 'models.dart';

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

/// Fetches related ("Up Next") videos and authenticated browse feeds directly
/// from YouTube Innertube APIs (`/youtubei/v1/next`, `/youtubei/v1/browse`).
class InnertubeClient
    implements
        RelatedVideosRunner,
        VideoLikeRunner,
        VideoFeedbackRunner,
        ChannelSubscriptionRunner {
  static const String _origin = 'https://www.youtube.com';
  static const String _nextUrl = 'https://www.youtube.com/youtubei/v1/next?prettyPrint=false';
  static const String _browseUrl = 'https://www.youtube.com/youtubei/v1/browse?prettyPrint=false';
  static const String _subscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/subscribe?prettyPrint=false';
  static const String _unsubscribeUrl =
      'https://www.youtube.com/youtubei/v1/subscription/unsubscribe?prettyPrint=false';
  static const Duration _subscriptionInfoTtl = Duration(minutes: 2);
  static const int _maxSubscriptionCacheEntries = 64;
  static const String _feedbackUrl =
      'https://www.youtube.com/youtubei/v1/feedback?prettyPrint=false';
  static const Set<String> validFeedbackActions = {
    'not_interested',
    'dont_recommend_channel',
  };
  static const int _maxFeedbackTokenEntries = 256;
  static const String _likeUrl = 'https://www.youtube.com/youtubei/v1/like/like?prettyPrint=false';
  static const String _dislikeUrl =
      'https://www.youtube.com/youtubei/v1/like/dislike?prettyPrint=false';
  static const String _removeLikeUrl =
      'https://www.youtube.com/youtubei/v1/like/removelike?prettyPrint=false';
  static const Set<String> validLikeStatuses = {'like', 'dislike', 'none'};
  static const Duration _likeInfoTtl = Duration(minutes: 2);
  static const int _maxLikeCacheEntries = 64;
  static const String _clientVersion = '2.20261201.00.00';
  static const int _maxBrowseContinuationPages = 4;
  static const String _defaultUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  static const Map<String, dynamic> _clientContext = {
    'client': {
      'clientName': 'WEB',
      'clientVersion': _clientVersion,
      'hl': 'en',
      'gl': 'US',
    },
  };

  final YouTubeCookieProvider? cookieProvider;
  final InnertubePostTransport? _transportOverride;
  final HttpClient? _ownedHttpClient;
  final void Function(String)? logger;
  final Duration timeout;
  final Map<String, ({VideoLikeInfo info, DateTime expiresAt})> _likeInfoCache = {};
  final Map<String, int> _likeMutationGen = {};
  final Map<
      String,
      ({
        ChannelSubscriptionInfo info,
        String subscribeParams,
        String unsubscribeParams,
        DateTime expiresAt,
      })> _subscriptionInfoCache = {};
  final Map<String, int> _subscriptionMutationGen = {};
  final Map<String, VideoFeedbackTokens> _feedbackTokens = {};

  InnertubeClient({
    this.cookieProvider,
    InnertubePostTransport? transportOverride,
    HttpClient? httpClient,
    this.logger,
    this.timeout = const Duration(seconds: 10),
  })  : _transportOverride = transportOverride,
        _ownedHttpClient = transportOverride == null
            ? (httpClient ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10)))
            : null;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(String videoId, {int limit = 20}) async {
    final safeLimit = limit < 1 ? 1 : (limit > 50 ? 50 : limit);
    final provider = cookieProvider;
    if (provider != null) {
      final snapshot = await provider.getCookies();
      if (snapshot != null && snapshot.cookieHeader.isNotEmpty) {
        try {
          final authed = await _attemptFetch(
            videoId,
            limit: safeLimit,
            cookies: snapshot,
          );
          if (authed.isNotEmpty) {
            return authed;
          }
          logger?.call('[RELATED] Authenticated /next returned empty for $videoId; falling back to cookieless');
        } catch (e) {
          logger?.call('[RELATED] Authenticated /next failed for $videoId ($e); falling back to cookieless');
        }
      }
    }

    return _attemptFetch(videoId, limit: safeLimit);
  }

  Map<String, String> _buildHeaders({
    required String referer,
    YouTubeCookieSnapshot? cookies,
  }) {
    return <String, String>{
      'Content-Type': 'application/json',
      'Origin': _origin,
      'Referer': referer,
      'User-Agent': (cookies != null && cookies.userAgent.isNotEmpty)
          ? cookies.userAgent
          : _defaultUserAgent,
      if (cookies != null && cookies.cookieHeader.isNotEmpty) 'Cookie': cookies.cookieHeader,
      if (cookies != null && cookies.sapisid.isNotEmpty)
        'Authorization': buildSapisidHash(cookies.sapisid, origin: _origin),
    };
  }

  Future<List<RecommendedVideo>> _attemptFetch(
    String videoId, {
    required int limit,
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({
      'videoId': videoId,
      'context': _clientContext,
    });

    final likeGen = _likeMutationGen[videoId] ?? 0;
    final resp = await _postJson(Uri.parse(_nextUrl), headers, body);
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /next HTTP ${resp.statusCode} for $videoId (auth=${cookies != null})';
      logger?.call('[RELATED] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /next returned non-object JSON for $videoId');
    }
    if (cookies != null && !isUnauthenticatedResponse(decoded)) {
      _maybeCacheLikeInfo(
        parseLikeInfoFromNextResponse(decoded, videoId: videoId, authenticated: true),
        expectedGen: likeGen,
      );
    }
    return parseNextResponse(decoded, excludeVideoId: videoId, limit: limit);
  }

  void _maybeCacheLikeInfo(VideoLikeInfo info, {required int expectedGen}) {
    if ((_likeMutationGen[info.videoId] ?? 0) != expectedGen) return;
    if (info.likeCountText.isEmpty && info.status == 'none') return;
    _cacheLikeInfo(info);
  }

  void _cacheLikeInfo(VideoLikeInfo info) {
    _likeInfoCache.remove(info.videoId);
    if (_likeInfoCache.length >= _maxLikeCacheEntries) {
      final now = DateTime.now();
      _likeInfoCache.removeWhere((_, entry) => now.isAfter(entry.expiresAt));
      if (_likeInfoCache.length >= _maxLikeCacheEntries) {
        _likeInfoCache.remove(_likeInfoCache.keys.first);
      }
    }
    _likeInfoCache[info.videoId] = (info: info, expiresAt: DateTime.now().add(_likeInfoTtl));
  }

  Future<VideoLikeInfo> _fetchLikeStatusOnce(
    String videoId, {
    YouTubeCookieSnapshot? cookies,
  }) async {
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({'videoId': videoId, 'context': _clientContext});
    final likeGen = _likeMutationGen[videoId] ?? 0;
    final resp = await _postJson(Uri.parse(_nextUrl), headers, body);
    if (cookies != null &&
        (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden)) {
      final msg = 'Innertube /next like status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /next like status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /next returned non-object JSON for $videoId');
    }
    if (cookies != null && isUnauthenticatedResponse(decoded)) {
      throw InnertubeAuthException('Innertube /next returned logged_in=0 for $videoId');
    }
    final info = parseLikeInfoFromNextResponse(
      decoded,
      videoId: videoId,
      authenticated: cookies != null,
    );
    if (info.authenticated) {
      _maybeCacheLikeInfo(info, expectedGen: likeGen);
    }
    return info;
  }

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    final cached = _likeInfoCache[videoId];
    if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
      return cached.info;
    }

    final provider = cookieProvider;
    YouTubeCookieSnapshot? snapshot;
    if (provider != null) {
      snapshot = await provider.getCookies();
    }
    if (snapshot != null && snapshot.cookieHeader.isNotEmpty) {
      try {
        return await _fetchLikeStatusOnce(videoId, cookies: snapshot);
      } on InnertubeAuthException catch (e) {
        if (provider is RefreshableYouTubeCookieProvider) {
          logger?.call('[LIKE] Stale session ($e); refreshing cookies and retrying once');
          final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
          if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
            try {
              return await _fetchLikeStatusOnce(videoId, cookies: refreshed);
            } on InnertubeAuthException {
              return _fetchLikeStatusOnce(videoId);
            }
          }
        }
        return _fetchLikeStatusOnce(videoId);
      }
    }
    return _fetchLikeStatusOnce(videoId);
  }

  Future<void> _setLikeStatusOnce(
    String videoId,
    String status,
    YouTubeCookieSnapshot cookies,
  ) async {
    final String url;
    switch (status) {
      case 'like':
        url = _likeUrl;
        break;
      case 'dislike':
        url = _dislikeUrl;
        break;
      case 'none':
        url = _removeLikeUrl;
        break;
      default:
        throw ArgumentError.value(status, 'status', 'must be one of: like, dislike, none');
    }
    final headers = _buildHeaders(referer: '$_origin/watch?v=$videoId', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'target': {'videoId': videoId},
    });
    final resp = await _postJson(Uri.parse(url), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /like/$status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /like/$status HTTP ${resp.statusCode} for $videoId';
      logger?.call('[LIKE] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic> && isUnauthenticatedResponse(decoded)) {
          throw InnertubeAuthException('Innertube /like/$status returned logged_in=0 for $videoId');
        }
      } on FormatException {
        // HTTP 200 mutation succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, String status) async {
    if (!validLikeStatuses.contains(status)) {
      throw ArgumentError.value(status, 'status', 'must be one of: like, dislike, none');
    }
    final snapshot = await _requireCookies('[LIKE]');
    try {
      await _setLikeStatusOnce(videoId, status, snapshot);
    } on InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[LIKE] Stale session on set ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _setLikeStatusOnce(videoId, status, refreshed);
          } on InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[LIKE]', retryErr);
          }
        } else {
          _throwPublicAuthError('[LIKE]', e);
        }
      } else {
        _throwPublicAuthError('[LIKE]', e);
      }
    }

    _likeMutationGen[videoId] = (_likeMutationGen[videoId] ?? 0) + 1;
    final existing = _likeInfoCache[videoId];
    if (existing != null) {
      _cacheLikeInfo(existing.info.copyWith(status: status, authenticated: true));
    }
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
    final headers = _buildHeaders(referer: '$_origin/', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'feedbackTokens': [token],
      'isFeedbackTokenUnencrypted': false,
      'shouldMerge': false,
    });
    final resp = await _postJson(Uri.parse(_feedbackUrl), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /feedback ($action) HTTP ${resp.statusCode} for $videoId';
      logger?.call('[FEEDBACK] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /feedback ($action) HTTP ${resp.statusCode} for $videoId';
      logger?.call('[FEEDBACK] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) {
          if (isUnauthenticatedResponse(decoded)) {
            throw InnertubeAuthException(
              'Innertube /feedback ($action) returned logged_in=0 for $videoId',
            );
          }
          final responses = decoded['feedbackResponses'] is List
              ? decoded['feedbackResponses'] as List<dynamic>
              : const <dynamic>[];
          if (responses.isNotEmpty) {
            final first = responses.first is Map<String, dynamic>
                ? responses.first as Map<String, dynamic>
                : const <String, dynamic>{};
            if (first['isProcessed'] == false) {
              throw HttpException(
                'Innertube /feedback ($action) rejected token for $videoId (isProcessed=false)',
              );
            }
          }
        }
      } on FormatException {
        // HTTP 200 succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> submitVideoFeedback(String videoId, String action) async {
    if (!validFeedbackActions.contains(action)) {
      throw ArgumentError.value(
        action,
        'action',
        'must be one of: ${validFeedbackActions.join(", ")}',
      );
    }
    final existing = _feedbackTokens[videoId];
    final token = existing?.tokenForAction(action);
    if (token == null || token.isEmpty) {
      throw FeedbackTokenUnavailableException(
        'No cached $action feedback token for $videoId (refresh Home feed and try again)',
      );
    }

    final snapshot = await _requireCookies('[FEEDBACK]');
    try {
      await _submitFeedbackOnce(videoId, action, token, snapshot);
    } on InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[FEEDBACK] Stale session ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _submitFeedbackOnce(videoId, action, token, refreshed);
          } on InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[FEEDBACK]', retryErr);
          }
        } else {
          _throwPublicAuthError('[FEEDBACK]', e);
        }
      } else {
        _throwPublicAuthError('[FEEDBACK]', e);
      }
    }

    // Consume token only after YouTube accepts it so failed requests can be retried.
    final updated = _feedbackTokens[videoId]?.withoutAction(action);
    if (updated == null || updated.isEmpty) {
      _feedbackTokens.remove(videoId);
    } else {
      _feedbackTokens[videoId] = updated;
    }
  }

  void _cacheSubscriptionInfo({
    required ChannelSubscriptionInfo info,
    required String subscribeParams,
    required String unsubscribeParams,
  }) {
    if (_subscriptionInfoCache.length >= _maxSubscriptionCacheEntries &&
        !_subscriptionInfoCache.containsKey(info.channelId)) {
      final now = DateTime.now();
      _subscriptionInfoCache.removeWhere((_, v) => !now.isBefore(v.expiresAt));
      if (_subscriptionInfoCache.length >= _maxSubscriptionCacheEntries) {
        _subscriptionInfoCache.remove(_subscriptionInfoCache.keys.first);
      }
    }
    _subscriptionInfoCache.remove(info.channelId);
    _subscriptionInfoCache[info.channelId] = (
      info: info,
      subscribeParams: subscribeParams,
      unsubscribeParams: unsubscribeParams,
      expiresAt: DateTime.now().add(_subscriptionInfoTtl),
    );
  }

  Future<ChannelSubscriptionInfo> _fetchChannelSubscriptionOnce(
    String channelId,
    YouTubeCookieSnapshot cookies,
  ) async {
    final expectedGen = _subscriptionMutationGen[channelId] ?? 0;
    final headers = _buildHeaders(referer: '$_origin/channel/$channelId', cookies: cookies);
    final body = jsonEncode({'browseId': channelId, 'context': _clientContext});
    final resp = await _postJson(Uri.parse(_browseUrl), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /browse subscription status HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /browse subscription status HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /browse returned non-object JSON for $channelId');
    }
    if (isUnauthenticatedResponse(decoded)) {
      throw InnertubeAuthException('Innertube /browse returned logged_in=0 for $channelId');
    }
    final parsed = parseBrowseChannelSubscription(
      decoded,
      channelId: channelId,
      authenticated: true,
    );
    if ((_subscriptionMutationGen[channelId] ?? 0) == expectedGen) {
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
      final cached = _subscriptionInfoCache[channelId];
      if (cached != null && DateTime.now().isBefore(cached.expiresAt)) {
        return cached.info;
      }
    }

    final provider = cookieProvider;
    final snapshot = provider != null ? await provider.getCookies() : null;
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return ChannelSubscriptionInfo(channelId: channelId, authenticated: false);
    }

    try {
      return await _fetchChannelSubscriptionOnce(channelId, snapshot);
    } on InnertubeAuthException catch (e) {
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[SUB] Stale session on get ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            return await _fetchChannelSubscriptionOnce(channelId, refreshed);
          } on InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[SUB]', retryErr);
          }
        }
      }
      _throwPublicAuthError('[SUB]', e);
    }
  }

  Future<void> _setChannelSubscriptionOnce(
    String channelId, {
    required bool subscribed,
    required String params,
    required YouTubeCookieSnapshot cookies,
  }) async {
    final url = subscribed ? _subscribeUrl : _unsubscribeUrl;
    final action = subscribed ? 'subscribe' : 'unsubscribe';
    final headers = _buildHeaders(referer: '$_origin/channel/$channelId', cookies: cookies);
    final body = jsonEncode({
      'context': _clientContext,
      'channelIds': [channelId],
      'params': params,
    });
    final resp = await _postJson(Uri.parse(url), headers, body);
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /subscription/$action HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /subscription/$action HTTP ${resp.statusCode} for $channelId';
      logger?.call('[SUB] $msg');
      throw HttpException(msg);
    }
    if (resp.body.trim().isNotEmpty) {
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic> && isUnauthenticatedResponse(decoded)) {
          throw InnertubeAuthException(
            'Innertube /subscription/$action returned logged_in=0 for $channelId',
          );
        }
      } on FormatException {
        // HTTP 200 mutation succeeded even if response body is non-JSON.
      }
    }
  }

  @override
  Future<void> setChannelSubscription(String channelId, {required bool subscribed}) async {
    final existing = _subscriptionInfoCache[channelId];
    final params = subscribed
        ? (existing?.subscribeParams ?? InnertubeParsers.defaultSubscribeParams)
        : (existing?.unsubscribeParams ?? InnertubeParsers.defaultUnsubscribeParams);
    final snapshot = await _requireCookies('[SUB]');
    try {
      await _setChannelSubscriptionOnce(
        channelId,
        subscribed: subscribed,
        params: params,
        cookies: snapshot,
      );
    } on InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[SUB] Stale session on set ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: snapshot);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            await _setChannelSubscriptionOnce(
              channelId,
              subscribed: subscribed,
              params: params,
              cookies: refreshed,
            );
          } on InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError('[SUB]', retryErr);
          }
        } else {
          _throwPublicAuthError('[SUB]', e);
        }
      } else {
        _throwPublicAuthError('[SUB]', e);
      }
    }

    _subscriptionMutationGen[channelId] = (_subscriptionMutationGen[channelId] ?? 0) + 1;
    _cacheSubscriptionInfo(
      info: ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: subscribed,
        authenticated: true,
      ),
      subscribeParams: existing?.subscribeParams ?? InnertubeParsers.defaultSubscribeParams,
      unsubscribeParams: existing?.unsubscribeParams ?? InnertubeParsers.defaultUnsubscribeParams,
    );
  }

  Future<({int statusCode, String body})> _postJson(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    final transport = _transportOverride;
    if (transport != null) {
      return transport(uri, headers, body);
    }
    final client = _ownedHttpClient!;
    final req = await client.postUrl(uri).timeout(timeout);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    req.write(body);
    final resp = await req.close().timeout(timeout);
    final text = await utf8.decodeStream(resp).timeout(timeout);
    return (statusCode: resp.statusCode, body: text);
  }

  Future<YouTubeCookieSnapshot> _requireCookies(String label) async {
    final provider = cookieProvider;
    if (provider == null) {
      throw StateError('$label requires a YouTube cookie provider');
    }
    final snapshot = await provider.getCookies();
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      throw StateError('$label requires authenticated YouTube cookies');
    }
    return snapshot;
  }

  Future<Map<String, dynamic>> _postBrowsePage({
    required String browseId,
    required Map<String, String> headers,
    required String logTag,
    required int page,
    String? continuationToken,
  }) async {
    final payload = <String, dynamic>{
      if (continuationToken == null)
        'browseId': browseId
      else
        'continuation': continuationToken,
      'context': _clientContext,
    };
    final resp = await _postJson(Uri.parse(_browseUrl), headers, jsonEncode(payload));
    if (resp.statusCode == HttpStatus.unauthorized || resp.statusCode == HttpStatus.forbidden) {
      final msg = 'Innertube /browse ($browseId) HTTP ${resp.statusCode} (page=$page)';
      logger?.call('[$logTag] $msg');
      throw InnertubeAuthException(msg, statusCode: resp.statusCode);
    }
    if (resp.statusCode != HttpStatus.ok) {
      final msg = 'Innertube /browse ($browseId) HTTP ${resp.statusCode} (page=$page)';
      logger?.call('[$logTag] $msg');
      throw HttpException(msg);
    }
    final decoded = jsonDecode(resp.body);
    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Innertube /browse ($browseId) returned non-object JSON');
    }
    if (isUnauthenticatedResponse(decoded)) {
      throw InnertubeAuthException(
        'Innertube /browse ($browseId) returned unauthenticated session (logged_in=0, page=$page)',
      );
    }
    return decoded;
  }

  Never _throwPublicAuthError(String logTag, InnertubeAuthException err) {
    if (err.statusCode != null) {
      throw HttpException(err.message);
    }
    throw StateError('$logTag YouTube session is not logged in (refresh Chrome login)');
  }

  Future<List<T>> _fetchBrowsePagesOnce<T>({
    required String browseId,
    required String logTag,
    required int limit,
    int maxLimit = 100,
    int maxPages = _maxBrowseContinuationPages,
    required YouTubeCookieSnapshot cookies,
    String? referer,
    required ({List<T> items, String? continuationToken}) Function(
      Map<String, dynamic> data, {
      required int page,
      required int limit,
    }) parsePage,
    required String Function(T item) idOf,
    void Function()? onPartialPageError,
  }) async {
    final safeLimit = limit < 1 ? 1 : (limit > maxLimit ? maxLimit : limit);
    final headers = _buildHeaders(referer: referer ?? '$_origin/', cookies: cookies);

    final seen = <String>{};
    final out = <T>[];
    final usedTokens = <String>{};
    String? continuationToken;

    for (var page = 0; page <= maxPages && out.length < safeLimit; page++) {
      final Map<String, dynamic> decoded;
      try {
        decoded = await _postBrowsePage(
          browseId: browseId,
          headers: headers,
          logTag: logTag,
          page: page,
          continuationToken: continuationToken,
        );
      } catch (e) {
        if (page > 0 && out.isNotEmpty) {
          logger?.call('[$logTag] Continuation page $page failed ($e); returning ${out.length} items');
          onPartialPageError?.call();
          break;
        }
        rethrow;
      }
      final parsed = parsePage(decoded, page: page, limit: safeLimit);
      var added = 0;
      for (final item in parsed.items) {
        if (out.length >= safeLimit) break;
        if (seen.add(idOf(item))) {
          out.add(item);
          added++;
        }
      }
      final nextToken = parsed.continuationToken;
      // Allow page 0 with added == 0 (e.g., Shorts-only first page) to follow a valid continuation token.
      if ((page > 0 && added == 0) ||
          nextToken == null ||
          nextToken.isEmpty ||
          !usedTokens.add(nextToken)) {
        break;
      }
      continuationToken = nextToken;
    }

    return out;
  }

  Future<List<T>> _fetchBrowsePages<T>({
    required String browseId,
    required String logTag,
    required int limit,
    int maxLimit = 100,
    int maxPages = _maxBrowseContinuationPages,
    required YouTubeCookieSnapshot cookies,
    String? referer,
    required ({List<T> items, String? continuationToken}) Function(
      Map<String, dynamic> data, {
      required int page,
      required int limit,
    }) parsePage,
    required String Function(T item) idOf,
    void Function()? onPartialPageError,
  }) async {
    try {
      return await _fetchBrowsePagesOnce<T>(
        browseId: browseId,
        logTag: logTag,
        limit: limit,
        maxLimit: maxLimit,
        maxPages: maxPages,
        cookies: cookies,
        referer: referer,
        parsePage: parsePage,
        idOf: idOf,
        onPartialPageError: onPartialPageError,
      );
    } on InnertubeAuthException catch (e) {
      final provider = cookieProvider;
      if (provider is RefreshableYouTubeCookieProvider) {
        logger?.call('[$logTag] Stale YouTube session detected ($e); refreshing cookies and retrying once');
        final refreshed = await provider.refreshCookies(staleSnapshot: cookies);
        if (refreshed != null && refreshed.cookieHeader.isNotEmpty) {
          try {
            return await _fetchBrowsePagesOnce<T>(
              browseId: browseId,
              logTag: logTag,
              limit: limit,
              maxLimit: maxLimit,
              maxPages: maxPages,
              cookies: refreshed,
              referer: referer,
              parsePage: parsePage,
              idOf: idOf,
              onPartialPageError: onPartialPageError,
            );
          } on InnertubeAuthException catch (retryErr) {
            _throwPublicAuthError(logTag, retryErr);
          }
        } else {
          logger?.call('[$logTag] Cookie refresh returned no usable cookies; skipping retry');
        }
      }
      _throwPublicAuthError(logTag, e);
    }
  }

  /// Fetches authenticated Home recommendations via YouTube Innertube
  /// `/youtubei/v1/browse` (`FEwhat_to_watch`) so watch progress and resume
  /// timestamps are included. Returns an empty list if cookies are unavailable.
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    final provider = cookieProvider;
    if (provider == null) return const [];
    final snapshot = await provider.getCookies();
    if (snapshot == null || snapshot.cookieHeader.isEmpty) {
      return const [];
    }
    return _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEwhat_to_watch',
      logTag: 'RECS',
      limit: limit,
      cookies: snapshot,
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseRecommendationsWithFeedback(data, limit: limit);
        _cacheFeedbackTokens(parsed.feedbackTokens);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches authenticated Subscriptions feed via `FEsubscriptions` (excludes Shorts).
  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30}) async {
    final snapshot = await _requireCookies('Subscriptions');
    return _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEsubscriptions',
      logTag: 'SUBS',
      limit: limit,
      cookies: snapshot,
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseRecommendationsResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches authenticated Watch History via `FEhistory` (excludes Shorts).
  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, int? maxPages}) async {
    final result = await fetchHistoryWithStatus(limit: limit, maxPages: maxPages);
    return result.videos;
  }

  /// Fetches authenticated Watch History along with whether continuation pagination
  /// stopped early due to an error (`isPartial`).
  Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistoryWithStatus({
    int limit = 30,
    int? maxPages,
  }) async {
    final snapshot = await _requireCookies('History');
    final effectiveMaxLimit = limit > 100 ? (limit > 1000 ? 1000 : limit) : 100;
    final effectiveMaxPages = maxPages ?? (limit > 100 ? 30 : _maxBrowseContinuationPages);
    var isPartial = false;
    final videos = await _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEhistory',
      logTag: 'HISTORY',
      limit: limit,
      maxLimit: effectiveMaxLimit,
      maxPages: effectiveMaxPages,
      cookies: snapshot,
      idOf: (v) => v.id,
      onPartialPageError: () {
        isPartial = true;
      },
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseHistoryResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
    return (videos: videos, isPartial: isPartial);
  }

  /// Fetches subscribed channel display names via `FEchannels`.
  Future<List<String>> fetchSubscribedChannels({int limit = 500}) async {
    final details = await fetchSubscribedChannelDetails(limit: limit);
    return details.map((c) => c.name).toList();
  }

  /// Fetches subscribed channel metadata (`channelId`, `name`, `avatarUrl`) via `FEchannels`.
  Future<List<ChannelSummary>> fetchSubscribedChannelDetails({int limit = 500}) async {
    final snapshot = await _requireCookies('Subscribed channels');
    return _fetchBrowsePages<ChannelSummary>(
      browseId: 'FEchannels',
      logTag: 'SUB_CHANNELS',
      limit: limit,
      maxLimit: 500,
      maxPages: 10,
      cookies: snapshot,
      referer: '$_origin/feed/channels',
      idOf: (c) => c.channelId.isNotEmpty ? c.channelId : 'name:${c.name.toLowerCase()}',
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowseSubscribedChannelDetailsResponse(data, limit: limit);
        return (items: parsed.channels, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches authenticated user playlists via `FEplaylist_aggregation`.
  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50}) async {
    final snapshot = await _requireCookies('Playlists');
    return _fetchBrowsePages<PlaylistSummary>(
      browseId: 'FEplaylist_aggregation',
      logTag: 'PLAYLISTS',
      limit: limit,
      cookies: snapshot,
      idOf: (p) => p.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowsePlaylistsResponse(data, limit: limit);
        return (items: parsed.playlists, continuationToken: parsed.continuationToken);
      },
    );
  }

  /// Fetches videos inside a YouTube playlist (`VL<playlistId>`).
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
  }) async {
    final snapshot = await _requireCookies('Playlist videos');
    final trimmedId = playlistId.trim();
    final browseId = trimmedId.startsWith('VL') ? trimmedId : 'VL$trimmedId';
    final rawListId = trimmedId.startsWith('VL') ? trimmedId.substring(2) : trimmedId;
    String title = '';
    String subtitle = '';

    final videos = await _fetchBrowsePages<RecommendedVideo>(
      browseId: browseId,
      logTag: 'PLAYLIST',
      limit: limit,
      cookies: snapshot,
      referer: rawListId.isNotEmpty ? '$_origin/playlist?list=$rawListId' : '$_origin/',
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = parseBrowsePlaylistVideosResponse(data, limit: limit);
        if (page == 0) {
          title = parsed.title;
          subtitle = parsed.subtitle;
        }
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );

    return PlaylistVideosData(
      playlistId: trimmedId,
      title: title,
      subtitle: subtitle,
      videos: videos,
    );
  }

  void close() {
    _ownedHttpClient?.close(force: true);
  }

  // Static forwarders preserving existing `InnertubeRelatedVideosFetcher.parse*` callers.
  static bool isUnauthenticatedResponse(Map<String, dynamic> data) =>
      InnertubeParsers.isUnauthenticatedResponse(data);

  static VideoLikeInfo parseLikeInfoFromNextResponse(
    Map<String, dynamic> data, {
    required String videoId,
    required bool authenticated,
  }) =>
      InnertubeParsers.parseLikeInfoFromNextResponse(
        data,
        videoId: videoId,
        authenticated: authenticated,
      );

  static ({
    ChannelSubscriptionInfo info,
    String subscribeParams,
    String unsubscribeParams,
  }) parseBrowseChannelSubscription(
    Map<String, dynamic> data, {
    required String channelId,
    required bool authenticated,
  }) =>
      InnertubeParsers.parseBrowseChannelSubscription(
        data,
        channelId: channelId,
        authenticated: authenticated,
      );

  static ({List<String> channels, String? continuationToken})
      parseBrowseSubscribedChannelsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) =>
      InnertubeParsers.parseBrowseSubscribedChannelsResponse(data, limit: limit);

  static ({List<ChannelSummary> channels, String? continuationToken})
      parseBrowseSubscribedChannelDetailsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) =>
      InnertubeParsers.parseBrowseSubscribedChannelDetailsResponse(data, limit: limit);

  static ({int? watchedPercent, int? resumePositionSeconds}) normalizeWatchProgress({
    required bool isLive,
    int? rawPercent,
    int? rawStartSeconds,
    int? durationSeconds,
  }) =>
      InnertubeParsers.normalizeWatchProgress(
        isLive: isLive,
        rawPercent: rawPercent,
        rawStartSeconds: rawStartSeconds,
        durationSeconds: durationSeconds,
      );

  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseRecommendationsResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) =>
      InnertubeParsers.parseBrowseRecommendationsResponse(data, limit: limit);

  static ({
    List<RecommendedVideo> videos,
    String? continuationToken,
    Map<String, VideoFeedbackTokens> feedbackTokens,
  }) parseBrowseRecommendationsWithFeedback(
    Map<String, dynamic> data, {
    int limit = 30,
  }) =>
      InnertubeParsers.parseBrowseRecommendationsWithFeedback(data, limit: limit);

  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseHistoryResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) =>
      InnertubeParsers.parseBrowseHistoryResponse(data, limit: limit);

  static ({List<PlaylistSummary> playlists, String? continuationToken})
      parseBrowsePlaylistsResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) =>
      InnertubeParsers.parseBrowsePlaylistsResponse(data, limit: limit);

  static ({String title, String subtitle, List<RecommendedVideo> videos, String? continuationToken})
      parseBrowsePlaylistVideosResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) =>
      InnertubeParsers.parseBrowsePlaylistVideosResponse(data, limit: limit);

  static List<RecommendedVideo> parseNextResponse(
    Map<String, dynamic> data, {
    required String excludeVideoId,
    int limit = 20,
  }) =>
      InnertubeParsers.parseNextResponse(
        data,
        excludeVideoId: excludeVideoId,
        limit: limit,
      );

  static String formatDurationSeconds(int seconds) =>
      InnertubeParsers.formatDurationSeconds(seconds);

  static int? parseDurationText(String text) => InnertubeParsers.parseDurationText(text);
}
