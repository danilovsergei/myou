import 'package:myou_protocol/myou_protocol.dart';

import 'innertube_item_parsers.dart';
import 'media_format_utils.dart';

export 'innertube_item_parsers.dart' show VideoFeedbackTokens;

/// Raised when no cached YouTube feedback token is available for the requested video/action.
class FeedbackTokenUnavailableException implements Exception {
  final String message;
  const FeedbackTokenUnavailableException(this.message);

  @override
  String toString() => message;
}

/// Pure JSON parsers for top-level YouTube Innertube API endpoint responses.
class InnertubeParsers {
  static const String defaultSubscribeParams = 'EgIIAhgA';
  static const String defaultUnsubscribeParams = 'CgIIAhgA';

  /// Returns true when YouTube's `responseContext.serviceTrackingParams`
  /// explicitly reports `logged_in: "0"` (and never `"1"`).
  static bool isUnauthenticatedResponse(Map<String, dynamic> data) {
    final tracking = getList(data, const [
      'responseContext',
      'serviceTrackingParams',
    ]);
    var sawLoggedOut = false;
    for (final rawService in tracking) {
      final params = asList(asMap(rawService)['params']);
      for (final rawParam in params) {
        final param = asMap(rawParam);
        if (param['key'] == 'logged_in') {
          final value = param['value']?.toString();
          if (value == '1') return false;
          if (value == '0') sawLoggedOut = true;
        }
      }
    }
    return sawLoggedOut;
  }

  static String _sanitizeLikeCountTitle(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final lower = trimmed.toLowerCase();
    if (lower == 'like' || lower == 'liked' || lower == 'dislike') return '';
    return trimmed;
  }

  static VideoLikeInfo parseLikeInfoFromNextResponse(
    Map<String, dynamic> data, {
    required String videoId,
    required bool authenticated,
  }) {
    final primaryContents = getList(data, const [
      'contents',
      'twoColumnWatchNextResults',
      'results',
      'results',
      'contents',
    ]);
    Map<String, dynamic> likeVm = const {};
    for (final rawItem in primaryContents) {
      final primary = getMap(rawItem, const ['videoPrimaryInfoRenderer']);
      if (primary.isEmpty) continue;
      final buttons = getList(
        primary,
        const ['videoActions', 'menuRenderer', 'topLevelButtons'],
      );
      for (final rawBtn in buttons) {
        final seg = getMap(
          rawBtn,
          const ['segmentedLikeDislikeButtonViewModel'],
        );
        if (seg.isNotEmpty) {
          likeVm = getMap(
            seg,
            const ['likeButtonViewModel', 'likeButtonViewModel'],
          );
          break;
        }
      }
      if (likeVm.isNotEmpty) break;
    }

    final toggle = getMap(
      likeVm,
      const ['toggleButtonViewModel', 'toggleButtonViewModel'],
    );
    final defaultTitle = _sanitizeLikeCountTitle(
      getString(
        toggle,
        const ['defaultButtonViewModel', 'buttonViewModel', 'title'],
      ),
    );
    final toggledTitle = _sanitizeLikeCountTitle(
      getString(
        toggle,
        const ['toggledButtonViewModel', 'buttonViewModel', 'title'],
      ),
    );

    var rawStatus = getString(
      likeVm,
      const ['likeStatusEntity', 'likeStatus'],
    );
    if (rawStatus.isEmpty) {
      final mutations = getList(
        data,
        const ['frameworkUpdates', 'entityBatchUpdate', 'mutations'],
      );
      String? fallbackStatus;
      var likeStatusEntityCount = 0;
      for (final rawMutation in mutations) {
        final candidate = getString(
          rawMutation,
          const ['payload', 'likeStatusEntity', 'likeStatus'],
        );
        if (candidate.isEmpty) continue;
        likeStatusEntityCount++;
        final entityKey = getString(rawMutation, const ['entityKey']);
        if (entityKey.isNotEmpty && entityKey.contains(videoId)) {
          rawStatus = candidate;
          break;
        }
        fallbackStatus ??= candidate;
      }
      if (rawStatus.isEmpty && likeStatusEntityCount == 1 && fallbackStatus != null) {
        rawStatus = fallbackStatus;
      }
    }

    return VideoLikeInfo(
      videoId: videoId,
      status: VideoLikeStatus.fromApi(rawStatus),
      likeCountText: defaultTitle,
      likedCountText: toggledTitle.isNotEmpty ? toggledTitle : defaultTitle,
      authenticated: authenticated,
    );
  }

  static String _extractUnsubscribeParams(List<dynamic> actions) {
    for (final rawAct in actions) {
      final candidate = getString(rawAct, const [
        'openPopupAction',
        'popup',
        'confirmDialogRenderer',
        'confirmButton',
        'buttonRenderer',
        'serviceEndpoint',
        'unsubscribeEndpoint',
        'params',
      ]);
      if (candidate.isNotEmpty) return candidate;
    }
    return '';
  }

  static ({
    ChannelSubscriptionInfo info,
    String subscribeParams,
    String unsubscribeParams,
  }) parseBrowseChannelSubscription(
    Map<String, dynamic> data, {
    required String channelId,
    required bool authenticated,
  }) {
    bool? subscribed;
    String subscribeStateKey = '';
    String subscribeParams = '';
    String unsubscribeParams = '';

    // 1. Inspect header first: modern pageHeaderViewModel...subscribeButtonViewModel.
    final header = asMap(data['header']);
    final rows = getList(header, const [
      'pageHeaderRenderer',
      'content',
      'pageHeaderViewModel',
      'actions',
      'flexibleActionsViewModel',
      'actionsRows',
    ]);
    for (final rawRow in rows) {
      for (final rawAction in getList(rawRow, const ['actions'])) {
        final subVm = getMap(rawAction, const ['subscribeButtonViewModel']);
        if (subVm.isEmpty) continue;
        final subContent = getMap(subVm, const ['subscribeButtonContent']);
        final state = getMap(subContent, const ['subscribeState']);
        if (subscribeStateKey.isEmpty) {
          subscribeStateKey = getString(state, const ['key']);
        }
        if (subscribed == null && state['subscribed'] is bool) {
          subscribed = state['subscribed'] as bool;
        }
        if (subscribeParams.isEmpty) {
          subscribeParams = getString(subContent, const [
            'onTapCommand',
            'innertubeCommand',
            'subscribeEndpoint',
            'params',
          ]);
        }
        if (unsubscribeParams.isEmpty) {
          final unsubActions = getList(subVm, const [
            'unsubscribeButtonContent',
            'onTapCommand',
            'innertubeCommand',
            'signalServiceEndpoint',
            'actions',
          ]);
          unsubscribeParams = _extractUnsubscribeParams(unsubActions);
        }
      }
    }

    // 2. Fallback to legacy c4TabbedHeaderRenderer.subscribeButton.subscribeButtonRenderer.
    final legacySub = getMap(header, const [
      'c4TabbedHeaderRenderer',
      'subscribeButton',
      'subscribeButtonRenderer',
    ]);
    if (legacySub.isNotEmpty) {
      if (subscribed == null && legacySub['subscribed'] is bool) {
        subscribed = legacySub['subscribed'] as bool;
      }
      if (subscribeParams.isEmpty) {
        for (final rawEp in getList(legacySub, const ['onSubscribeEndpoints'])) {
          final candidate = getString(rawEp, const ['subscribeEndpoint', 'params']);
          if (candidate.isNotEmpty) {
            subscribeParams = candidate;
            break;
          }
        }
      }
      if (unsubscribeParams.isEmpty) {
        for (final rawEp in getList(legacySub, const ['onUnsubscribeEndpoints'])) {
          final actions = getList(rawEp, const ['signalServiceEndpoint', 'actions']);
          unsubscribeParams = _extractUnsubscribeParams(actions);
          if (unsubscribeParams.isNotEmpty) break;
        }
      }
    }

    // 3. Reconcile with frameworkUpdates subscriptionStateEntity only when key matches
    //    the header button (or as fallback when header supplied no boolean state).
    final mutations = getList(
      data,
      const ['frameworkUpdates', 'entityBatchUpdate', 'mutations'],
    );
    bool? fallbackEntitySubscribed;
    var subEntityCount = 0;
    for (final rawMutation in mutations) {
      final entity = getMap(
        rawMutation,
        const ['payload', 'subscriptionStateEntity'],
      );
      if (entity['subscribed'] is! bool) continue;
      subEntityCount++;
      var entityKey = (entity['key'] ?? '').toString().trim();
      if (entityKey.isEmpty) {
        entityKey = getString(rawMutation, const ['entityKey']).trim();
      }
      final entityVal = entity['subscribed'] as bool;
      if (subscribeStateKey.isNotEmpty && entityKey == subscribeStateKey) {
        subscribed = entityVal;
        break;
      }
      fallbackEntitySubscribed ??= entityVal;
    }
    if (subscribed == null && subscribeStateKey.isEmpty && subEntityCount == 1) {
      subscribed = fallbackEntitySubscribed;
    }

    return (
      info: ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: subscribed ?? false,
        authenticated: authenticated,
      ),
      subscribeParams: subscribeParams.isNotEmpty ? subscribeParams : defaultSubscribeParams,
      unsubscribeParams:
          unsubscribeParams.isNotEmpty ? unsubscribeParams : defaultUnsubscribeParams,
    );
  }

  /// Parses subscribed channel names and continuation token from `FEchannels` JSON.
  static ({List<String> channels, String? continuationToken}) parseBrowseSubscribedChannelsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) {
    final parsed = parseBrowseSubscribedChannelDetailsResponse(data, limit: limit);
    return (
      channels: parsed.channels.map((c) => c.name).toList(),
      continuationToken: parsed.continuationToken,
    );
  }

  /// Parses subscribed channel metadata and continuation token from `FEchannels` JSON.
  /// Intentionally reads pagination tokens only from `continuationItemRenderer`
  /// inside the list/shelf items (ignoring sort-chip tokens in `header.chipBarViewModel`).
  static ({List<WatchedChannelSummary> channels, String? continuationToken})
      parseBrowseSubscribedChannelDetailsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) {
    final rawItems = unwrapItemSections(
      collectSelectedTabItems(data, gridMode: false),
    );
    final seenIds = <String>{};
    final seenNames = <String>{};
    final out = <WatchedChannelSummary>[];
    String? continuationToken;

    void handleChannelEntry(Map<String, dynamic> entry) {
      if (entry.containsKey('continuationItemRenderer')) {
        final token = extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        return;
      }
      if (out.length >= limit) return;
      final renderer = entry.containsKey('channelRenderer')
          ? asMap(entry['channelRenderer'])
          : (entry.containsKey('gridChannelRenderer')
              ? asMap(entry['gridChannelRenderer'])
              : const <String, dynamic>{});
      if (renderer.isEmpty) return;
      final name = extractText(renderer['title']).trim();
      if (name.isEmpty) return;
      final channelId = (renderer['channelId'] ?? '').toString().trim();
      final lowerName = name.toLowerCase();
      if (channelId.isNotEmpty) {
        if (!seenIds.add(channelId)) return;
      } else if (!seenNames.add(lowerName)) {
        return;
      }
      final avatarUrl = pickLargestThumbnail(
        getList(renderer, const ['thumbnail', 'thumbnails']),
      );
      out.add(
        WatchedChannelSummary(
          channelId: channelId,
          name: name,
          avatarUrl: avatarUrl,
          isSubscribed: true,
        ),
      );
    }

    for (final raw in rawItems) {
      final entry = asMap(raw);
      if (entry.containsKey('shelfRenderer')) {
        final shelfContent = getMap(entry, const ['shelfRenderer', 'content']);
        final expandedItems = getList(
          shelfContent,
          const ['expandedShelfContentsRenderer', 'items'],
        );
        final gridItems = getList(shelfContent, const ['gridRenderer', 'items']);
        for (final child in [...expandedItems, ...gridItems]) {
          handleChannelEntry(asMap(child));
        }
        continue;
      }
      if (entry.containsKey('gridRenderer')) {
        for (final child in getList(entry, const ['gridRenderer', 'items'])) {
          handleChannelEntry(asMap(child));
        }
        continue;
      }
      handleChannelEntry(entry);
    }

    return (channels: out, continuationToken: continuationToken);
  }

  /// Parses video items and continuation token from YouTube `/youtubei/v1/browse` JSON.
  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseRecommendationsResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    final parsed = _parseBrowseRecommendationsInternal(
      data,
      limit: limit,
      includeFeedback: false,
    );
    return (videos: parsed.videos, continuationToken: parsed.continuationToken);
  }

  /// Parses Home recommendations along with per-video feedback tokens for
  /// "Not interested" and "Don't recommend channel".
  static ({
    List<RecommendedVideo> videos,
    String? continuationToken,
    Map<String, VideoFeedbackTokens> feedbackTokens,
  }) parseBrowseRecommendationsWithFeedback(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    return _parseBrowseRecommendationsInternal(
      data,
      limit: limit,
      includeFeedback: true,
    );
  }

  static ({
    List<RecommendedVideo> videos,
    String? continuationToken,
    Map<String, VideoFeedbackTokens> feedbackTokens,
  }) _parseBrowseRecommendationsInternal(
    Map<String, dynamic> data, {
    required int limit,
    required bool includeFeedback,
  }) {
    final rawItems = collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    final feedbackTokens = <String, VideoFeedbackTokens>{};
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      RecommendedVideo? parsed;
      VideoFeedbackTokens? tokens;
      if (itemMap.containsKey('lockupViewModel')) {
        final vm = asMap(itemMap['lockupViewModel']);
        if (includeFeedback) {
          tokens = extractLockupFeedbackTokens(vm);
        }
        parsed = parseLockupViewModel(vm, feedbackTokens: tokens);
      } else if (itemMap.containsKey('videoRenderer')) {
        final vr = asMap(itemMap['videoRenderer']);
        if (!isShortVideoRenderer(vr)) {
          if (includeFeedback) {
            tokens = extractVideoRendererFeedbackTokens(vr);
          }
          parsed = parseVideoRenderer(
            vr,
            preferOwnerText: true,
            feedbackTokens: tokens,
          );
        }
      }
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      if (includeFeedback && tokens != null && !tokens.isEmpty) {
        feedbackTokens[parsed.id] = tokens;
      }
      out.add(parsed);
    }

    return (
      videos: out,
      continuationToken: continuationToken,
      feedbackTokens: feedbackTokens,
    );
  }

  /// Parses video items and continuation token from YouTube `/youtubei/v1/browse` (`FEhistory`) JSON.
  static ({List<RecommendedVideo> videos, String? continuationToken}) parseBrowseHistoryResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    final rawItems = unwrapItemSections(
      collectSelectedTabItems(data, gridMode: false),
    );
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (entry.containsKey('reelShelfRenderer') || entry.containsKey('shortsLockupViewModel')) {
        continue;
      }

      RecommendedVideo? parsed;
      if (entry.containsKey('lockupViewModel')) {
        parsed = parseLockupViewModel(
          asMap(entry['lockupViewModel']),
        );
      } else if (entry.containsKey('videoRenderer')) {
        final vr = asMap(entry['videoRenderer']);
        if (!isShortVideoRenderer(vr)) {
          parsed = parseVideoRenderer(vr, preferOwnerText: true);
        }
      }
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (videos: out, continuationToken: continuationToken);
  }

  /// Parses playlist cards and continuation token from `FEplaylist_aggregation` JSON.
  static ({List<PlaylistSummary> playlists, String? continuationToken})
      parseBrowsePlaylistsResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) {
    final rawItems = collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <PlaylistSummary>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      if (!itemMap.containsKey('lockupViewModel')) continue;

      final parsed = parsePlaylistLockupViewModel(
        asMap(itemMap['lockupViewModel']),
      );
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (playlists: out, continuationToken: continuationToken);
  }

  /// Parses playlist header and videos from a `VL<playlistId>` browse response.
  static ({String title, String subtitle, List<RecommendedVideo> videos, String? continuationToken})
      parseBrowsePlaylistVideosResponse(
    Map<String, dynamic> data, {
    int limit = 50,
  }) {
    final header = asMap(data['header']);
    String title = '';
    String subtitle = '';
    if (header.containsKey('playlistHeaderRenderer')) {
      final phr = asMap(header['playlistHeaderRenderer']);
      title = extractText(phr['title']);
      subtitle = extractText(phr['numVideosText']);
    } else if (header.containsKey('pageHeaderRenderer')) {
      final phr = getMap(header, const ['pageHeaderRenderer']);
      final vm = getMap(phr, const ['content', 'pageHeaderViewModel']);
      final dynamicTitle = getString(
        vm,
        const ['title', 'dynamicTextViewModel', 'text', 'content'],
      );
      title = dynamicTitle.isNotEmpty ? dynamicTitle : getString(phr, const ['pageTitle']);
      final rows = getList(
        vm,
        const ['metadata', 'contentMetadataViewModel', 'metadataRows'],
      );
      subtitle = joinMetadataRows(rows, skipBoilerplate: false);
    }

    final rawItems = <dynamic>[];
    for (final rawInner in unwrapItemSections(
      collectSelectedTabItems(data, gridMode: false),
    )) {
      final inner = asMap(rawInner);
      if (inner.containsKey('playlistVideoListRenderer')) {
        rawItems.addAll(
          getList(inner, const ['playlistVideoListRenderer', 'contents']),
        );
      } else if (inner.containsKey('continuationItemRenderer') ||
          inner.containsKey('playlistVideoRenderer')) {
        rawItems.add(inner);
      }
    }

    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (!entry.containsKey('playlistVideoRenderer')) continue;

      final parsed = parseVideoRenderer(
        asMap(entry['playlistVideoRenderer']),
        preferOwnerText: false,
      );
      if (parsed == null || parsed.id.isEmpty || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }

    return (
      title: title,
      subtitle: subtitle,
      videos: out,
      continuationToken: continuationToken,
    );
  }

  /// Parses related video items from YouTube `/youtubei/v1/next` JSON.
  static List<RecommendedVideo> parseNextResponse(
    Map<String, dynamic> data, {
    required String excludeVideoId,
    int limit = 20,
  }) {
    final results = getList(data, const [
      'contents',
      'twoColumnWatchNextResults',
      'secondaryResults',
      'secondaryResults',
      'results',
    ]);
    if (results.isEmpty) return const [];

    final items = unwrapItemSections(results);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    for (final raw in items) {
      if (out.length >= limit) break;
      final map = asMap(raw);
      RecommendedVideo? parsed;
      if (map.containsKey('lockupViewModel')) {
        parsed = parseLockupViewModel(
          asMap(map['lockupViewModel']),
        );
      } else if (map.containsKey('compactVideoRenderer')) {
        parsed = parseCompactVideoRenderer(
          asMap(map['compactVideoRenderer']),
        );
      }
      if (parsed == null) continue;
      if (parsed.id.isEmpty || parsed.id == excludeVideoId || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }
    return out;
  }
}
