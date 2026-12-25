import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'feed_formatters.dart';
import 'app_theme.dart';
import 'resilient_network_image.dart';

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
          child: const ColoredBox(color: AppColors.brandRed),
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
  final VoidCallback? onNotInterested;
  final VoidCallback? onDontRecommendChannel;

  const VideoThumbnailCard({
    super.key,
    required this.video,
    required this.compact,
    this.showChannelRow = true,
    this.onShare,
    this.onNotInterested,
    this.onDontRecommendChannel,
  });

  bool get _hasOverflowMenu => onNotInterested != null || onDontRecommendChannel != null;

  @override
  Widget build(BuildContext context) {
    final uploadedAgo = video.isLive
        ? ''
        : formatRelativeUploadTime(
            uploadTimestamp: video.uploadTimestamp,
            uploadDate: video.uploadDate,
          );
    final hasTrailingAction = _hasOverflowMenu || onShare != null;
    final trailingPadding = (compact && hasTrailingAction) ? 0.0 : (compact ? 12.0 : 10.0);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AspectRatio(
          aspectRatio: 16 / 9,
          child: ClipRRect(
            borderRadius: compact
                ? BorderRadius.zero
                : const BorderRadius.vertical(top: Radius.circular(8)),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (video.thumbnailUrl.isNotEmpty)
                  ResilientNetworkImage(
                    url: video.thumbnailUrl,
                    fallbackUrl: youtubeFallbackThumbnailUrl(video.thumbnailUrl, videoId: video.id),
                    fit: BoxFit.cover,
                    fallbackBuilder: (_) => _thumbnailFallback(),
                  )
                else
                  _thumbnailFallback(),
                if (video.durationText.isNotEmpty || video.isLive)
                  Positioned(
                    right: 8,
                    bottom: 8,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: video.isLive
                            ? AppColors.brandRed.withValues(alpha: 0.8)
                            : Colors.black.withValues(alpha: 0.82),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: Text(
                        video.durationText.isNotEmpty ? video.durationText : 'LIVE',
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
                  backgroundColor: AppColors.surfaceHover,
                  child: Text(
                    video.channel.trim().isNotEmpty
                        ? video.channel.trim().characters.first.toUpperCase()
                        : 'Y',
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
              if (_hasOverflowMenu)
                _buildOverflowMenuButton(context)
              else if (onShare != null)
                _buildShareButton(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildOverflowMenuButton(BuildContext context) {
    return IconButton(
      key: Key('video_menu_button_${video.id}'),
      tooltip: 'More options',
      onPressed: () => _showActionsSheet(context),
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      visualDensity: VisualDensity.standard,
      icon: Icon(Icons.more_vert, color: Colors.grey[400], size: 22),
    );
  }

  void _showActionsSheet(BuildContext context) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.surfaceBg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) {
        void runAndClose(VoidCallback action) {
          Navigator.of(sheetContext).pop();
          action();
        }

        return SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              if (onNotInterested != null)
                ListTile(
                  key: Key('video_action_not_interested_${video.id}'),
                  leading: const Icon(Icons.not_interested_rounded, color: Colors.white),
                  title: const Text('Not interested', style: TextStyle(color: Colors.white)),
                  onTap: () => runAndClose(onNotInterested!),
                ),
              if (onDontRecommendChannel != null)
                ListTile(
                  key: Key('video_action_dont_recommend_${video.id}'),
                  leading: const Icon(Icons.remove_circle_outline_rounded, color: Colors.white),
                  title: const Text(
                    "Don't recommend channel",
                    style: TextStyle(color: Colors.white),
                  ),
                  onTap: () => runAndClose(onDontRecommendChannel!),
                ),
              if (onShare != null)
                ListTile(
                  key: Key('video_action_share_${video.id}'),
                  leading: const Icon(Icons.share_outlined, color: Colors.white),
                  title: const Text('Share', style: TextStyle(color: Colors.white)),
                  onTap: () => runAndClose(onShare!),
                ),
              const SizedBox(height: 8),
            ],
          ),
        );
      },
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
          style: TextStyle(color: Colors.grey[400], fontSize: 13),
        ),
      ],
    );
  }

  Widget _buildSubtitleText(String text) {
    return Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Colors.grey[400], fontSize: 13),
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
      color: AppColors.surfaceElevated,
      child: const Center(child: Icon(Icons.play_circle_outline, color: Colors.white54, size: 42)),
    );
  }
}
