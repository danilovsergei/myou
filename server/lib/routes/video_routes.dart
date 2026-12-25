import 'dart:async';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import '../channel_stats_store.dart';
import '../http_client_utils.dart';
import '../format_selector.dart';
import '../innertube_client.dart';
import '../stream_proxy_handler.dart';
import '../subtitle_service.dart';
import '../watch_progress_reporter.dart';
import 'server_route_context.dart';

/// Handlers for video resolve, related videos, likes, feed feedback, and watch progress.
class VideoRoutes {
  static const int _maxWatchProgressBodyBytes = 8192;
  static const int _maxVideoLikeBodyBytes = 2048;
  static const int _maxVideoFeedbackBodyBytes = 2048;

  final ServerRouteContext ctx;
  final StreamProxyHandler streamProxy;
  final SubtitleService subtitleService;
  final ChannelStatsStore channelStats;
  final RelatedVideosRunner? relatedRunner;
  final VideoLikeRunner? likeRunner;
  final VideoFeedbackRunner? feedbackRunner;
  final WatchProgressReporter? watchProgressReporter;

  const VideoRoutes({
    required this.ctx,
    required this.streamProxy,
    required this.subtitleService,
    required this.channelStats,
    required this.relatedRunner,
    required this.likeRunner,
    required this.feedbackRunner,
    required this.watchProgressReporter,
  });

  Future<bool> _ensureValidVideoId(HttpRequest req, String videoId) async {
    if (ServerRouteContext.videoIdRegex.hasMatch(videoId)) return true;
    await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'invalid videoId'});
    return false;
  }

  Future<void> handleResolve(HttpRequest req, String videoId) async {
    if (!await ctx.ensureGet(req)) return;
    if (!await _ensureValidVideoId(req, videoId)) return;

    if (req.uri.queryParameters['refresh'] == '1') {
      streamProxy.evictVideoCache(videoId);
      subtitleService.evictVideo(videoId);
    }

    final manifest = await ctx.runUpstream<Map<String, dynamic>>(
      req,
      () => streamProxy.getOrExtractManifest(videoId),
      logPrefix: '[RESOLVE] $videoId upstream error',
      // Keep extractor StateError as 500 rather than 503 per /api/resolve contract.
      mapStateErrorTo503: false,
    );
    if (manifest == null) return;
    final resolved = FormatSelector.selectStreams(
      videoId: videoId,
      manifest: manifest,
      baseUrl: ctx.baseUrlFor(req),
    );
    final top = resolved.videoStreams.isNotEmpty
        ? '${resolved.videoStreams.first.height}p/${resolved.videoStreams.first.formatId}(hasAudio=${resolved.videoStreams.first.hasAudio})'
        : 'none';
    final defaultAudio = resolved.audioTracks.isNotEmpty
        ? '${resolved.audioTracks.first.formatId}(${resolved.audioTracks.first.language.isNotEmpty ? resolved.audioTracks.first.language : "default"},orig=${resolved.audioTracks.first.isOriginal})'
        : 'none';
    ctx.log(
      '[RESOLVE] $videoId -> ${resolved.videoStreams.length} streams '
      '(top=$top, extAudio=${resolved.audioUrl.isNotEmpty}, '
      'audioTracks=${resolved.audioTracks.length}, subtitles=${resolved.subtitleTracks.length}, '
      'defaultAudio=$defaultAudio, isLive=${resolved.isLive})',
    );
    await ctx.sendJson(req, HttpStatus.ok, resolved.toJson());
  }

  Future<void> handleSubtitles(HttpRequest req, String videoId) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['GET'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (!await _ensureValidVideoId(req, videoId)) return;

    final trackId = (req.uri.queryParameters['id'] ?? '').trim();
    if (!SubtitleService.isValidTrackId(trackId)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'invalid subtitle track id'});
      return;
    }

    final manifest = await ctx.runUpstream<Map<String, dynamic>>(
      req,
      () => streamProxy.getOrExtractManifest(videoId),
      logPrefix: '[SUBS] $videoId manifest error',
      mapStateErrorTo503: false,
    );
    if (manifest == null) return;

    final upstream = SubtitleService.findUpstreamTrack(manifest, trackId);
    if (upstream == null) {
      await ctx.sendJson(req, HttpStatus.notFound, {'error': 'subtitle track not found'});
      return;
    }

    final result = await ctx.runUpstream<({List<SubtitleCue> cues, bool cached})?>(
      req,
      () => subtitleService.fetchCues(
        videoId: videoId,
        trackId: trackId,
        manifest: manifest,
        extraAllowedHosts: ctx.config.stream.extraAllowedUpstreamHosts,
        upstream: upstream,
      ),
      logPrefix: '[SUBS] $videoId/$trackId upstream error',
      mapDisallowedUriTo403: true,
    );
    if (result == null) return;
    await ctx.sendJson(req, HttpStatus.ok, {
      'videoId': videoId,
      'id': trackId,
      'cached': result.cached,
      'cues': result.cues.map((c) => c.toJson()).toList(),
    });
  }

  Future<void> handleRelatedVideos(HttpRequest req, String videoId) async {
    if (!await ctx.ensureGet(req)) return;
    if (!await _ensureValidVideoId(req, videoId)) return;

    final activeRunner = relatedRunner;
    if (activeRunner == null) {
      await ctx.sendJson(req, HttpStatus.notImplemented, {
        'error': 'related videos not supported by runner',
      });
      return;
    }

    final limit = ctx.parseLimit(req, defaultLimit: 20, maxLimit: 50);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$videoId:$limit';

    final result = await ctx.fetchWithEpochCache<String, List<RecommendedVideo>>(
      req: req,
      cacheKey: cacheKey,
      forceRefresh: forceRefresh,
      cache: ctx.caches.related,
      fetch: () => activeRunner.fetchRelatedVideos(videoId, limit: limit),
      logPrefix: '[RELATED] $videoId upstream error',
    );
    if (result == null) return;
    if (!result.cached) {
      ctx.log(
        '[RELATED] $videoId -> ${result.entry.value.length} videos '
        '(limit=$limit, refresh=$forceRefresh)',
      );
    }

    await ctx.sendJson(req, HttpStatus.ok, {
      'videoId': videoId,
      'videos': result.entry.value.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> handleVideoLike(HttpRequest req, String videoId) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['GET', 'POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (!await _ensureValidVideoId(req, videoId)) return;

    final activeLike = likeRunner;
    if (activeLike == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'video like API not configured',
      });
      return;
    }

    if (req.method == 'GET') {
      final payload = await ctx.runUpstreamJsonAction(
        req,
        () async {
          final info = await activeLike.fetchVideoLikeStatus(videoId);
          return info.toJson();
        },
        logPrefix: '[LIKE] $videoId status upstream error',
      );
      if (payload != null) {
        await ctx.sendJson(req, HttpStatus.ok, payload);
      }
      return;
    }

    if (await ctx.rejectCrossOrigin(req, 'cross-origin rating update not allowed')) {
      return;
    }
    final body = await ctx.readJsonObject(req, _maxVideoLikeBodyBytes);
    if (body == null) return;
    final rawStatus = body['status'];
    if (rawStatus is! String || !VideoLikeStatus.apiValues.contains(rawStatus)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {
        'error': 'status must be one of: like, dislike, none',
      });
      return;
    }

    final payload = await ctx.runUpstreamJsonAction(
      req,
      () async {
        await activeLike.setVideoLikeStatus(videoId, rawStatus);
        ctx.log('[LIKE] $videoId -> $rawStatus');
        return {'status': rawStatus, 'videoId': videoId};
      },
      logPrefix: '[LIKE] $videoId update upstream error',
    );
    if (payload != null) {
      await ctx.sendJson(req, HttpStatus.ok, payload);
    }
  }

  Future<void> handleVideoFeedback(HttpRequest req, String videoId) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (!await _ensureValidVideoId(req, videoId)) return;

    final activeFeedback = feedbackRunner;
    if (activeFeedback == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'video feedback API not configured',
      });
      return;
    }

    if (await ctx.rejectCrossOrigin(req, 'cross-origin feedback not allowed')) {
      return;
    }
    final body = await ctx.readJsonObject(req, _maxVideoFeedbackBodyBytes);
    if (body == null) return;
    final rawAction = body['action'];
    if (rawAction is! String || !VideoFeedbackAction.apiValues.contains(rawAction)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {
        'error': 'action must be one of: not_interested, dont_recommend_channel',
      });
      return;
    }
    final rawChannelId = body['channelId'];
    final rawChannel = body['channel'];
    if ((rawChannelId != null && rawChannelId is! String) ||
        (rawChannel != null && rawChannel is! String)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {
        'error': 'channelId and channel must be strings',
      });
      return;
    }
    final channelId = (rawChannelId as String?)?.trim() ?? '';
    final channel = (rawChannel as String?)?.trim() ?? '';

    final ok = await ctx.runUpstreamJsonAction(
      req,
      () async {
        await activeFeedback.submitVideoFeedback(videoId, rawAction);
        return const {'status': 'ok'};
      },
      logPrefix: '[FEEDBACK] $videoId upstream error',
      mapFeedbackConflict: true,
    );
    if (ok == null) return;

    ctx.caches.evictRecommendationsByFeedback(
      videoId: videoId,
      action: rawAction,
      channelId: channelId,
      channelName: channel,
    );
    ctx.log('[FEEDBACK] $videoId -> $rawAction (channelId="$channelId")');
    await ctx.sendJson(req, HttpStatus.ok, {
      'status': 'ok',
      'videoId': videoId,
      'action': rawAction,
    });
  }

  Future<void> handleWatchProgress(HttpRequest req, String videoId) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (!await _ensureValidVideoId(req, videoId)) return;

    if (await ctx.rejectCrossOrigin(req, 'cross-origin watch progress not allowed')) {
      return;
    }
    final decoded = await ctx.readJsonObject(req, _maxWatchProgressBodyBytes);
    if (decoded == null) return;

    final WatchProgressUpdate update;
    try {
      update = WatchProgressUpdate.fromJson(videoId, decoded);
    } on FormatException catch (e) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': e.message});
      return;
    }

    if (update.positionSec > 0 ||
        update.event == WatchProgressEvent.start ||
        update.event == WatchProgressEvent.ended) {
      channelStats.markVideoWatched(videoId);
    }

    await ctx.sendJson(req, HttpStatus.accepted, {
      'status': 'accepted',
      'videoId': videoId,
      'event': update.event,
    });

    final reporter = watchProgressReporter;
    if (reporter != null) {
      unawaited(
        reporter.handleUpdate(update).catchError((Object e) {
          ctx.log('[WATCH] Error handling $videoId: '
              '${e.runtimeType}: ${formatSafeUpstreamError(e)}');
        }),
      );
    }
  }
}
