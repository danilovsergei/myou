import 'package:flutter/material.dart';

import '../models/video_models.dart';

/// YouTube-style red watch-progress bar pinned along the bottom edge of a thumbnail.
class VideoWatchProgressBar extends StatelessWidget {
  final RecommendedVideo video;

  const VideoWatchProgressBar({super.key, required this.video});

  @override
  Widget build(BuildContext context) {
    final pct = video.watchedPercent;
    if (video.isLive || pct == null || pct <= 0) {
      return const SizedBox.shrink();
    }
    final factor = pct.clamp(1, 100) / 100.0;
    return Positioned(
      key: Key('video_progress_bar_${video.id}'),
      left: 0,
      right: 0,
      bottom: 0,
      height: 3.5,
      child: DecoratedBox(
        decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.30)),
        child: FractionallySizedBox(
          alignment: Alignment.centerLeft,
          widthFactor: factor,
          child: const ColoredBox(color: Color(0xFFFF0033)),
        ),
      ),
    );
  }
}

/// Shared YouTube-style video card displaying 16:9 thumbnail, duration/live badge, title,
/// and optional author channel row.
class VideoThumbnailCard extends StatelessWidget {
  final RecommendedVideo video;
  final bool compact;
  final bool showChannelRow;
  final VoidCallback? onShare;

  const VideoThumbnailCard({
    super.key,
    required this.video,
    required this.compact,
    this.showChannelRow = true,
    this.onShare,
  });

  @override
  Widget build(BuildContext context) {
    final uploadedAgo = video.isLive
        ? ''
        : formatRelativeUploadTime(
            uploadTimestamp: video.uploadTimestamp,
            uploadDate: video.uploadDate,
          );
    final trailingPadding = (compact && onShare != null) ? 0.0 : (compact ? 12.0 : 10.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: compact ? BorderRadius.zero : const BorderRadius.vertical(top: Radius.circular(8)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (video.thumbnailUrl.isNotEmpty)
                  Image.network(
                    video.thumbnailUrl,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => _thumbnailFallback(),
                  )
                else
                  _thumbnailFallback(),
                if (video.durationText.isNotEmpty)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: video.isLive
                            ? const Color(0xCCFF0033)
                            : Colors.black.withValues(alpha: 0.82),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        video.durationText,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                VideoWatchProgressBar(video: video),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(compact ? 12 : 10, 10, trailingPadding, compact ? 0 : 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (showChannelRow) ...[
                CircleAvatar(
                  radius: 17,
                  backgroundColor: const Color(0xFF2B2B33),
                  child: Text(
                    video.channel.isNotEmpty ? video.channel[0].toUpperCase() : 'Y',
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildTitle(),
                    if (showChannelRow) ...[
                      const SizedBox(height: 4),
                      _buildChannelSubtitle(uploadedAgo),
                    ] else if (uploadedAgo.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      _buildSubtitleText(uploadedAgo),
                    ],
                  ],
                ),
              ),
              if (onShare != null) _buildShareButton(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildShareButton() {
    return IconButton(
      key: Key('video_share_button_${video.id}'),
      tooltip: 'Share video',
      onPressed: onShare,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      visualDensity: VisualDensity.standard,
      icon: Icon(Icons.share_outlined, color: Colors.grey[400], size: 20),
    );
  }

  Widget _buildChannelSubtitle(String uploadedAgo) {
    if (video.channel.isEmpty) {
      return _buildSubtitleText(uploadedAgo);
    }
    if (uploadedAgo.isEmpty) {
      return _buildSubtitleText(video.channel);
    }
    // Truncate only the channel name so the relative upload date stays readable.
    return Row(
      children: [
        Flexible(child: _buildSubtitleText(video.channel)),
        Text(
          ' • $uploadedAgo',
          maxLines: 1,
          style: TextStyle(
            color: Colors.grey[400],
            fontSize: 13,
          ),
        ),
      ],
    );
  }

  Widget _buildSubtitleText(String text) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Colors.grey[400],
        fontSize: 13,
      ),
    );
  }

  Widget _buildTitle() {
    return Text(
      video.title,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: Colors.white,
        fontSize: compact ? 15 : 14,
        fontWeight: FontWeight.w600,
        height: 1.25,
      ),
    );
  }

  Widget _thumbnailFallback() {
    return Container(
      color: const Color(0xFF1F1F26),
      child: const Center(
        child: Icon(Icons.play_circle_outline, color: Colors.white54, size: 42),
      ),
    );
  }
}
