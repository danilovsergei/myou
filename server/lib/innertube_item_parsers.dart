import 'package:myou_protocol/myou_protocol.dart';

import 'media_format_utils.dart';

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

final RegExp _relativeDateRegex = RegExp(r'\bago\b', caseSensitive: false);

dynamic getPath(dynamic root, List<Object> path) {
  dynamic current = root;
  for (final key in path) {
    if (key is String && current is Map) {
      current = current[key];
    } else if (key is int && current is List && key >= 0 && key < current.length) {
      current = current[key];
    } else {
      return null;
    }
  }
  return current;
}

Map<String, dynamic> getMap(dynamic root, List<Object> path) => asMap(getPath(root, path));

List<dynamic> getList(dynamic root, List<Object> path) => asList(getPath(root, path));

String getString(dynamic root, List<Object> path) => (getPath(root, path) ?? '').toString().trim();

Map<String, dynamic> asMap(dynamic value) => value is Map<String, dynamic> ? value : const {};

List<dynamic> asList(dynamic value) => value is List<dynamic> ? value : const [];

bool isShortVideoRenderer(Map<String, dynamic> vr) =>
    asMap(vr['navigationEndpoint']).containsKey('reelWatchEndpoint');

List<dynamic> collectSelectedTabItems(
  Map<String, dynamic> data, {
  required bool gridMode,
}) {
  final rawItems = <dynamic>[];
  final tabs = getList(data, const ['contents', 'twoColumnBrowseResultsRenderer', 'tabs']);
  for (final rawTab in tabs) {
    final tr = getMap(rawTab, const ['tabRenderer']);
    if (tr['selected'] == true) {
      rawItems.addAll(
        getList(tr, ['content', gridMode ? 'richGridRenderer' : 'sectionListRenderer', 'contents']),
      );
      break;
    }
  }
  for (final rawAction in getList(data, const ['onResponseReceivedActions'])) {
    rawItems
        .addAll(getList(rawAction, const ['appendContinuationItemsAction', 'continuationItems']));
  }
  return rawItems;
}

List<dynamic> unwrapItemSections(List<dynamic> items) {
  final unwrapped = <dynamic>[];
  for (final raw in items) {
    final entry = asMap(raw);
    if (entry.containsKey('itemSectionRenderer')) {
      unwrapped.addAll(getList(entry, const ['itemSectionRenderer', 'contents']));
    } else {
      unwrapped.add(entry);
    }
  }
  return unwrapped;
}

String? extractContinuationToken(Map<String, dynamic> entry) {
  final token = getString(entry, const [
    'continuationItemRenderer',
    'continuationEndpoint',
    'continuationCommand',
    'token',
  ]);
  return token.isEmpty ? null : token;
}

VideoFeedbackTokens extractLockupFeedbackTokens(Map<String, dynamic> vm) {
  final items = getList(vm, const [
    'metadata',
    'lockupMetadataViewModel',
    'menuButton',
    'buttonViewModel',
    'onTap',
    'innertubeCommand',
    'showSheetCommand',
    'panelLoadingStrategy',
    'inlineContent',
    'sheetViewModel',
    'content',
    'listViewModel',
    'listItems',
  ]);

  String? notInterested;
  String? dontRecommendChannel;
  for (final rawItem in items) {
    final li = getMap(rawItem, const ['listItemViewModel']);
    if (li.isEmpty) continue;
    final token = getString(li, const [
      'rendererContext',
      'commandContext',
      'onTap',
      'innertubeCommand',
      'feedbackEndpoint',
      'feedbackToken',
    ]);
    if (token.isEmpty) continue;

    final iconName = getString(
      li,
      const ['leadingImage', 'sources', 0, 'clientResource', 'imageName'],
    ).toUpperCase();
    final title = getString(li, const ['title', 'content']).toLowerCase();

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

VideoFeedbackTokens extractVideoRendererFeedbackTokens(Map<String, dynamic> vr) {
  final items = getList(vr, const ['menu', 'menuRenderer', 'items']);
  String? notInterested;
  String? dontRecommendChannel;
  for (final rawItem in items) {
    final msr = getMap(rawItem, const ['menuServiceItemRenderer']);
    if (msr.isEmpty) continue;
    final token = getString(msr, const ['serviceEndpoint', 'feedbackEndpoint', 'feedbackToken']);
    if (token.isEmpty) continue;

    final iconType = getString(msr, const ['icon', 'iconType']).toUpperCase();
    final title = extractText(msr['text']).toLowerCase();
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

/// Normalizes YouTube watch progress for thumbnail display and playback resume.
({int? watchedPercent, int? resumePositionSeconds}) normalizeWatchProgress({
  required bool isLive,
  int? rawPercent,
  int? rawStartSeconds,
  int? durationSeconds,
}) {
  if (isLive) {
    return (watchedPercent: null, resumePositionSeconds: null);
  }
  final percent =
      (rawPercent != null && rawPercent > 0) ? (rawPercent > 100 ? 100 : rawPercent) : null;

  int? candidate;
  if (rawStartSeconds != null && rawStartSeconds > 0) {
    candidate = rawStartSeconds;
  } else if (percent != null && percent < 95 && durationSeconds != null && durationSeconds > 0) {
    candidate = ((durationSeconds * percent) / 100).round();
  }

  int? resumeSec = candidate;
  if (resumeSec != null &&
      (resumeSec <= 0 ||
          (percent != null && percent >= 95) ||
          (durationSeconds != null && durationSeconds > 0 && resumeSec >= durationSeconds - 5))) {
    resumeSec = null;
  }

  return (watchedPercent: percent, resumePositionSeconds: resumeSec);
}

PlaylistSummary? parsePlaylistLockupViewModel(Map<String, dynamic> vm) {
  final contentType = (vm['contentType'] ?? '').toString();
  if (contentType != 'LOCKUP_CONTENT_TYPE_PLAYLIST') return null;

  final id = getString(vm, const ['contentId']);
  if (id.isEmpty) return null;

  final metaVm = getMap(vm, const ['metadata', 'lockupMetadataViewModel']);
  final title = getString(metaVm, const ['title', 'content']);
  if (title.isEmpty) return null;

  final rows = getList(metaVm, const ['metadata', 'contentMetadataViewModel', 'metadataRows']);
  final subtitle = joinMetadataRows(rows, skipBoilerplate: true);

  final primaryThumb = getPath(vm, const [
    'contentImage',
    'collectionThumbnailViewModel',
    'primaryThumbnail',
    'thumbnailViewModel',
  ]);
  final thumbVm = asMap(primaryThumb ?? getPath(vm, const ['contentImage', 'thumbnailViewModel']));
  final thumbnailUrl = pickLargestThumbnail(
    getList(thumbVm, const ['image', 'sources']),
  );

  String videoCountText = '';
  for (final rawOverlay in getList(thumbVm, const ['overlays'])) {
    final badges = getList(rawOverlay, const ['thumbnailOverlayBadgeViewModel', 'thumbnailBadges']);
    for (final rawBadge in badges) {
      final text = getString(rawBadge, const ['thumbnailBadgeViewModel', 'text']);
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

String joinMetadataRows(List<dynamic> rows, {required bool skipBoilerplate}) {
  final parts = <String>[];
  for (final rawRow in rows) {
    for (final rawPart in getList(rawRow, const ['metadataParts'])) {
      final text = getString(rawPart, const ['text', 'content']);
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

RecommendedVideo? parseLockupViewModel(
  Map<String, dynamic> vm, {
  VideoFeedbackTokens? feedbackTokens,
}) {
  final contentType = (vm['contentType'] ?? '').toString();
  if (contentType.isNotEmpty && contentType != 'LOCKUP_CONTENT_TYPE_VIDEO') {
    return null;
  }
  final videoId = (vm['contentId'] ?? '').toString().trim();
  if (videoId.isEmpty) return null;

  final metaVm = getMap(vm, const ['metadata', 'lockupMetadataViewModel']);
  final title = getString(metaVm, const ['title', 'content']);
  if (title.isEmpty) return null;

  final rows = getList(metaVm, const ['metadata', 'contentMetadataViewModel', 'metadataRows']);
  final channel = firstTextFromRow(rows, 0);
  final uploadDate = extractRelativeDate(rows);
  final channelId = getString(metaVm, const [
    'image',
    'decoratedAvatarViewModel',
    'rendererContext',
    'commandContext',
    'onTap',
    'innertubeCommand',
    'browseEndpoint',
    'browseId',
  ]);

  final thumbVm = getMap(vm, const ['contentImage', 'thumbnailViewModel']);
  final thumbnailUrl = pickLargestThumbnail(
    getList(thumbVm, const ['image', 'sources']),
    fallbackVideoId: videoId,
  );

  String badgeText = '';
  var isLive = false;
  int? rawPercent;
  for (final overlay in getList(thumbVm, const ['overlays'])) {
    final overlayMap = asMap(overlay);
    final bottom = getMap(overlayMap, const ['thumbnailBottomOverlayViewModel']);
    if (rawPercent == null) {
      final pctNum = getPath(bottom,
              const ['progressBar', 'thumbnailOverlayProgressBarViewModel', 'startPercent']) ??
          getPath(overlayMap, const ['thumbnailOverlayProgressBarViewModel', 'startPercent']);
      if (pctNum is num) rawPercent = pctNum.round();
    }
    if (badgeText.isEmpty) {
      for (final b in getList(bottom, const ['badges'])) {
        final bvm = getMap(b, const ['thumbnailBadgeViewModel']);
        final text = getString(bvm, const ['text']);
        final style = (bvm['badgeStyle'] ?? '').toString();
        if (text.isNotEmpty) {
          final isLiveBadge = style.contains('LIVE') || text.toUpperCase() == 'LIVE';
          if (isLiveBadge || parseTimestampSeconds(text) != null) {
            badgeText = text;
            isLive = isLiveBadge;
            break;
          }
        }
      }
    }
  }

  final startNum = getPath(vm, const [
        'rendererContext',
        'commandContext',
        'onTap',
        'innertubeCommand',
        'watchEndpoint',
        'startTimeSeconds',
      ]) ??
      getPath(vm, const [
        'itemPlayback',
        'inlinePlayerData',
        'onSelect',
        'innertubeCommand',
        'watchEndpoint',
        'startTimeSeconds',
      ]);
  final rawStartSeconds = startNum is num ? startNum.round() : null;

  final durationSeconds = isLive ? null : parseTimestampSeconds(badgeText);
  final durationText = isLive ? 'LIVE' : (durationSeconds != null ? badgeText : '');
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
    durationText: durationText,
    isLive: isLive,
    uploadDate: uploadDate,
    watchedPercent: progress.watchedPercent,
    resumePositionSeconds: progress.resumePositionSeconds,
    canMarkNotInterested: feedbackTokens?.notInterested != null,
    canDontRecommendChannel: feedbackTokens?.dontRecommendChannel != null,
  );
}

RecommendedVideo? parseCompactVideoRenderer(Map<String, dynamic> r) =>
    parseVideoRenderer(r, preferOwnerText: false);

RecommendedVideo? parseVideoRenderer(
  Map<String, dynamic> r, {
  required bool preferOwnerText,
  VideoFeedbackTokens? feedbackTokens,
}) {
  final videoId = (r['videoId'] ?? '').toString().trim();
  if (videoId.isEmpty) return null;

  final title = extractText(r['title']);
  if (title.isEmpty) return null;

  final ownerNode = asMap(r['ownerText']);
  final shortBylineNode = asMap(r['shortBylineText']);
  final bylineNode = preferOwnerText
      ? (ownerNode.isNotEmpty ? ownerNode : shortBylineNode)
      : (shortBylineNode.isNotEmpty ? shortBylineNode : ownerNode);
  final bylineRuns = getList(bylineNode, const ['runs']);
  final firstRun = bylineRuns.isNotEmpty ? asMap(bylineRuns.first) : const <String, dynamic>{};
  final firstRunText = (firstRun['text'] ?? '').toString().trim();
  final channel = firstRunText.isNotEmpty ? firstRunText : extractText(bylineNode).trim();
  final channelId = getString(firstRun, const ['navigationEndpoint', 'browseEndpoint', 'browseId']);

  final thumbnailUrl = pickLargestThumbnail(
    getList(r, const ['thumbnail', 'thumbnails']),
    fallbackVideoId: videoId,
  );
  final rawLengthText = extractText(r['lengthText']);
  var isLive = rawLengthText.toUpperCase() == 'LIVE';
  if (!isLive) {
    for (final overlay in getList(r, const ['thumbnailOverlays'])) {
      final style = getString(overlay, const ['thumbnailOverlayTimeStatusRenderer', 'style']);
      if (style == 'LIVE') {
        isLive = true;
        break;
      }
    }
  }
  if (!isLive) {
    for (final badge in getList(r, const ['badges'])) {
      final style = getString(badge, const ['metadataBadgeRenderer', 'style']);
      if (style == 'BADGE_STYLE_TYPE_LIVE_NOW') {
        isLive = true;
        break;
      }
    }
  }
  var lengthText = (isLive && rawLengthText.isEmpty) ? 'LIVE' : rawLengthText;
  int? durationSeconds = isLive ? null : parseTimestampSeconds(rawLengthText);
  if (!isLive && durationSeconds == null) {
    final fallbackSec = int.tryParse((r['lengthSeconds'] ?? '').toString().trim());
    if (fallbackSec != null && fallbackSec > 0) {
      durationSeconds = fallbackSec;
      lengthText = formatDurationSeconds(fallbackSec);
    }
  }
  var uploadDate = extractText(r['publishedTimeText']).replaceAll('\u00a0', ' ');
  if (uploadDate.isEmpty) {
    final infoText = extractText(r['videoInfo']).replaceAll('\u00a0', ' ');
    for (final segment in infoText.split('•')) {
      final trimmed = segment.trim();
      if (trimmed.isNotEmpty && _relativeDateRegex.hasMatch(trimmed)) {
        uploadDate = trimmed;
        break;
      }
    }
  }

  int? rawPercent;
  for (final overlay in getList(r, const ['thumbnailOverlays'])) {
    final pctNum = getPath(
        overlay, const ['thumbnailOverlayResumePlaybackRenderer', 'percentDurationWatched']);
    if (pctNum is num) {
      rawPercent = pctNum.round();
      break;
    }
  }
  final startNum = getPath(r, const ['navigationEndpoint', 'watchEndpoint', 'startTimeSeconds']);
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

String firstTextFromRow(List<dynamic> rows, int index) {
  if (index < 0 || index >= rows.length) return '';
  return getString(rows[index], const ['metadataParts', 0, 'text', 'content']);
}

String extractRelativeDate(List<dynamic> rows) {
  for (var i = 1; i < rows.length; i++) {
    for (final p in getList(rows[i], const ['metadataParts'])) {
      final raw = getString(p, const ['text', 'content']);
      final normalized = raw.replaceAll('\u00a0', ' ').trim();
      if (normalized.isNotEmpty && _relativeDateRegex.hasMatch(normalized)) {
        return normalized;
      }
    }
  }
  return '';
}

String extractText(dynamic node) {
  final map = asMap(node);
  final simple = (map['simpleText'] ?? '').toString().trim();
  if (simple.isNotEmpty) return simple;
  final runs = asList(map['runs']);
  if (runs.isEmpty) return '';
  return runs.map((r) => (asMap(r)['text'] ?? '').toString()).join().trim();
}
