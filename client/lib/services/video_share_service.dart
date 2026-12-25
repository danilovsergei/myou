import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

/// Shares YouTube video and playlist links via the Android native Share sheet (`myou/device`).
const MethodChannel _deviceChannel = MethodChannel('myou/device');

/// Builds a clean `https://youtu.be/<id>` URL, optionally appending `?t=<seconds>`.
String buildYouTubeUrl(String videoId, {Duration? timestamp}) {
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
String buildYouTubePlaylistUrl(String playlistId) {
  final trimmed = playlistId.trim();
  if (trimmed.isEmpty) return '';
  final normalized = trimmed.startsWith('VL') && trimmed.length > 2
      ? trimmed.substring(2)
      : trimmed;
  return 'https://www.youtube.com/playlist?list=${Uri.encodeComponent(normalized)}';
}

/// Opens the native Android Share sheet with the video URL (and optional title as subject).
Future<void> shareVideo({required String videoId, String? title, Duration? timestamp}) async {
  final url = buildYouTubeUrl(videoId, timestamp: timestamp);
  if (url.isEmpty) {
    throw ArgumentError('videoId must not be empty');
  }
  await _shareUrl(url: url, title: title);
}

/// Shares a video link and displays a SnackBar if launching the share sheet fails.
Future<void> shareVideoWithFeedback(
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
Future<void> sharePlaylist({required String playlistId, String? title}) async {
  final url = buildYouTubePlaylistUrl(playlistId);
  if (url.isEmpty) {
    throw ArgumentError('playlistId must not be empty');
  }
  await _shareUrl(url: url, title: title);
}

/// Shares a playlist link and displays a SnackBar if launching the share sheet fails.
Future<void> sharePlaylistWithFeedback(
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

Future<void> _shareUrl({required String url, String? title}) async {
  final trimmedTitle = title?.trim();
  final subject = (trimmedTitle != null && trimmedTitle.isNotEmpty) ? trimmedTitle : null;
  final uri = Uri.tryParse(url);
  final logHost = (uri != null && uri.host.isNotEmpty) ? '${uri.scheme}://${uri.host}' : 'link';
  LogService.instance.log('[SHARE] Sharing $logHost');
  await _deviceChannel.invokeMethod<bool>('shareText', {'text': url, 'subject': ?subject});
}

Future<void> _shareWithFeedback(
  BuildContext context, {
  required String logLabel,
  required Future<void> Function() action,
}) async {
  try {
    await action();
  } catch (e) {
    LogService.instance.log('[SHARE] Failed to share $logLabel: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to share link: $e')));
    }
  }
}
