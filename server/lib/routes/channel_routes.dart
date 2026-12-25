import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import '../channel_feed_checker.dart';
import '../channel_stats_store.dart';
import '../http_client_utils.dart';
import '../innertube_client.dart';
import '../voice_context_coordinator.dart';
import '../ytdlp_runner.dart';
import 'server_route_context.dart';

/// Handlers for watched channels, hiding/ordering, channel videos, and subscriptions.
class ChannelRoutes {
  static const int _maxChannelHideBodyBytes = 4096;
  static const int _maxChannelOrderBodyBytes = 16384;
  static const int _maxChannelSubscriptionBodyBytes = 2048;
  static const int _maxPinnedChannels = 100;

  final ServerRouteContext ctx;
  final ChannelStatsStore channelStats;
  final VoiceContextCoordinator voiceContext;
  final ChannelFeedChecker? channelFeedChecker;
  final ChannelVideosRunner? channelRunner;
  final ChannelSubscriptionRunner? subscriptionRunner;

  const ChannelRoutes({
    required this.ctx,
    required this.channelStats,
    required this.voiceContext,
    required this.channelFeedChecker,
    required this.channelRunner,
    required this.subscriptionRunner,
  });

  Future<void> handleChannels(HttpRequest req) async {
    if (!await ctx.ensureGet(req)) return;

    final limit = ctx.parseLimit(
      req,
      defaultLimit: 100,
      maxLimit: VoiceContextCoordinator.subscribedChannelsLimit,
    );
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    if ((forceRefresh || channelStats.isEmpty) && voiceContext.hasAnyStatsFetcher) {
      await voiceContext.refresh(refreshChannelFeeds: false);
    }
    if (channelFeedChecker != null) {
      await voiceContext.refreshChannelNewVideos(forceRefresh: forceRefresh);
    }

    final channels = channelStats.orderedChannels(
      limit: limit,
      prioritizeNew: true,
      excludeHidden: true,
    );
    await ctx.sendJson(req, HttpStatus.ok, {
      'channels': channels.map((c) => c.toJson()).toList(),
      'total': channelStats.visibleLength,
      'updatedAt': channelStats.updatedAt?.toUtc().toIso8601String(),
    });
  }

  Future<void> handleHideChannel(HttpRequest req) async {
    final body = await ctx.readPostJsonObject(req, _maxChannelHideBodyBytes);
    if (body == null) return;

    final rawId = body['channelId'];
    final rawName = body['name'];
    if ((rawId != null && rawId is! String) || (rawName != null && rawName is! String)) {
      await ctx
          .sendJson(req, HttpStatus.badRequest, {'error': 'channelId and name must be strings'});
      return;
    }
    final channelId = (rawId as String?)?.trim() ?? '';
    final name = (rawName as String?)?.trim() ?? '';
    if (channelId.isEmpty && name.isEmpty) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'channelId or name required'});
      return;
    }

    final hidden = channelStats.hideChannel(channelId: channelId, name: name);
    if (!hidden) {
      await ctx.sendJson(req, HttpStatus.notFound, {'error': 'channel not found'});
      return;
    }
    channelStats.save();
    ctx.log('[CHANNELS] Hidden channel id="$channelId" name="$name"');
    await ctx.sendJson(req, HttpStatus.ok, {'status': 'ok'});
  }

  Future<void> handleChannelsOrder(HttpRequest req) async {
    final body = await ctx.readPostJsonObject(req, _maxChannelOrderBodyBytes);
    if (body == null) return;

    final rawIds = body['pinnedChannelIds'];
    if (rawIds is! List || rawIds.length > _maxPinnedChannels) {
      await ctx.sendJson(req, HttpStatus.badRequest, {
        'error': 'pinnedChannelIds list required (max $_maxPinnedChannels)',
      });
      return;
    }
    final ids = <String>[];
    for (final item in rawIds) {
      if (item is! String) {
        await ctx.sendJson(req, HttpStatus.badRequest, {
          'error': 'pinnedChannelIds entries must be strings',
        });
        return;
      }
      ids.add(item);
    }

    final pinnedCount = channelStats.setPinnedChannels(ids);
    channelStats.save();
    ctx.log('[CHANNELS] Updated pinned order ($pinnedCount pinned)');
    await ctx.sendJson(req, HttpStatus.ok, {'status': 'ok', 'pinnedCount': pinnedCount});
  }

  Future<void> handleChannelVideos(HttpRequest req, String channelId) async {
    if (!await ctx.ensureGet(req)) return;
    if (!kRouteChannelIdRegex.hasMatch(channelId)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'invalid channelId'});
      return;
    }

    final activeRunner = channelRunner;
    if (activeRunner == null) {
      await ctx.sendJson(req, HttpStatus.notImplemented, {
        'error': 'channel videos not supported by runner',
      });
      return;
    }

    final limit = ctx.parseLimit(req, defaultLimit: ctx.config.defaultRecommendationsLimit);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$channelId:$limit';

    final result = await ctx.fetchWithEpochCache<String, ChannelVideosData>(
      req: req,
      cacheKey: cacheKey,
      forceRefresh: forceRefresh,
      cache: ctx.caches.channelVideos,
      fetch: () => activeRunner.fetchChannelVideos(channelId, limit: limit),
      logPrefix: '[CHANNEL] $channelId upstream error',
    );
    if (result == null) return;
    final data = result.entry.value;
    if (!result.cached) {
      voiceContext.recordPassiveChannels([
        (channelId: data.channelId, name: data.channelName, avatarUrl: data.avatarUrl),
      ]);
      ctx.log(
        '[CHANNEL] $channelId -> ${data.videos.length} videos '
        '(limit=$limit, refresh=$forceRefresh)',
      );
    }
    await ctx.sendJson(req, HttpStatus.ok, data.toJson());
  }

  Future<void> handleChannelSubscription(HttpRequest req, String channelId) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['GET', 'POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (!ServerRouteContext.ucChannelIdRegex.hasMatch(channelId)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'canonical UC channelId required'});
      return;
    }

    final subRunner = subscriptionRunner;
    if (subRunner == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'channel subscription API not configured',
      });
      return;
    }

    if (req.method == 'GET') {
      final forceRefresh = req.uri.queryParameters['refresh'] == '1';
      final payload = await ctx.runUpstreamJsonAction(
        req,
        () async {
          final info = await subRunner.fetchChannelSubscriptionStatus(
            channelId,
            forceRefresh: forceRefresh,
          );
          return info.toJson();
        },
        logPrefix: '[SUB] $channelId status upstream error',
      );
      if (payload != null) {
        await ctx.sendJson(req, HttpStatus.ok, payload);
      }
      return;
    }

    if (await ctx.rejectCrossOrigin(req, 'cross-origin subscription update not allowed')) {
      return;
    }
    final body = await ctx.readJsonObject(req, _maxChannelSubscriptionBodyBytes);
    if (body == null) return;
    final rawSubscribed = body['subscribed'];
    if (rawSubscribed is! bool) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'subscribed boolean required'});
      return;
    }
    final rawName = body['channelName'];
    final rawAvatar = body['avatarUrl'];
    if ((rawName != null && rawName is! String) || (rawAvatar != null && rawAvatar is! String)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {
        'error': 'channelName and avatarUrl must be strings',
      });
      return;
    }
    final channelName = (rawName as String?)?.trim() ?? '';
    final avatarUrl = (rawAvatar as String?)?.trim() ?? '';

    final updated = await ctx.runUpstream<bool>(
      req,
      () async {
        await subRunner.setChannelSubscription(channelId, subscribed: rawSubscribed);
        return true;
      },
      logPrefix: '[SUB] $channelId update upstream error',
    );
    if (updated == null) return;

    channelStats.setChannelSubscribed(
      channelId: channelId,
      name: channelName,
      avatarUrl: avatarUrl,
      subscribed: rawSubscribed,
    );
    channelStats.save();
    voiceContext.rebuildVocabulary();
    ctx.caches.subscriptions.invalidateAll();
    ctx.log('[SUB] $channelId -> subscribed=$rawSubscribed');
    await ctx.sendJson(
      req,
      HttpStatus.ok,
      ChannelSubscriptionInfo(
        channelId: channelId,
        subscribed: rawSubscribed,
        authenticated: true,
      ).toJson(),
    );
  }
}
