import 'dart:async';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';

import '../browse_cache.dart';
import '../http_client_utils.dart';
import '../myou_server_config.dart';
import '../voice_context_coordinator.dart';
import '../ytdlp_runner.dart';
import 'server_route_context.dart';

/// Handlers for recommendations, subscriptions, history, playlists, and search.
class BrowseRoutes {
  final ServerRouteContext ctx;
  final YtDlpRunner runner;
  final MyouBrowseFetchers browse;
  final SearchVideosRunner? searchRunner;
  final VoiceContextCoordinator voiceContext;

  const BrowseRoutes({
    required this.ctx,
    required this.runner,
    required this.browse,
    required this.searchRunner,
    required this.voiceContext,
  });

  Future<void> _respondVideoFeed(
    HttpRequest req, {
    required String label,
    required String itemNoun,
    required EpochTtlCache<int, List<RecommendedVideo>> cache,
    required Future<List<RecommendedVideo>> Function(int limit) fetch,
    bool Function(List<RecommendedVideo>)? shouldCache,
  }) async {
    final limit = ctx.parseLimit(req, defaultLimit: ctx.config.defaultRecommendationsLimit);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    final result = await ctx.fetchWithEpochCache<int, List<RecommendedVideo>>(
      req: req,
      cacheKey: limit,
      forceRefresh: forceRefresh,
      cache: cache,
      fetch: () => fetch(limit),
      logPrefix: '[$label] upstream error',
      shouldCache: shouldCache,
    );
    if (result == null) return;
    if (!result.cached) {
      voiceContext.recordPassiveChannels(
        result.entry.value.map((v) => (channelId: v.channelId, name: v.channel, avatarUrl: '')),
      );
      ctx.log(
        '[$label] Fetched ${result.entry.value.length} $itemNoun '
        '(limit=$limit, refresh=$forceRefresh)',
      );
    }

    await ctx.sendJson(req, HttpStatus.ok, {
      'videos': result.entry.value.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> handleRecommendations(HttpRequest req) async {
    if (!await ctx.ensureGet(req)) return;
    await _respondVideoFeed(
      req,
      label: 'RECS',
      itemNoun: 'recommendations',
      cache: ctx.caches.recommendations,
      fetch: (limit) => _fetchRecommendationsWithFallback(limit: limit),
      shouldCache: (videos) => videos.isNotEmpty,
    );
  }

  Future<void> handleVideoBrowseFeed(
    HttpRequest req, {
    required String label,
    required VoiceRecommendationsFetcher? fetcher,
    required EpochTtlCache<int, List<RecommendedVideo>> cache,
  }) async {
    if (!await ctx.ensureGet(req)) return;
    if (fetcher == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': '$label feed requires authenticated Innertube cookies',
      });
      return;
    }

    await _respondVideoFeed(
      req,
      label: label,
      itemNoun: 'videos',
      cache: cache,
      fetch: (limit) => fetcher(limit: limit),
      shouldCache: (videos) => videos.isNotEmpty,
    );
  }

  Future<void> handlePlaylists(HttpRequest req) async {
    if (!await ctx.ensureGet(req)) return;
    final fetcher = browse.playlists;
    if (fetcher == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'PLAYLISTS requires authenticated Innertube cookies',
      });
      return;
    }

    final limit = ctx.parseLimit(req, defaultLimit: 50);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';

    final result = await ctx.fetchWithEpochCache<int, List<PlaylistSummary>>(
      req: req,
      cacheKey: limit,
      forceRefresh: forceRefresh,
      cache: ctx.caches.playlists,
      fetch: () => fetcher(limit: limit),
      logPrefix: '[PLAYLISTS] upstream error',
      shouldCache: (playlists) => playlists.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      ctx.log(
        '[PLAYLISTS] Fetched ${result.entry.value.length} playlists '
        '(limit=$limit, refresh=$forceRefresh)',
      );
    }

    await ctx.sendJson(req, HttpStatus.ok, {
      'playlists': result.entry.value.map((p) => p.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<void> handlePlaylistVideos(HttpRequest req, String playlistId) async {
    if (!await ctx.ensureGet(req)) return;
    if (!ServerRouteContext.playlistIdRegex.hasMatch(playlistId)) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'invalid playlistId'});
      return;
    }

    final fetcher = browse.playlistVideos;
    if (fetcher == null) {
      await ctx.sendJson(req, HttpStatus.serviceUnavailable, {
        'error': 'PLAYLIST videos require authenticated Innertube cookies',
      });
      return;
    }

    final limit = ctx.parseLimit(req, defaultLimit: 50);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '$playlistId:$limit';

    final result = await ctx.fetchWithEpochCache<String, PlaylistVideosData>(
      req: req,
      cacheKey: cacheKey,
      forceRefresh: forceRefresh,
      cache: ctx.caches.playlistVideos,
      fetch: () => fetcher(playlistId, limit: limit),
      logPrefix: '[PLAYLIST] $playlistId upstream error',
      shouldCache: (data) => data.videos.isNotEmpty,
    );
    if (result == null) return;
    if (!result.cached) {
      ctx.log(
        '[PLAYLIST] $playlistId -> ${result.entry.value.videos.length} videos '
        '(limit=$limit, refresh=$forceRefresh)',
      );
    }

    await ctx.sendJson(req, HttpStatus.ok, {
      ...result.entry.value.toJson(),
      'cached': result.cached,
    });
  }

  Future<void> handleSearch(HttpRequest req) async {
    if (!await ctx.ensureGet(req)) return;
    final query = (req.uri.queryParameters['q'] ?? '').trim();
    if (query.isEmpty) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'missing search query'});
      return;
    }
    if (query.length > 200) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'search query too long'});
      return;
    }
    if (query.contains('\x00')) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'invalid search query'});
      return;
    }

    final activeSearch = searchRunner;
    if (activeSearch == null) {
      await ctx.sendJson(req, HttpStatus.notImplemented, {
        'error': 'search not supported by runner',
      });
      return;
    }

    final limit = ctx.parseLimit(req, defaultLimit: ctx.config.defaultRecommendationsLimit);
    final forceRefresh = req.uri.queryParameters['refresh'] == '1';
    final cacheKey = '${query.toLowerCase()}:$limit';

    final result = await ctx.runUpstream<({CachedEntry<SearchResults> entry, bool cached})>(
      req,
      () => ctx.caches.search.getOrFetch(
        key: cacheKey,
        forceRefresh: forceRefresh,
        fetch: () => activeSearch is RichSearchRunner
            ? activeSearch.searchAll(query, limit: limit)
            : activeSearch
                .searchVideos(query, limit: limit)
                .then((videos) => SearchResults(videos: videos)),
      ),
      logPrefix: '[SEARCH] queryLen=${query.length} upstream error',
      // Only upstream failures map to 502; runner StateError stays 500 per /api/search contract.
      mapStateErrorTo503: false,
    );
    if (result == null) return;
    if (!result.cached) {
      ctx.log(
        '[SEARCH] queryLen=${query.length} -> ${result.entry.value.channels.length} channels, '
        '${result.entry.value.videos.length} videos (limit=$limit, refresh=$forceRefresh)',
      );
    }

    await ctx.sendJson(req, HttpStatus.ok, {
      'query': query,
      'channels': result.entry.value.channels.map((c) => c.toJson()).toList(),
      'videos': result.entry.value.videos.map((v) => v.toJson()).toList(),
      'fetchedAt': result.entry.createdAt.toUtc().toIso8601String(),
      'cached': result.cached,
    });
  }

  Future<List<RecommendedVideo>> _fetchRecommendationsWithFallback({
    required int limit,
  }) async {
    final innertubeFetcher = browse.recommendations;
    if (innertubeFetcher != null) {
      try {
        final videos = await innertubeFetcher(limit: limit);
        if (videos.isNotEmpty) {
          return videos;
        }
        ctx.log('[RECS] Innertube /browse returned empty; falling back to yt-dlp');
      } catch (e) {
        ctx.log('[RECS] Innertube /browse failed '
            '(${e.runtimeType}: ${formatSafeUpstreamError(e)}); falling back to yt-dlp');
      }
    }
    return runner.fetchRecommendations(limit: limit);
  }
}
