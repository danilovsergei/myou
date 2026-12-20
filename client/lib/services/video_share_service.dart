import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

typedef ShareTextFn = Future<void> Function(String text, {String? subject});

/// Shares YouTube video and playlist links via the Android native Share sheet (`myou/device`).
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

  /// Builds a clean `https://www.youtube.com/playlist?list=<id>` URL.
  static String buildYouTubePlaylistUrl(String playlistId) {
    final trimmed = playlistId.trim();
    if (trimmed.isEmpty) return '';
    final normalized = trimmed.startsWith('VL') && trimmed.length > 2
        ? trimmed.substring(2)
        : trimmed;
    return 'https://www.youtube.com/playlist?list=${Uri.encodeComponent(normalized)}';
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
    await _shareUrl(url: url, title: title);
  }

  /// Shares a video link and displays a SnackBar if launching the share sheet fails.
  static Future<void> shareVideoWithFeedback(
    BuildContext context, {
    required String videoId,
    String? title,
    Duration? timestamp,
  }) async {
    await _shareWithFeedback(
      context,
      logLabel: videoId,
      action: () => shareVideo(videoId: videoId, title: title, timestamp: timestamp),
    );
  }

  /// Opens the native Android Share sheet with the playlist URL (and optional title as subject).
  static Future<void> sharePlaylist({
    required String playlistId,
    String? title,
  }) async {
    final url = buildYouTubePlaylistUrl(playlistId);
    if (url.isEmpty) {
      throw ArgumentError('playlistId must not be empty');
    }
    await _shareUrl(url: url, title: title);
  }

  /// Shares a playlist link and displays a SnackBar if launching the share sheet fails.
  static Future<void> sharePlaylistWithFeedback(
    BuildContext context, {
    required String playlistId,
    String? title,
  }) async {
    await _shareWithFeedback(
      context,
      logLabel: 'playlist $playlistId',
      action: () => sharePlaylist(playlistId: playlistId, title: title),
    );
  }

  static Future<void> _shareUrl({required String url, String? title}) async {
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
      'subject': ?subject,
    });
  }

  static Future<void> _shareWithFeedback(
    BuildContext context, {
    required String logLabel,
    required Future<void> Function() action,
  }) async {
    try {
      await action();
    } catch (e) {
      LogService.instance.log('[SHARE] Failed to share $logLabel: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to share link: $e')),
        );
      }
    }
  }
}
