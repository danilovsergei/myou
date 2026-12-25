import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_protocol/myou_protocol.dart';

import '../browse_cache.dart';
import '../http_client_utils.dart';
import '../innertube_parsers.dart';
import '../myou_server_config.dart';

/// Strongly-typed TTL caches shared across proxy route handlers.
class ServerCaches {
  static const Duration _recommendationsTtl = Duration(minutes: 2);
  static const Duration _relatedTtl = Duration(minutes: 5);
  static const int _maxRelatedCacheEntries = 64;

  final EpochTtlCache<int, List<RecommendedVideo>> recommendations =
      EpochTtlCache<int, List<RecommendedVideo>>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<RecommendedVideo>> subscriptions =
      EpochTtlCache<int, List<RecommendedVideo>>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<RecommendedVideo>> history =
      EpochTtlCache<int, List<RecommendedVideo>>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<int, List<PlaylistSummary>> playlists =
      EpochTtlCache<int, List<PlaylistSummary>>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, PlaylistVideosData> playlistVideos =
      EpochTtlCache<String, PlaylistVideosData>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, ChannelVideosData> channelVideos =
      EpochTtlCache<String, ChannelVideosData>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, SearchResults> search =
      EpochTtlCache<String, SearchResults>(defaultTtl: _recommendationsTtl);
  final EpochTtlCache<String, List<RecommendedVideo>> related =
      EpochTtlCache<String, List<RecommendedVideo>>(
    defaultTtl: _relatedTtl,
    maxEntries: _maxRelatedCacheEntries,
  );

  /// Evicts items matching a feedback action and bumps the cache epoch so
  /// in-flight fetches cannot repopulate dismissed videos.
  void evictRecommendationsByFeedback({
    required String videoId,
    required String action,
    String channelId = '',
    String channelName = '',
  }) {
    recommendations.clearInFlight();

    var resolvedChannelId = channelId.trim();
    var resolvedChannelName = channelName.trim();
    if (action == 'dont_recommend_channel' &&
        resolvedChannelId.isEmpty &&
        resolvedChannelName.isEmpty) {
      for (final entry in recommendations.values) {
        for (final v in entry.value) {
          if (v.id == videoId) {
            resolvedChannelId = v.channelId.trim();
            resolvedChannelName = v.channel.trim();
            break;
          }
        }
        if (resolvedChannelId.isNotEmpty || resolvedChannelName.isNotEmpty) break;
      }
    }

    final lowerName = resolvedChannelName.toLowerCase();
    final emptyKeys = <int>[];
    final updates = <int, CachedEntry<List<RecommendedVideo>>>{};
    final now = DateTime.now();
    for (final entry in recommendations.entries) {
      final cached = entry.value;
      final filtered = cached.value.where((v) {
        if (action == 'not_interested') {
          return v.id != videoId;
        }
        if (resolvedChannelId.isNotEmpty) {
          return v.channelId != resolvedChannelId;
        }
        if (lowerName.isNotEmpty) {
          return v.channel.trim().toLowerCase() != lowerName;
        }
        return v.id != videoId;
      }).toList();
      if (filtered.isEmpty) {
        emptyKeys.add(entry.key);
      } else {
        final remainingTtl = cached.expiresAt.difference(now);
        if (remainingTtl <= Duration.zero) {
          emptyKeys.add(entry.key);
        } else {
          updates[entry.key] = CachedEntry.withBounds(
            filtered,
            createdAt: cached.createdAt,
            expiresAt: cached.expiresAt,
          );
        }
      }
    }
    for (final entry in updates.entries) {
      recommendations.putEntry(entry.key, entry.value);
    }
    for (final key in emptyKeys) {
      recommendations.remove(key);
    }
  }
}

/// Shared HTTP helpers, validation patterns, and caches passed to route controllers.
class ServerRouteContext {
  static final RegExp videoIdRegex = RegExp(r'^[A-Za-z0-9_-]{3,32}$');
  static final RegExp ucChannelIdRegex = kUcChannelIdRegex;
  static final RegExp playlistIdRegex = RegExp(r'^(?!VL$)[A-Za-z0-9_-]{2,80}$');

  final MyouServerConfig config;
  final ServerCaches caches;
  final void Function(String message) log;
  final String Function(HttpRequest req) baseUrlFor;

  const ServerRouteContext({
    required this.config,
    required this.caches,
    required this.log,
    required this.baseUrlFor,
  });

  int parseLimit(
    HttpRequest req, {
    required int defaultLimit,
    int maxLimit = 100,
  }) {
    final parsed = int.tryParse(req.uri.queryParameters['limit'] ?? '');
    if (parsed != null && parsed > 0 && parsed <= maxLimit) {
      return parsed;
    }
    return defaultLimit;
  }

  Future<void> sendJson(HttpRequest req, int statusCode, Map<String, dynamic> payload) async {
    final bytes = utf8.encode(jsonEncode(payload));
    req.response.statusCode = statusCode;
    req.response.headers.contentType = ContentType.json;
    req.response.contentLength = bytes.length;
    if (req.method != 'HEAD') {
      req.response.add(bytes);
    }
    await req.response.close();
  }

  Future<String?> decodePathSegmentOr400(
    HttpRequest req,
    String raw,
    String errorMessage, {
    bool trim = true,
  }) async {
    try {
      final decoded = Uri.decodeComponent(raw);
      return trim ? decoded.trim() : decoded;
    } on ArgumentError {
      await sendJson(req, HttpStatus.badRequest, {'error': errorMessage});
      return null;
    }
  }

  Future<Uint8List?> readBoundedBytes(
    HttpRequest req,
    int maxBytes, {
    String tooLargeMessage = 'request body too large',
  }) async {
    if (req.contentLength > maxBytes) {
      await sendJson(req, HttpStatus.requestEntityTooLarge, {'error': tooLargeMessage});
      return null;
    }
    final timeout = config.bodyReadTimeout;
    final deadline = DateTime.now().add(timeout);
    final builder = BytesBuilder(copy: false);
    final iter = StreamIterator<Uint8List>(req);
    try {
      while (true) {
        final left = remainingUntil(
          deadline,
          message: 'request body timed out',
          totalTimeout: timeout,
        );
        final hasNext = await iter.moveNext().timeout(
              left,
              onTimeout: () => throw TimeoutException('request body timed out', timeout),
            );
        if (!hasNext) break;
        final chunk = iter.current;
        if (builder.length + chunk.length > maxBytes) {
          await sendJson(req, HttpStatus.requestEntityTooLarge, {'error': tooLargeMessage});
          return null;
        }
        builder.add(chunk);
      }
      return builder.takeBytes();
    } on TimeoutException {
      await sendJson(req, HttpStatus.requestTimeout, {'error': 'request body timed out'});
      return null;
    } finally {
      try {
        await iter.cancel();
      } catch (_) {
        // Inbound socket may already be closed after timeout or disconnect.
      }
    }
  }

  Future<Map<String, dynamic>?> readJsonObject(HttpRequest req, int maxBytes) async {
    final contentType = req.headers.contentType?.mimeType.toLowerCase();
    if (contentType != 'application/json') {
      await sendJson(
        req,
        HttpStatus.unsupportedMediaType,
        {'error': 'Content-Type must be application/json'},
      );
      return null;
    }
    final bytes = await readBoundedBytes(req, maxBytes);
    if (bytes == null) return null;
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! Map<String, dynamic>) {
        await sendJson(req, HttpStatus.badRequest, {'error': 'JSON object required'});
        return null;
      }
      return decoded;
    } on FormatException catch (e) {
      await sendJson(req, HttpStatus.badRequest, {'error': 'invalid JSON: ${e.message}'});
      return null;
    }
  }

  Future<bool> rejectCrossOrigin(HttpRequest req, String errorMessage) async {
    final origins = req.headers['origin'];
    if (origins != null && origins.isNotEmpty) {
      await sendJson(req, HttpStatus.forbidden, {'error': errorMessage});
      return true;
    }
    return false;
  }

  Future<Map<String, dynamic>?> readPostJsonObject(HttpRequest req, int maxBytes) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['POST'],
      sendJson: sendJson,
    )) {
      return null;
    }
    if (await rejectCrossOrigin(req, 'cross-origin request not allowed')) {
      return null;
    }
    return readJsonObject(req, maxBytes);
  }

  Future<bool> ensureGet(HttpRequest req, {bool allowHead = false}) => ensureHttpMethod(
        req,
        allowedMethods: allowHead ? const ['GET', 'HEAD'] : const ['GET'],
        sendJson: sendJson,
      );

  /// Runs [action] and maps upstream transport/process/payload errors to 502
  /// (and [StateError] to 503 when [mapStateErrorTo503] is true).
  Future<T?> runUpstream<T>(
    HttpRequest req,
    Future<T> Function() action, {
    String? logPrefix,
    bool mapDisallowedUriTo403 = false,
    bool mapStateErrorTo503 = true,
    bool mapFeedbackConflict = false,
  }) async {
    try {
      return await runUpstreamMapped(
        req,
        action,
        sendJson: sendJson,
        log: log,
        logPrefix: logPrefix,
        mapDisallowedUriTo403: mapDisallowedUriTo403,
        mapStateErrorTo503: mapStateErrorTo503,
      );
    } on FeedbackTokenUnavailableException catch (e) {
      if (!mapFeedbackConflict) rethrow;
      await sendJson(req, HttpStatus.conflict, {'error': e.message});
      return null;
    }
  }

  Future<({CachedEntry<V> entry, bool cached})?> fetchWithEpochCache<K, V>({
    required HttpRequest req,
    required K cacheKey,
    required bool forceRefresh,
    required EpochTtlCache<K, V> cache,
    required Future<V> Function() fetch,
    String? logPrefix,
    bool Function(V value)? shouldCache,
  }) =>
      runUpstream(
        req,
        () => cache.getOrFetch(
          key: cacheKey,
          forceRefresh: forceRefresh,
          fetch: fetch,
          shouldCache: shouldCache,
        ),
        logPrefix: logPrefix,
      );

  Future<Map<String, dynamic>?> runUpstreamJsonAction(
    HttpRequest req,
    Future<Map<String, dynamic>> Function() action, {
    String? logPrefix,
    bool mapFeedbackConflict = false,
  }) =>
      runUpstream(req, action, logPrefix: logPrefix, mapFeedbackConflict: mapFeedbackConflict);
}
