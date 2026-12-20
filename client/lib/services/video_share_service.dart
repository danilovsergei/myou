import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

typedef ShareTextFn = Future<void> Function(String text, {String? subject});

/// Shares YouTube video links via the Android native Share sheet (`myou/device`).
class VideoShareService {
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');

  @visibleForTesting
  static ShareTextFn? debugShareOverride;

  /// Builds a clean `https://youtu.be/<id>` URL, optionally appending `?t=<seconds>`.
  static String buildYouTubeUrl(String videoId, {Duration? timestamp}) {
    final trimmed = videoId.trim();
    if (trimmed.isEmpty) return '';
    final encoded = Uri.encodeComponent(trimmed);
    final seconds = timestamp?.inSeconds ?? 0;
    if (seconds > 0) {
      return 'https://youtu.be/$encoded?t=$seconds';
    }
    return 'https://youtu.be/$encoded';
  }

  /// Opens the native Android Share sheet with the video URL (and optional title as subject).
  static Future<void> shareVideo({
    required String videoId,
    String? title,
    Duration? timestamp,
  }) async {
    final url = buildYouTubeUrl(videoId, timestamp: timestamp);
    if (url.isEmpty) {
      throw ArgumentError('videoId must not be empty');
    }
    final trimmedTitle = title?.trim();
    final subject = (trimmedTitle != null && trimmedTitle.isNotEmpty) ? trimmedTitle : null;
    LogService.instance.log('[SHARE] Sharing $url');

    final override = debugShareOverride;
    if (override != null) {
      await override(url, subject: subject);
      return;
    }

    await _deviceChannel.invokeMethod<bool>('shareText', {
      'text': url,
      if (subject != null) 'subject': subject,
    });
  }

  /// Shares a video link and displays a SnackBar if launching the share sheet fails.
  static Future<void> shareVideoWithFeedback(
    BuildContext context, {
    required String videoId,
    String? title,
    Duration? timestamp,
  }) async {
    try {
      await shareVideo(videoId: videoId, title: title, timestamp: timestamp);
    } catch (e) {
      LogService.instance.log('[SHARE] Failed to share $videoId: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share link: $e')),
        );
      }
    }
  }
}
