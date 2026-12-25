import 'package:myou_protocol/myou_protocol.dart';

import 'innertube_auth.dart';
import 'innertube_parsers.dart';
import 'innertube_transport.dart';

/// Paginated YouTube Innertube `/youtubei/v1/browse` fetchers (Home, Subscriptions,
/// History, Subscribed Channels, Playlists, and Playlist Videos).
class InnertubeBrowseClient {
  static const int _maxBrowseContinuationPages = 4;

  final InnertubeTransport transport;
  final void Function(Map<String, VideoFeedbackTokens> tokens)? onFeedbackTokens;

  const InnertubeBrowseClient({
    required this.transport,
    this.onFeedbackTokens,
  });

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
    void Function()? onAttemptStart,
    void Function()? onPartialPageError,
    void Function()? onTruncated,
  }) async {
    onAttemptStart?.call();
    final safeLimit = limit < 1 ? 1 : (limit > maxLimit ? maxLimit : limit);
    final headers = transport.buildHeaders(
      referer: referer ?? '${InnertubeTransport.origin}/',
      cookies: cookies,
    );

    final seen = <String>{};
    final out = <T>[];
    final usedTokens = <String>{};
    String? continuationToken;
    var consecutiveEmptyPages = 0;

    for (var page = 0; page <= maxPages && out.length < safeLimit; page++) {
      final Map<String, dynamic> decoded;
      try {
        decoded = await transport.postBrowsePage(
          browseId: browseId,
          headers: headers,
          logTag: logTag,
          page: page,
          continuationToken: continuationToken,
        );
      } on InnertubeAuthException {
        rethrow;
      } catch (e) {
        if (page > 0 && out.isNotEmpty) {
          transport.logger?.call(
            '[$logTag] Continuation page $page failed ($e); returning ${out.length} items',
          );
          onPartialPageError?.call();
          break;
        }
        rethrow;
      }
      final parsed = parsePage(decoded, page: page, limit: safeLimit);
      var added = 0;
      var truncated = false;
      for (final item in parsed.items) {
        final key = idOf(item);
        if (out.length >= safeLimit) {
          if (!seen.contains(key)) {
            truncated = true;
            break;
          }
          continue;
        }
        if (seen.add(key)) {
          out.add(item);
          added++;
        }
      }
      if (truncated) {
        onTruncated?.call();
      }
      if (added == 0) {
        consecutiveEmptyPages++;
      } else {
        consecutiveEmptyPages = 0;
      }
      final nextToken = parsed.continuationToken;
      // Allow up to 2 consecutive empty (e.g., Shorts-only) pages when a fresh continuation token exists.
      if (nextToken == null || nextToken.isEmpty) {
        break;
      }
      if (!usedTokens.add(nextToken)) {
        onTruncated?.call();
        break;
      }
      if (page > 0 && consecutiveEmptyPages > 2) {
        onTruncated?.call();
        break;
      }
      if (page >= maxPages || out.length >= safeLimit) {
        onTruncated?.call();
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
    void Function()? onAttemptStart,
    void Function()? onPartialPageError,
    void Function()? onTruncated,
  }) async {
    return transport.withAuthRetry<List<T>>(
      logTag: logTag,
      cookies: cookies,
      logMissingRefresh: true,
      action: (s) => _fetchBrowsePagesOnce<T>(
        browseId: browseId,
        logTag: logTag,
        limit: limit,
        maxLimit: maxLimit,
        maxPages: maxPages,
        cookies: s,
        referer: referer,
        parsePage: parsePage,
        idOf: idOf,
        onAttemptStart: onAttemptStart,
        onPartialPageError: onPartialPageError,
        onTruncated: onTruncated,
      ),
    );
  }

  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async {
    final provider = transport.cookieProvider;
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
        final parsed = InnertubeParsers.parseBrowseRecommendationsWithFeedback(data, limit: limit);
        onFeedbackTokens?.call(parsed.feedbackTokens);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30}) async {
    final snapshot = await transport.requireCookies('Subscriptions');
    return _fetchBrowsePages<RecommendedVideo>(
      browseId: 'FEsubscriptions',
      logTag: 'SUBS',
      limit: limit,
      cookies: snapshot,
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = InnertubeParsers.parseBrowseRecommendationsResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
  }

  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, int? maxPages}) async =>
      (await fetchHistoryWithStatus(limit: limit, maxPages: maxPages)).videos;

  Future<({List<RecommendedVideo> videos, bool isPartial})> fetchHistoryWithStatus({
    int limit = 30,
    int? maxPages,
  }) async {
    final snapshot = await transport.requireCookies('History');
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
      onAttemptStart: () {
        isPartial = false;
      },
      onPartialPageError: () {
        isPartial = true;
      },
      parsePage: (data, {required page, required limit}) {
        final parsed = InnertubeParsers.parseBrowseHistoryResponse(data, limit: limit);
        return (items: parsed.videos, continuationToken: parsed.continuationToken);
      },
    );
    return (videos: videos, isPartial: isPartial);
  }

  Future<List<String>> fetchSubscribedChannels({int limit = 500}) async =>
      (await fetchSubscribedChannelDetails(limit: limit)).map((c) => c.name).toList();

  Future<List<WatchedChannelSummary>> fetchSubscribedChannelDetails({int limit = 500}) async =>
      (await fetchSubscribedChannelDetailsWithStatus(limit: limit)).channels;

  Future<({List<WatchedChannelSummary> channels, bool isPartial})>
      fetchSubscribedChannelDetailsWithStatus({int limit = 500}) async {
    final snapshot = await transport.requireCookies('Subscribed channels');
    var isPartial = false;
    final channels = await _fetchBrowsePages<WatchedChannelSummary>(
      browseId: 'FEchannels',
      logTag: 'SUB_CHANNELS',
      limit: limit,
      maxLimit: 500,
      maxPages: 10,
      cookies: snapshot,
      referer: '${InnertubeTransport.origin}/feed/channels',
      idOf: (c) => c.channelId.isNotEmpty ? c.channelId : 'name:${c.name.toLowerCase()}',
      onAttemptStart: () {
        isPartial = false;
      },
      onPartialPageError: () {
        isPartial = true;
      },
      onTruncated: () {
        isPartial = true;
      },
      parsePage: (data, {required page, required limit}) {
        final parsed =
            InnertubeParsers.parseBrowseSubscribedChannelDetailsResponse(data, limit: limit + 1);
        if (parsed.channels.length > limit) {
          isPartial = true;
          return (
            items: parsed.channels.take(limit).toList(),
            continuationToken: parsed.continuationToken,
          );
        }
        return (items: parsed.channels, continuationToken: parsed.continuationToken);
      },
    );
    return (channels: channels, isPartial: isPartial);
  }

  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50}) async {
    final snapshot = await transport.requireCookies('Playlists');
    return _fetchBrowsePages<PlaylistSummary>(
      browseId: 'FEplaylist_aggregation',
      logTag: 'PLAYLISTS',
      limit: limit,
      cookies: snapshot,
      idOf: (p) => p.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = InnertubeParsers.parseBrowsePlaylistsResponse(data, limit: limit);
        return (items: parsed.playlists, continuationToken: parsed.continuationToken);
      },
    );
  }

  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
  }) async {
    final snapshot = await transport.requireCookies('Playlist videos');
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
      referer: rawListId.isNotEmpty
          ? '${InnertubeTransport.origin}/playlist?list=${Uri.encodeQueryComponent(rawListId)}'
          : '${InnertubeTransport.origin}/',
      idOf: (v) => v.id,
      parsePage: (data, {required page, required limit}) {
        final parsed = InnertubeParsers.parseBrowsePlaylistVideosResponse(data, limit: limit);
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
}
