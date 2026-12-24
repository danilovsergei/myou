import 'models.dart';

/// Opaque YouTube Innertube feedback tokens attached to a Home recommendation card.
class VideoFeedbackTokens {
  final String? notInterested;
  final String? dontRecommendChannel;

  const VideoFeedbackTokens({
    this.notInterested,
    this.dontRecommendChannel,
  });

  bool get isEmpty => notInterested == null && dontRecommendChannel == null;

  String? tokenForAction(String action) => switch (action) {
        'not_interested' => notInterested,
        'dont_recommend_channel' => dontRecommendChannel,
        _ => null,
      };

  VideoFeedbackTokens withoutAction(String action) => switch (action) {
        'not_interested' => VideoFeedbackTokens(dontRecommendChannel: dontRecommendChannel),
        'dont_recommend_channel' => VideoFeedbackTokens(notInterested: notInterested),
        _ => this,
      };
}

/// Raised when no cached YouTube feedback token is available for the requested video/action.
class FeedbackTokenUnavailableException implements Exception {
  final String message;
  const FeedbackTokenUnavailableException(this.message);

  @override
  String toString() => message;
}

/// Pure JSON parsers and formatting helpers for YouTube Innertube API payloads.
class InnertubeParsers {
  static const String defaultSubscribeParams = 'EgIIAhgA';
  static const String defaultUnsubscribeParams = 'CgIIAhgA';
  static final RegExp _relativeDateRegex = RegExp(r'\bago\b', caseSensitive: false);

  /// Returns true when YouTube's `responseContext.serviceTrackingParams`
  /// explicitly reports `logged_in: "0"` (and never `"1"`).
  static bool isUnauthenticatedResponse(Map<String, dynamic> data) {
    final tracking = _asList(_asMap(data['responseContext'])['serviceTrackingParams']);
    var sawLoggedOut = false;
    for (final rawService in tracking) {
      final params = _asList(_asMap(rawService)['params']);
      for (final rawParam in params) {
        final param = _asMap(rawParam);
        if (param['key'] == 'logged_in') {
          final value = param['value']?.toString();
          if (value == '1') {
            return false;
          }
          if (value == '0') {
            sawLoggedOut = true;
          }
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

  static String _normalizeYouTubeLikeStatus(String raw) {
    switch (raw.trim().toUpperCase()) {
      case 'LIKE':
        return 'like';
      case 'DISLIKE':
        return 'dislike';
      default:
        return 'none';
    }
  }

  static VideoLikeInfo parseLikeInfoFromNextResponse(
    Map<String, dynamic> data, {
    required String videoId,
    required bool authenticated,
  }) {
    final primaryContents = _asList(
      _asMap(_asMap(_asMap(_asMap(data['contents'])['twoColumnWatchNextResults'])['results'])['results'])['contents'],
    );
    Map<String, dynamic> likeVm = const {};
    for (final rawItem in primaryContents) {
      final primary = _asMap(_asMap(rawItem)['videoPrimaryInfoRenderer']);
      if (primary.isEmpty) continue;
      final buttons = _asList(_asMap(_asMap(primary['videoActions'])['menuRenderer'])['topLevelButtons']);
      for (final rawBtn in buttons) {
        final seg = _asMap(_asMap(rawBtn)['segmentedLikeDislikeButtonViewModel']);
        if (seg.isNotEmpty) {
          likeVm = _asMap(_asMap(seg['likeButtonViewModel'])['likeButtonViewModel']);
          break;
        }
      }
      if (likeVm.isNotEmpty) break;
    }

    final toggle = _asMap(_asMap(likeVm['toggleButtonViewModel'])['toggleButtonViewModel']);
    final defaultTitle = _sanitizeLikeCountTitle(
      (_asMap(_asMap(toggle['defaultButtonViewModel'])['buttonViewModel'])['title'] ?? '').toString(),
    );
    final toggledTitle = _sanitizeLikeCountTitle(
      (_asMap(_asMap(toggle['toggledButtonViewModel'])['buttonViewModel'])['title'] ?? '').toString(),
    );

    var rawStatus = (_asMap(likeVm['likeStatusEntity'])['likeStatus'] ?? '').toString();
    if (rawStatus.isEmpty) {
      final mutations = _asList(_asMap(_asMap(data['frameworkUpdates'])['entityBatchUpdate'])['mutations']);
      for (final rawMutation in mutations) {
        final candidate = (_asMap(_asMap(_asMap(rawMutation)['payload'])['likeStatusEntity'])['likeStatus'] ?? '').toString();
        if (candidate.isNotEmpty) {
          rawStatus = candidate;
          break;
        }
      }
    }

    return VideoLikeInfo(
      videoId: videoId,
      status: _normalizeYouTubeLikeStatus(rawStatus),
      likeCountText: defaultTitle,
      likedCountText: toggledTitle.isNotEmpty ? toggledTitle : defaultTitle,
      authenticated: authenticated,
    );
  }

  static String _extractUnsubscribeParams(List<dynamic> actions) {
    for (final rawAct in actions) {
      final confirm = _asMap(
        _asMap(_asMap(_asMap(rawAct)['openPopupAction'])['popup'])['confirmDialogRenderer'],
      );
      final unsubEp = _asMap(
        _asMap(
          _asMap(_asMap(confirm['confirmButton'])['buttonRenderer'])['serviceEndpoint'],
        )['unsubscribeEndpoint'],
      );
      final candidate = (unsubEp['params'] ?? '').toString().trim();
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
    final header = _asMap(data['header']);
    final pageHeaderVm = _asMap(
      _asMap(_asMap(header['pageHeaderRenderer'])['content'])['pageHeaderViewModel'],
    );
    final rows = _asList(
      _asMap(_asMap(pageHeaderVm['actions'])['flexibleActionsViewModel'])['actionsRows'],
    );
    for (final rawRow in rows) {
      for (final rawAction in _asList(_asMap(rawRow)['actions'])) {
        final subVm = _asMap(_asMap(rawAction)['subscribeButtonViewModel']);
        if (subVm.isEmpty) continue;
        final subContent = _asMap(subVm['subscribeButtonContent']);
        final state = _asMap(subContent['subscribeState']);
        if (subscribeStateKey.isEmpty) {
          subscribeStateKey = (state['key'] ?? '').toString().trim();
        }
        if (subscribed == null && state['subscribed'] is bool) {
          subscribed = state['subscribed'] as bool;
        }
        final subEp = _asMap(
          _asMap(_asMap(subContent['onTapCommand'])['innertubeCommand'])['subscribeEndpoint'],
        );
        if (subscribeParams.isEmpty) {
          subscribeParams = (subEp['params'] ?? '').toString().trim();
        }
        if (unsubscribeParams.isEmpty) {
          final unsubContent = _asMap(subVm['unsubscribeButtonContent']);
          final unsubActions = _asList(
            _asMap(
              _asMap(_asMap(unsubContent['onTapCommand'])['innertubeCommand'])[
                  'signalServiceEndpoint'],
            )['actions'],
          );
          unsubscribeParams = _extractUnsubscribeParams(unsubActions);
        }
      }
    }

    // 2. Fallback to legacy c4TabbedHeaderRenderer.subscribeButton.subscribeButtonRenderer.
    final legacySub = _asMap(
      _asMap(_asMap(header['c4TabbedHeaderRenderer'])['subscribeButton'])['subscribeButtonRenderer'],
    );
    if (legacySub.isNotEmpty) {
      if (subscribed == null && legacySub['subscribed'] is bool) {
        subscribed = legacySub['subscribed'] as bool;
      }
      if (subscribeParams.isEmpty) {
        for (final rawEp in _asList(legacySub['onSubscribeEndpoints'])) {
          final candidate =
              (_asMap(_asMap(rawEp)['subscribeEndpoint'])['params'] ?? '').toString().trim();
          if (candidate.isNotEmpty) {
            subscribeParams = candidate;
            break;
          }
        }
      }
      if (unsubscribeParams.isEmpty) {
        for (final rawEp in _asList(legacySub['onUnsubscribeEndpoints'])) {
          final actions = _asList(_asMap(_asMap(rawEp)['signalServiceEndpoint'])['actions']);
          unsubscribeParams = _extractUnsubscribeParams(actions);
          if (unsubscribeParams.isNotEmpty) break;
        }
      }
    }

    // 3. Reconcile with frameworkUpdates subscriptionStateEntity only when key matches
    //    the header button (or as fallback when header supplied no boolean state).
    final mutations = _asList(
      _asMap(_asMap(data['frameworkUpdates'])['entityBatchUpdate'])['mutations'],
    );
    bool? fallbackEntitySubscribed;
    for (final rawMutation in mutations) {
      final entity = _asMap(_asMap(_asMap(rawMutation)['payload'])['subscriptionStateEntity']);
      if (entity['subscribed'] is! bool) continue;
      final entityKey = (entity['key'] ?? '').toString().trim();
      final entityVal = entity['subscribed'] as bool;
      if (subscribeStateKey.isNotEmpty && entityKey == subscribeStateKey) {
        subscribed = entityVal;
        break;
      }
      fallbackEntitySubscribed ??= entityVal;
    }
    subscribed ??= fallbackEntitySubscribed;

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
  static ({List<String> channels, String? continuationToken})
      parseBrowseSubscribedChannelsResponse(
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
  static ({List<ChannelSummary> channels, String? continuationToken})
      parseBrowseSubscribedChannelDetailsResponse(
    Map<String, dynamic> data, {
    int limit = 500,
  }) {
    final rawItems = _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false));
    final seenIds = <String>{};
    final seenNames = <String>{};
    final out = <ChannelSummary>[];
    String? continuationToken;

    void handleChannelEntry(Map<String, dynamic> entry) {
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        return;
      }
      if (out.length >= limit) return;
      final renderer = entry.containsKey('channelRenderer')
          ? _asMap(entry['channelRenderer'])
          : (entry.containsKey('gridChannelRenderer')
              ? _asMap(entry['gridChannelRenderer'])
              : const <String, dynamic>{});
      if (renderer.isEmpty) return;
      final name = _extractText(renderer['title']).trim();
      if (name.isEmpty) return;
      final channelId = (renderer['channelId'] ?? '').toString().trim();
      final lowerName = name.toLowerCase();
      if (channelId.isNotEmpty) {
        if (!seenIds.add(channelId)) return;
      } else if (!seenNames.add(lowerName)) {
        return;
      }
      final avatarUrl = _pickLargestThumbnailOrEmpty(
        _asList(_asMap(renderer['thumbnail'])['thumbnails']),
      );
      out.add(
        ChannelSummary(
          channelId: channelId,
          name: name,
          avatarUrl: avatarUrl,
          isSubscribed: true,
        ),
      );
    }

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('shelfRenderer')) {
        final shelfContent = _asMap(_asMap(entry['shelfRenderer'])['content']);
        final expandedItems = _asList(
          _asMap(shelfContent['expandedShelfContentsRenderer'])['items'],
        );
        final gridItems = _asList(_asMap(shelfContent['gridRenderer'])['items']);
        for (final child in [...expandedItems, ...gridItems]) {
          handleChannelEntry(_asMap(child));
        }
        continue;
      }
      if (entry.containsKey('gridRenderer')) {
        for (final child in _asList(_asMap(entry['gridRenderer'])['items'])) {
          handleChannelEntry(_asMap(child));
        }
        continue;
      }
      handleChannelEntry(entry);
    }

    return (channels: out, continuationToken: continuationToken);
  }

  /// Normalizes YouTube watch progress for thumbnail display and playback resume.
  static ({int? watchedPercent, int? resumePositionSeconds}) normalizeWatchProgress({
    required bool isLive,
    int? rawPercent,
    int? rawStartSeconds,
    int? durationSeconds,
  }) {
    if (isLive) {
      return (watchedPercent: null, resumePositionSeconds: null);
    }
    final percent = (rawPercent != null && rawPercent > 0)
        ? (rawPercent > 100 ? 100 : rawPercent)
        : null;

    int? candidate;
    if (rawStartSeconds != null && rawStartSeconds > 0) {
      candidate = rawStartSeconds;
    } else if (percent != null &&
        percent < 95 &&
        durationSeconds != null &&
        durationSeconds > 0) {
      candidate = ((durationSeconds * percent) / 100).round();
    }

    int? resumeSec = candidate;
    if (resumeSec != null &&
        (resumeSec <= 0 ||
            (percent != null && percent >= 95) ||
            (durationSeconds != null &&
                durationSeconds > 0 &&
                resumeSec >= durationSeconds - 5))) {
      resumeSec = null;
    }

    return (watchedPercent: percent, resumePositionSeconds: resumeSec);
  }

  static bool _isShortVideoRenderer(Map<String, dynamic> vr) =>
      _asMap(vr['navigationEndpoint']).containsKey('reelWatchEndpoint');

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
    final rawItems = _collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    final feedbackTokens = <String, VideoFeedbackTokens>{};
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = _asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      RecommendedVideo? parsed;
      VideoFeedbackTokens? tokens;
      if (itemMap.containsKey('lockupViewModel')) {
        final vm = _asMap(itemMap['lockupViewModel']);
        if (includeFeedback) {
          tokens = _extractLockupFeedbackTokens(vm);
        }
        parsed = _parseLockupViewModel(vm, feedbackTokens: tokens);
      } else if (itemMap.containsKey('videoRenderer')) {
        final vr = _asMap(itemMap['videoRenderer']);
        if (!_isShortVideoRenderer(vr)) {
          if (includeFeedback) {
            tokens = _extractVideoRendererFeedbackTokens(vr);
          }
          parsed = _parseVideoRenderer(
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

  static VideoFeedbackTokens _extractLockupFeedbackTokens(Map<String, dynamic> vm) {
    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final showSheet = _asMap(
      _asMap(
        _asMap(_asMap(metaVm['menuButton'])['buttonViewModel'])['onTap'],
      )['innertubeCommand'],
    )['showSheetCommand'];
    final sheetContent = _asMap(
      _asMap(
        _asMap(_asMap(showSheet)['panelLoadingStrategy'])['inlineContent'],
      )['sheetViewModel'],
    )['content'];
    final items = _asList(_asMap(_asMap(sheetContent)['listViewModel'])['listItems']);

    String? notInterested;
    String? dontRecommendChannel;
    for (final rawItem in items) {
      final li = _asMap(_asMap(rawItem)['listItemViewModel']);
      if (li.isEmpty) continue;
      final endpoint = _asMap(
        _asMap(
          _asMap(
            _asMap(_asMap(li['rendererContext'])['commandContext'])['onTap'],
          )['innertubeCommand'],
        )['feedbackEndpoint'],
      );
      final token = (endpoint['feedbackToken'] ?? '').toString().trim();
      if (token.isEmpty) continue;

      final sources = _asList(_asMap(li['leadingImage'])['sources']);
      final iconName = sources.isNotEmpty
          ? (_asMap(_asMap(sources.first)['clientResource'])['imageName'] ?? '')
              .toString()
              .trim()
              .toUpperCase()
          : '';
      final title = (_asMap(li['title'])['content'] ?? '').toString().trim().toLowerCase();

      if (iconName == 'HIDE' || title == 'not interested') {
        notInterested ??= token;
      } else if (iconName == 'REMOVE' || title == "don't recommend channel") {
        dontRecommendChannel ??= token;
      }
    }
    return VideoFeedbackTokens(
      notInterested: notInterested,
      dontRecommendChannel: dontRecommendChannel,
    );
  }

  static VideoFeedbackTokens _extractVideoRendererFeedbackTokens(Map<String, dynamic> vr) {
    final items = _asList(_asMap(_asMap(vr['menu'])['menuRenderer'])['items']);
    String? notInterested;
    String? dontRecommendChannel;
    for (final rawItem in items) {
      final msr = _asMap(_asMap(rawItem)['menuServiceItemRenderer']);
      if (msr.isEmpty) continue;
      final token = (_asMap(
        _asMap(msr['serviceEndpoint'])['feedbackEndpoint'],
      )['feedbackToken'] ??
              '')
          .toString()
          .trim();
      if (token.isEmpty) continue;

      final iconType = (_asMap(msr['icon'])['iconType'] ?? '').toString().trim().toUpperCase();
      final title = _extractText(msr['text']).toLowerCase();
      if (iconType == 'NOT_INTERESTED' || iconType == 'HIDE' || title == 'not interested') {
        notInterested ??= token;
      } else if (iconType == 'REMOVE_CIRCLE_OUTLINE' ||
          iconType == 'REMOVE' ||
          title == "don't recommend channel") {
        dontRecommendChannel ??= token;
      }
    }
    return VideoFeedbackTokens(
      notInterested: notInterested,
      dontRecommendChannel: dontRecommendChannel,
    );
  }

  /// Parses video items and continuation token from YouTube `/youtubei/v1/browse` (`FEhistory`) JSON.
  static ({List<RecommendedVideo> videos, String? continuationToken})
      parseBrowseHistoryResponse(
    Map<String, dynamic> data, {
    int limit = 30,
  }) {
    final rawItems = _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false));
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (entry.containsKey('reelShelfRenderer') || entry.containsKey('shortsLockupViewModel')) {
        continue;
      }

      RecommendedVideo? parsed;
      if (entry.containsKey('lockupViewModel')) {
        parsed = _parseLockupViewModel(_asMap(entry['lockupViewModel']));
      } else if (entry.containsKey('videoRenderer')) {
        final vr = _asMap(entry['videoRenderer']);
        if (!_isShortVideoRenderer(vr)) {
          parsed = _parseVideoRenderer(vr, preferOwnerText: true);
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
    final rawItems = _collectSelectedTabItems(data, gridMode: true);
    final seen = <String>{};
    final out = <PlaylistSummary>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;

      final content = _asMap(entry['richItemRenderer'])['content'];
      final itemMap = content is Map<String, dynamic> ? content : entry;
      if (!itemMap.containsKey('lockupViewModel')) continue;

      final parsed = _parsePlaylistLockupViewModel(_asMap(itemMap['lockupViewModel']));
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
    final header = _asMap(data['header']);
    String title = '';
    String subtitle = '';
    if (header.containsKey('playlistHeaderRenderer')) {
      final phr = _asMap(header['playlistHeaderRenderer']);
      title = _extractText(phr['title']);
      subtitle = _extractText(phr['numVideosText']);
    } else if (header.containsKey('pageHeaderRenderer')) {
      final phr = _asMap(header['pageHeaderRenderer']);
      final vm = _asMap(_asMap(phr['content'])['pageHeaderViewModel']);
      final dynamicTitle =
          (_asMap(_asMap(_asMap(vm['title'])['dynamicTextViewModel'])['text'])['content'] ?? '')
              .toString()
              .trim();
      title = dynamicTitle.isNotEmpty
          ? dynamicTitle
          : (phr['pageTitle'] ?? '').toString().trim();
      final rows = _asList(_asMap(_asMap(vm['metadata'])['contentMetadataViewModel'])['metadataRows']);
      subtitle = _joinMetadataRows(rows, skipBoilerplate: false);
    }

    final rawItems = <dynamic>[];
    for (final rawInner in _unwrapItemSections(_collectSelectedTabItems(data, gridMode: false))) {
      final inner = _asMap(rawInner);
      if (inner.containsKey('playlistVideoListRenderer')) {
        rawItems.addAll(_asList(_asMap(inner['playlistVideoListRenderer'])['contents']));
      } else if (inner.containsKey('continuationItemRenderer') ||
          inner.containsKey('playlistVideoRenderer')) {
        rawItems.add(inner);
      }
    }

    final seen = <String>{};
    final out = <RecommendedVideo>[];
    String? continuationToken;

    for (final raw in rawItems) {
      final entry = _asMap(raw);
      if (entry.containsKey('continuationItemRenderer')) {
        final token = _extractContinuationToken(entry);
        if (token != null) continuationToken ??= token;
        continue;
      }
      if (out.length >= limit) continue;
      if (!entry.containsKey('playlistVideoRenderer')) continue;

      final parsed = _parseVideoRenderer(
        _asMap(entry['playlistVideoRenderer']),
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

  static List<dynamic> _collectSelectedTabItems(
    Map<String, dynamic> data, {
    required bool gridMode,
  }) {
    final rawItems = <dynamic>[];
    final tabs = _asList(_asMap(_asMap(data['contents'])['twoColumnBrowseResultsRenderer'])['tabs']);
    for (final rawTab in tabs) {
      final tr = _asMap(_asMap(rawTab)['tabRenderer']);
      if (tr['selected'] == true) {
        final content = _asMap(tr['content']);
        rawItems.addAll(
          _asList(_asMap(content[gridMode ? 'richGridRenderer' : 'sectionListRenderer'])['contents']),
        );
        break;
      }
    }
    for (final rawAction in _asList(data['onResponseReceivedActions'])) {
      final action = _asMap(_asMap(rawAction)['appendContinuationItemsAction']);
      rawItems.addAll(_asList(action['continuationItems']));
    }
    return rawItems;
  }

  static List<dynamic> _unwrapItemSections(List<dynamic> items) {
    final unwrapped = <dynamic>[];
    for (final raw in items) {
      final entry = _asMap(raw);
      if (entry.containsKey('itemSectionRenderer')) {
        unwrapped.addAll(_asList(_asMap(entry['itemSectionRenderer'])['contents']));
      } else {
        unwrapped.add(entry);
      }
    }
    return unwrapped;
  }

  static String? _extractContinuationToken(Map<String, dynamic> entry) {
    final token = (_asMap(
      _asMap(_asMap(entry['continuationItemRenderer'])['continuationEndpoint'])[
          'continuationCommand'],
    )['token'] ??
            '')
        .toString()
        .trim();
    return token.isEmpty ? null : token;
  }

  static PlaylistSummary? _parsePlaylistLockupViewModel(Map<String, dynamic> vm) {
    final contentType = (vm['contentType'] ?? '').toString();
    if (contentType != 'LOCKUP_CONTENT_TYPE_PLAYLIST') return null;

    final id = (vm['contentId'] ?? '').toString().trim();
    if (id.isEmpty) return null;

    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final title = (_asMap(metaVm['title'])['content'] ?? '').toString().trim();
    if (title.isEmpty) return null;

    final rows = _asList(_asMap(_asMap(metaVm['metadata'])['contentMetadataViewModel'])['metadataRows']);
    final subtitle = _joinMetadataRows(rows, skipBoilerplate: true);

    final primaryThumb = _asMap(
      _asMap(_asMap(vm['contentImage'])['collectionThumbnailViewModel'])['primaryThumbnail'],
    )['thumbnailViewModel'];
    final thumbVm = _asMap(primaryThumb ?? _asMap(vm['contentImage'])['thumbnailViewModel']);
    final thumbnailUrl = _pickLargestThumbnailOrEmpty(_asList(_asMap(thumbVm['image'])['sources']));

    String videoCountText = '';
    for (final rawOverlay in _asList(thumbVm['overlays'])) {
      final badges = _asList(
        _asMap(_asMap(rawOverlay)['thumbnailOverlayBadgeViewModel'])['thumbnailBadges'],
      );
      for (final rawBadge in badges) {
        final text = (_asMap(_asMap(rawBadge)['thumbnailBadgeViewModel'])['text'] ?? '')
            .toString()
            .trim();
        if (text.isNotEmpty) {
          videoCountText = text;
          break;
        }
      }
      if (videoCountText.isNotEmpty) break;
    }

    return PlaylistSummary(
      id: id,
      title: title,
      subtitle: subtitle,
      thumbnailUrl: thumbnailUrl,
      videoCountText: videoCountText,
    );
  }

  static String _joinMetadataRows(List<dynamic> rows, {required bool skipBoilerplate}) {
    final parts = <String>[];
    for (final rawRow in rows) {
      for (final rawPart in _asList(_asMap(rawRow)['metadataParts'])) {
        final text = (_asMap(_asMap(rawPart)['text'])['content'] ?? '').toString().trim();
        if (text.isEmpty) continue;
        if (skipBoilerplate) {
          final lower = text.toLowerCase();
          if (lower == 'playlist' || lower == 'view full playlist') continue;
        }
        parts.add(text);
      }
    }
    return parts.join(' • ');
  }

  /// Parses related video items from YouTube `/youtubei/v1/next` JSON.
  static List<RecommendedVideo> parseNextResponse(
    Map<String, dynamic> data, {
    required String excludeVideoId,
    int limit = 20,
  }) {
    final results = _asList(
      _asMap(
        _asMap(
          _asMap(_asMap(data['contents'])['twoColumnWatchNextResults'])['secondaryResults'],
        )['secondaryResults'],
      )['results'],
    );
    if (results.isEmpty) return const [];

    final items = _unwrapItemSections(results);
    final seen = <String>{};
    final out = <RecommendedVideo>[];
    for (final raw in items) {
      if (out.length >= limit) break;
      final map = _asMap(raw);
      RecommendedVideo? parsed;
      if (map.containsKey('lockupViewModel')) {
        parsed = _parseLockupViewModel(_asMap(map['lockupViewModel']));
      } else if (map.containsKey('compactVideoRenderer')) {
        parsed = _parseCompactVideoRenderer(_asMap(map['compactVideoRenderer']));
      }
      if (parsed == null) continue;
      if (parsed.id.isEmpty || parsed.id == excludeVideoId || !seen.add(parsed.id)) {
        continue;
      }
      out.add(parsed);
    }
    return out;
  }

  static RecommendedVideo? _parseLockupViewModel(
    Map<String, dynamic> vm, {
    VideoFeedbackTokens? feedbackTokens,
  }) {
    final contentType = (vm['contentType'] ?? '').toString();
    if (contentType.isNotEmpty && contentType != 'LOCKUP_CONTENT_TYPE_VIDEO') {
      return null;
    }
    final videoId = (vm['contentId'] ?? '').toString().trim();
    if (videoId.isEmpty) return null;

    final metaVm = _asMap(_asMap(vm['metadata'])['lockupMetadataViewModel']);
    final title = (_asMap(metaVm['title'])['content'] ?? '').toString().trim();
    if (title.isEmpty) return null;

    final rows = _asList(_asMap(_asMap(metaVm['metadata'])['contentMetadataViewModel'])['metadataRows']);
    final channel = _firstTextFromRow(rows, 0);
    final uploadDate = _extractRelativeDate(rows);
    final onTap = _asMap(
      _asMap(
        _asMap(_asMap(metaVm['image'])['decoratedAvatarViewModel'])['rendererContext'],
      )['commandContext'],
    )['onTap'];
    final browseEndpoint = _asMap(_asMap(_asMap(onTap)['innertubeCommand'])['browseEndpoint']);
    final channelId = (browseEndpoint['browseId'] ?? '').toString();

    final thumbVm = _asMap(_asMap(vm['contentImage'])['thumbnailViewModel']);
    final thumbnailUrl = _pickLargestThumbnail(
      _asList(_asMap(thumbVm['image'])['sources']),
      videoId,
    );

    String badgeText = '';
    var isLive = false;
    int? rawPercent;
    for (final overlay in _asList(thumbVm['overlays'])) {
      final overlayMap = _asMap(overlay);
      final bottom = _asMap(overlayMap['thumbnailBottomOverlayViewModel']);
      if (rawPercent == null) {
        final progressVm = _asMap(_asMap(bottom['progressBar'])['thumbnailOverlayProgressBarViewModel']);
        final directProgressVm = _asMap(overlayMap['thumbnailOverlayProgressBarViewModel']);
        final pctNum = progressVm['startPercent'] ?? directProgressVm['startPercent'];
        if (pctNum is num) rawPercent = pctNum.round();
      }
      if (badgeText.isEmpty) {
        final badges = _asList(bottom['badges']);
        for (final b in badges) {
          final bvm = _asMap(_asMap(b)['thumbnailBadgeViewModel']);
          final text = (bvm['text'] ?? '').toString().trim();
          final style = (bvm['badgeStyle'] ?? '').toString();
          if (text.isNotEmpty) {
            badgeText = text;
            if (style.contains('LIVE') || text.toUpperCase() == 'LIVE') {
              isLive = true;
            }
            break;
          }
        }
      }
    }

    final onTapWatch = _asMap(
      _asMap(
        _asMap(_asMap(vm['rendererContext'])['commandContext'])['onTap'],
      )['innertubeCommand'],
    )['watchEndpoint'];
    final inlineWatch = _asMap(
      _asMap(
        _asMap(_asMap(vm['itemPlayback'])['inlinePlayerData'])['onSelect'],
      )['innertubeCommand'],
    )['watchEndpoint'];
    final startNum =
        _asMap(onTapWatch)['startTimeSeconds'] ?? _asMap(inlineWatch)['startTimeSeconds'];
    final rawStartSeconds = startNum is num ? startNum.round() : null;

    final durationSeconds = isLive ? null : parseDurationText(badgeText);
    final progress = normalizeWatchProgress(
      isLive: isLive,
      rawPercent: rawPercent,
      rawStartSeconds: rawStartSeconds,
      durationSeconds: durationSeconds,
    );
    return RecommendedVideo(
      id: videoId,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: thumbnailUrl,
      durationSeconds: durationSeconds,
      durationText: isLive ? 'LIVE' : badgeText,
      isLive: isLive,
      uploadDate: uploadDate,
      watchedPercent: progress.watchedPercent,
      resumePositionSeconds: progress.resumePositionSeconds,
      canMarkNotInterested: feedbackTokens?.notInterested != null,
      canDontRecommendChannel: feedbackTokens?.dontRecommendChannel != null,
    );
  }

  static RecommendedVideo? _parseCompactVideoRenderer(Map<String, dynamic> r) =>
      _parseVideoRenderer(r, preferOwnerText: false);

  static RecommendedVideo? _parseVideoRenderer(
    Map<String, dynamic> r, {
    required bool preferOwnerText,
    VideoFeedbackTokens? feedbackTokens,
  }) {
    final videoId = (r['videoId'] ?? '').toString().trim();
    if (videoId.isEmpty) return null;

    final title = _extractText(r['title']);
    if (title.isEmpty) return null;

    final bylineNode = preferOwnerText
        ? (r['ownerText'] ?? r['shortBylineText'])
        : (r['shortBylineText'] ?? r['ownerText']);
    final bylineRuns = _asList(_asMap(bylineNode)['runs']);
    final firstRun = bylineRuns.isNotEmpty ? _asMap(bylineRuns.first) : const <String, dynamic>{};
    final channel = (firstRun['text'] ?? _extractText(bylineNode)).toString().trim();
    final channelId = (_asMap(_asMap(firstRun['navigationEndpoint'])['browseEndpoint'])['browseId'] ?? '')
        .toString();

    final thumbnailUrl = _pickLargestThumbnail(
      _asList(_asMap(r['thumbnail'])['thumbnails']),
      videoId,
    );
    final rawLengthText = _extractText(r['lengthText']);
    final isLive = rawLengthText.toUpperCase() == 'LIVE';
    var lengthText = rawLengthText;
    int? durationSeconds = isLive ? null : parseDurationText(rawLengthText);
    if (!isLive && durationSeconds == null) {
      final fallbackSec = int.tryParse((r['lengthSeconds'] ?? '').toString().trim());
      if (fallbackSec != null && fallbackSec > 0) {
        durationSeconds = fallbackSec;
        lengthText = formatDurationSeconds(fallbackSec);
      }
    }
    var uploadDate = _extractText(r['publishedTimeText']).replaceAll('\u00a0', ' ');
    if (uploadDate.isEmpty) {
      final infoText = _extractText(r['videoInfo']).replaceAll('\u00a0', ' ');
      for (final segment in infoText.split('•')) {
        final trimmed = segment.trim();
        if (trimmed.isNotEmpty && _relativeDateRegex.hasMatch(trimmed)) {
          uploadDate = trimmed;
          break;
        }
      }
    }

    int? rawPercent;
    for (final overlay in _asList(r['thumbnailOverlays'])) {
      final resumeRenderer = _asMap(_asMap(overlay)['thumbnailOverlayResumePlaybackRenderer']);
      final pctNum = resumeRenderer['percentDurationWatched'];
      if (pctNum is num) {
        rawPercent = pctNum.round();
        break;
      }
    }
    final startNum = _asMap(_asMap(r['navigationEndpoint'])['watchEndpoint'])['startTimeSeconds'];
    final rawStartSeconds = startNum is num ? startNum.round() : null;
    final progress = normalizeWatchProgress(
      isLive: isLive,
      rawPercent: rawPercent,
      rawStartSeconds: rawStartSeconds,
      durationSeconds: durationSeconds,
    );

    return RecommendedVideo(
      id: videoId,
      title: title,
      channel: channel,
      channelId: channelId,
      thumbnailUrl: thumbnailUrl,
      durationSeconds: durationSeconds,
      durationText: isLive ? 'LIVE' : lengthText,
      isLive: isLive,
      uploadDate: uploadDate,
      watchedPercent: progress.watchedPercent,
      resumePositionSeconds: progress.resumePositionSeconds,
      canMarkNotInterested: feedbackTokens?.notInterested != null,
      canDontRecommendChannel: feedbackTokens?.dontRecommendChannel != null,
    );
  }

  /// Formats integer seconds as `"M:SS"` or `"H:MM:SS"`.
  static String formatDurationSeconds(int seconds) {
    final safe = seconds < 0 ? 0 : seconds;
    final h = safe ~/ 3600;
    final m = (safe % 3600) ~/ 60;
    final s = safe % 60;
    if (h > 0) {
      return '$h:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
    }
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Parses `"MM:SS"` or `"H:MM:SS"` into integer seconds, returning `null` if invalid.
  static int? parseDurationText(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final parts = trimmed.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    var total = 0;
    for (final p in parts) {
      final value = int.tryParse(p);
      if (value == null || value < 0) return null;
      total = total * 60 + value;
    }
    return total;
  }

  static String _pickLargestThumbnailOrEmpty(List<dynamic> sources) {
    String bestUrl = '';
    var bestWidth = -1;
    for (final item in sources) {
      final m = _asMap(item);
      final rawUrl = (m['url'] ?? '').toString().trim();
      if (rawUrl.isEmpty) continue;
      final width = (m['width'] as num?)?.toInt() ?? 0;
      if (width >= bestWidth) {
        bestWidth = width;
        bestUrl = rawUrl.startsWith('//') ? 'https:$rawUrl' : rawUrl;
      }
    }
    return bestUrl;
  }

  static String _pickLargestThumbnail(List<dynamic> sources, String videoId) {
    final best = _pickLargestThumbnailOrEmpty(sources);
    if (best.isNotEmpty) return best;
    return 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';
  }

  static String _firstTextFromRow(List<dynamic> rows, int index) {
    if (index < 0 || index >= rows.length) return '';
    final parts = _asList(_asMap(rows[index])['metadataParts']);
    if (parts.isEmpty) return '';
    return (_asMap(_asMap(parts.first)['text'])['content'] ?? '').toString().trim();
  }

  static String _extractRelativeDate(List<dynamic> rows) {
    for (var i = 1; i < rows.length; i++) {
      final parts = _asList(_asMap(rows[i])['metadataParts']);
      for (final p in parts) {
        final raw = (_asMap(_asMap(p)['text'])['content'] ?? '').toString();
        final normalized = raw.replaceAll('\u00a0', ' ').trim();
        if (normalized.isNotEmpty && _relativeDateRegex.hasMatch(normalized)) {
          return normalized;
        }
      }
    }
    return '';
  }

  static String _extractText(dynamic node) {
    final map = _asMap(node);
    final simple = (map['simpleText'] ?? '').toString().trim();
    if (simple.isNotEmpty) return simple;
    final runs = _asList(map['runs']);
    if (runs.isEmpty) return '';
    return runs.map((r) => (_asMap(r)['text'] ?? '').toString()).join().trim();
  }

  static Map<String, dynamic> _asMap(dynamic value) =>
      value is Map<String, dynamic> ? value : const {};

  static List<dynamic> _asList(dynamic value) => value is List<dynamic> ? value : const [];
}
