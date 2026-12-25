import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../services/log_service.dart';
import '../services/thumbnail_http_client.dart';

final RegExp _youtubeIdPattern = RegExp(r'^[A-Za-z0-9_-]{6,32}$');

/// Derives a reliable `hqdefault.jpg` fallback URL for YouTube thumbnails.
///
/// Returns `null` if no valid YouTube video ID can be resolved or if [url] is
/// already the canonical `hqdefault.jpg` URL.
String? youtubeFallbackThumbnailUrl(String url, {String? videoId}) {
  final uri = Uri.tryParse(url);
  String? resolvedId;

  if (uri != null &&
      uri.host.toLowerCase() == 'i.ytimg.com' &&
      uri.pathSegments.length >= 2 &&
      (uri.pathSegments[0] == 'vi' ||
          uri.pathSegments[0] == 'vi_lc' ||
          uri.pathSegments[0] == 'vi_webp') &&
      _youtubeIdPattern.hasMatch(uri.pathSegments[1])) {
    resolvedId = uri.pathSegments[1];
  } else if (videoId != null && _youtubeIdPattern.hasMatch(videoId)) {
    resolvedId = videoId;
  }

  if (resolvedId == null) return null;

  final candidate = 'https://i.ytimg.com/vi/$resolvedId/hqdefault.jpg';
  if (url == candidate) return null;
  if (uri != null &&
      uri.scheme.toLowerCase() == 'https' &&
      uri.host.toLowerCase() == 'i.ytimg.com' &&
      uri.path == '/vi/$resolvedId/hqdefault.jpg' &&
      !uri.hasQuery) {
    return null;
  }
  return candidate;
}

/// Returns whether [error] is likely transient and worth retrying with backoff.
bool isTransientImageError(Object error) {
  if (error is ArgumentError || error is UnsupportedError) {
    return false;
  }
  if (error is NetworkImageLoadException) {
    return switch (error.statusCode) {
      400 || 401 || 403 || 404 || 410 => false,
      _ => true,
    };
  }
  return true;
}

String _sanitizeUrlForLog(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || uri.scheme.isEmpty || uri.host.isEmpty) {
    return '<invalid-url>';
  }
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
    path: uri.path,
  ).toString();
}

String _summarizeError(Object error) {
  if (error is NetworkImageLoadException) return 'HTTP ${error.statusCode}';
  return error.runtimeType.toString();
}

/// Network image with per-attempt socket/read timeouts, fresh-socket retries,
/// optional fallback URL switching, and diagnostic logging via [LogService].
class ResilientNetworkImage extends StatefulWidget {
  static const List<Duration> attemptTimeouts = <Duration>[
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2500),
    Duration(milliseconds: 4000),
    Duration(milliseconds: 5000),
  ];

  static const List<Duration> defaultRetryDelays = <Duration>[
    Duration(milliseconds: 400),
    Duration(milliseconds: 1200),
    Duration(milliseconds: 2500),
  ];

  final String url;
  final String? fallbackUrl;
  final WidgetBuilder fallbackBuilder;
  final BoxFit fit;
  final double? width;
  final double? height;
  final bool gaplessPlayback;

  const ResilientNetworkImage({
    super.key,
    required this.url,
    required this.fallbackBuilder,
    this.fallbackUrl,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.gaplessPlayback = false,
  });

  @override
  State<ResilientNetworkImage> createState() => _ResilientNetworkImageState();
}

class _ResilientNetworkImageState extends State<ResilientNetworkImage> {
  late String _activeUrl;
  int _attempt = 0;
  // Incremented only on error recovery so Flutter clears Image's cached error
  // without breaking gaplessPlayback during healthy URL changes.
  int _errorGeneration = 0;
  bool _lastLoadFailed = false;
  String? _handledAttemptKey;
  bool _exhausted = false;
  Timer? _retryTimer;

  @override
  void initState() {
    super.initState();
    _activeUrl = widget.url;
  }

  @override
  void didUpdateWidget(covariant ResilientNetworkImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.url != oldWidget.url) {
      _cancelRetryTimer();
      _activeUrl = widget.url;
      _attempt = 0;
      _handledAttemptKey = null;
      _exhausted = false;
      if (_lastLoadFailed) {
        _errorGeneration++;
        _lastLoadFailed = false;
      }
      return;
    }
    final nextFallback = widget.fallbackUrl;
    if (nextFallback != oldWidget.fallbackUrl &&
        _exhausted &&
        nextFallback != null &&
        nextFallback.isNotEmpty &&
        _activeUrl != nextFallback) {
      _cancelRetryTimer();
      _activeUrl = nextFallback;
      _attempt = 0;
      _handledAttemptKey = null;
      _exhausted = false;
      _lastLoadFailed = false;
      _errorGeneration++;
    }
  }

  @override
  void dispose() {
    _cancelRetryTimer();
    super.dispose();
  }

  void _cancelRetryTimer() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _logDeferred(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      LogService.instance.log(message);
    });
  }

  void _handleLoadError(Object error) {
    final failedUrl = _activeUrl;
    final failedAttempt = _attempt;
    final attemptKey = '$failedUrl#$failedAttempt';
    if (_handledAttemptKey == attemptKey) return;
    _handledAttemptKey = attemptKey;
    _lastLoadFailed = true;

    final safeUrl = _sanitizeUrlForLog(failedUrl);
    final summary = _summarizeError(error);
    final fallbackUrl = widget.fallbackUrl;
    final canFallback = fallbackUrl != null && fallbackUrl.isNotEmpty && failedUrl != fallbackUrl;
    final retryDelays = ResilientNetworkImage.defaultRetryDelays;

    if (isTransientImageError(error) && failedAttempt < retryDelays.length) {
      // Timeout retries already waited for the attempt deadline, so retry immediately.
      final delay = error is TimeoutException ? Duration.zero : retryDelays[failedAttempt];
      final nextAttempt = failedAttempt + 1;
      if (failedAttempt == 0) {
        final timing = delay == Duration.zero
            ? 'immediately'
            : 'first in ${delay.inMilliseconds}ms';
        _logDeferred(
          '[IMG] Transient error ($summary) for $safeUrl; '
          'retrying up to ${retryDelays.length}x ($timing)',
        );
      }
      _cancelRetryTimer();
      _retryTimer = Timer(delay, () {
        if (!mounted || _activeUrl != failedUrl || _attempt != failedAttempt) return;
        // _TimeoutNetworkImage equality matches by url alone regardless of timeout/retry flags.
        final imageKey = _TimeoutNetworkImage(
          failedUrl,
          timeout: _timeoutForAttempt(failedAttempt),
          freshConnection: failedAttempt > 0,
        );
        final status = PaintingBinding.instance.imageCache.statusForKey(imageKey);
        // Only evict when no sibling widget already has a pending retry, live image, or cache hit.
        if (!status.pending && !status.keepAlive && !status.live) {
          PaintingBinding.instance.imageCache.evict(imageKey);
        }
        setState(() {
          _attempt = nextAttempt;
          _errorGeneration++;
          _lastLoadFailed = false;
          _handledAttemptKey = null;
        });
      });
      return;
    }

    if (canFallback) {
      final safeFallback = _sanitizeUrlForLog(fallbackUrl);
      _logDeferred('[IMG] Error ($summary) for $safeUrl; falling back to $safeFallback');
      _switchAfterFrame(
        failedUrl: failedUrl,
        failedAttempt: failedAttempt,
        update: () {
          _activeUrl = fallbackUrl;
          _attempt = 0;
          _errorGeneration++;
          _lastLoadFailed = false;
          _handledAttemptKey = null;
          _exhausted = false;
        },
      );
      return;
    }

    _logDeferred(
      isTransientImageError(error)
          ? '[IMG] Giving up ($summary) for $safeUrl after ${retryDelays.length} retries'
          : '[IMG] Giving up ($summary) for $safeUrl (non-retryable)',
    );
    _switchAfterFrame(
      failedUrl: failedUrl,
      failedAttempt: failedAttempt,
      update: () => _exhausted = true,
    );
  }

  void _switchAfterFrame({
    required String failedUrl,
    required int failedAttempt,
    required VoidCallback update,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _activeUrl != failedUrl || _attempt != failedAttempt) return;
      setState(update);
    });
  }

  Duration _timeoutForAttempt(int attempt) {
    final timeouts = ResilientNetworkImage.attemptTimeouts;
    if (attempt < timeouts.length) return timeouts[attempt];
    return timeouts.last;
  }

  @override
  Widget build(BuildContext context) {
    if (_exhausted || _activeUrl.isEmpty) {
      return widget.fallbackBuilder(context);
    }

    return Image(
      image: _TimeoutNetworkImage(
        _activeUrl,
        timeout: _timeoutForAttempt(_attempt),
        freshConnection: _attempt > 0,
      ),
      key: ValueKey<int>(_errorGeneration),
      width: widget.width,
      height: widget.height,
      fit: widget.fit,
      gaplessPlayback: widget.gaplessPlayback,
      errorBuilder: (context, error, _) {
        _handleLoadError(error);
        return widget.fallbackBuilder(context);
      },
    );
  }
}

/// Network [ImageProvider] with bounded per-attempt timeouts and optional fresh sockets.
///
/// Equality and [hashCode] intentionally ignore [timeout] and [freshConnection]
/// so [ImageCache] deduplicates sibling widgets across retry attempts.
@immutable
class _TimeoutNetworkImage extends ImageProvider<_TimeoutNetworkImage> {
  final String url;
  final Duration timeout;
  final bool freshConnection;

  const _TimeoutNetworkImage(this.url, {required this.timeout, this.freshConnection = false});

  @override
  Future<_TimeoutNetworkImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<_TimeoutNetworkImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(_TimeoutNetworkImage key, ImageDecoderCallback decode) {
    final chunkEvents = StreamController<ImageChunkEvent>();
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, chunkEvents, decode),
      chunkEvents: chunkEvents.stream,
      scale: 1.0,
      debugLabel: key.url,
      informationCollector: () => <DiagnosticsNode>[
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<_TimeoutNetworkImage>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _loadAsync(
    _TimeoutNetworkImage key,
    StreamController<ImageChunkEvent> chunkEvents,
    ImageDecoderCallback decode,
  ) async {
    try {
      final resolved = Uri.base.resolve(key.url);
      final bytes = await ThumbnailHttpClient.instance.fetchBytes(
        resolved,
        timeout: timeout,
        freshConnection: freshConnection,
        onProgress: (cumulative, total) {
          chunkEvents.add(
            ImageChunkEvent(cumulativeBytesLoaded: cumulative, expectedTotalBytes: total),
          );
        },
      );
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (_) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
      rethrow;
    } finally {
      unawaited(chunkEvents.close().catchError((_) {}));
    }
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) return false;
    return other is _TimeoutNetworkImage && other.url == url;
  }

  @override
  int get hashCode => url.hashCode;

  @override
  String toString() => '${objectRuntimeType(this, '_TimeoutNetworkImage')}("$url")';
}
