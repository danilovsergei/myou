import 'package:flutter/material.dart';
import 'package:myou_protocol/myou_protocol.dart';

import '../services/video_share_service.dart';
import '../services/watch_progress_store.dart';
import 'app_theme.dart';
import 'feed_chrome_widgets.dart';
import 'resilient_network_image.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';

class AppBarRefreshButton extends StatelessWidget {
  final bool isTv;
  final Key? buttonKey;
  final String tooltip;
  final bool enabled;
  final VoidCallback onPressed;

  const AppBarRefreshButton({
    super.key,
    required this.isTv,
    this.buttonKey,
    this.tooltip = 'Refresh',
    required this.enabled,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final button = FeedActionIconButton(
      isTv: isTv,
      buttonKey: buttonKey,
      tooltip: tooltip,
      onPressed: enabled ? onPressed : null,
      icon: const Icon(Icons.refresh, color: Colors.white),
    );
    if (!isTv) return button;
    return Padding(padding: const EdgeInsets.only(right: 8), child: button);
  }
}

class MediaErrorView extends StatelessWidget {
  final bool isTv;
  final String error;
  final VoidCallback onRetry;
  final String? title;
  final IconData icon;
  final Key? retryKey;
  final FocusNode? retryFocusNode;
  final VoidCallback? onRetryUp;
  final Widget? secondaryAction;

  const MediaErrorView({
    super.key,
    required this.isTv,
    required this.error,
    required this.onRetry,
    this.title,
    this.icon = Icons.error_outline,
    this.retryKey,
    this.retryFocusNode,
    this.onRetryUp,
    this.secondaryAction,
  });

  @override
  Widget build(BuildContext context) {
    final primaryAction = isTv
        ? TvFocusable(
            key: retryKey,
            focusNode: retryFocusNode,
            autoFocus: retryFocusNode == null,
            onUp: onRetryUp,
            style: TvFocusableStyle(
              borderRadius: BorderRadius.circular(24),
              normalBackgroundColor: AppColors.brandRed,
              focusedBackgroundColor: AppColors.brandRed,
              focusedBorderColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            ),
            onTap: onRetry,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.refresh, color: Colors.white, size: 18),
                SizedBox(width: 6),
                Text(
                  'Retry',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          )
        : ElevatedButton.icon(
            key: retryKey,
            focusNode: retryFocusNode,
            onPressed: onRetry,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppColors.brandRed,
              foregroundColor: Colors.white,
            ),
            icon: const Icon(Icons.refresh),
            label: const Text('Retry'),
          );

    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: AppColors.errorRed, size: title == null ? 44 : 48),
              SizedBox(height: title == null ? 12 : 16),
              if (title != null) ...[
                Text(
                  title!,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
              ),
              SizedBox(height: title == null ? 16 : 20),
              if (secondaryAction == null)
                primaryAction
              else
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [primaryAction, secondaryAction!],
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Circular channel avatar with optional monogram or person fallback.
class ChannelAvatar extends StatelessWidget {
  final String imageUrl;
  final String name;
  final double size;
  final bool usePersonIcon;

  const ChannelAvatar({
    super.key,
    required this.imageUrl,
    required this.name,
    required this.size,
    this.usePersonIcon = false,
  });

  Widget _fallback() {
    if (usePersonIcon) {
      return Container(
        width: size,
        height: size,
        color: AppColors.surfaceHover,
        child: Icon(Icons.person, color: Colors.white60, size: size * 0.55),
      );
    }
    final trimmed = name.trim();
    final initial = trimmed.isNotEmpty ? trimmed.characters.first.toUpperCase() : '?';
    return Container(
      width: size,
      height: size,
      color: AppColors.surfaceHover,
      alignment: Alignment.center,
      child: Text(
        initial,
        style: TextStyle(color: Colors.white70, fontWeight: FontWeight.w700, fontSize: size * 0.42),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ClipOval(
      child: SizedBox(
        width: size,
        height: size,
        child: imageUrl.isNotEmpty
            ? ResilientNetworkImage(
                url: imageUrl,
                width: size,
                height: size,
                fit: BoxFit.cover,
                fallbackBuilder: (_) => _fallback(),
              )
            : _fallback(),
      ),
    );
  }
}

class VideoCollectionBody extends StatelessWidget {
  final bool isTv;
  final List<RecommendedVideo> videos;
  final WatchProgressStore watchProgress;
  final ValueChanged<RecommendedVideo> onSelectVideo;
  final Future<void> Function() onRefresh;
  final Key? gridKey;
  final Key? listKey;
  final EdgeInsetsGeometry? gridPadding;
  final bool autoFocusFirst;
  final bool showChannelRow;
  final void Function(RecommendedVideo video, VideoFeedbackAction action)? onVideoFeedback;

  const VideoCollectionBody({
    super.key,
    required this.isTv,
    required this.videos,
    required this.watchProgress,
    required this.onSelectVideo,
    required this.onRefresh,
    this.gridKey,
    this.listKey,
    this.gridPadding,
    this.autoFocusFirst = true,
    this.showChannelRow = true,
    this.onVideoFeedback,
  });

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: watchProgress,
      builder: (context, _) {
        if (isTv) {
          return GridView.builder(
            key: gridKey,
            padding: gridPadding ?? const EdgeInsets.all(24),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 20,
              crossAxisSpacing: 20,
              childAspectRatio: tvScaledAspectRatio(context, 16 / 14),
            ),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = watchProgress.applyTo(videos[index]);
              return TvFocusable(
                autoFocus: autoFocusFirst && index == 0,
                style: const TvFocusableStyle(
                  scaleFactor: 1.03,
                  normalBackgroundColor: AppColors.surfaceBg,
                  focusedBackgroundColor: AppColors.surfaceElevated,
                  focusedBorderColor: Colors.white,
                ),
                onTap: () => onSelectVideo(video),
                child: VideoThumbnailCard(
                  video: video,
                  compact: false,
                  showChannelRow: showChannelRow,
                ),
              );
            },
          );
        }

        return RefreshIndicator(
          color: AppColors.brandRed,
          onRefresh: onRefresh,
          child: ListView.builder(
            key: listKey,
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = watchProgress.applyTo(videos[index]);
              return InkWell(
                onTap: () => onSelectVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    showChannelRow: showChannelRow,
                    onShare: () =>
                        shareVideoWithFeedback(context, videoId: video.id, title: video.title),
                    onNotInterested: (onVideoFeedback != null && video.canMarkNotInterested)
                        ? () => onVideoFeedback!(video, VideoFeedbackAction.notInterested)
                        : null,
                    onDontRecommendChannel:
                        (onVideoFeedback != null && video.canDontRecommendChannel)
                        ? () => onVideoFeedback!(video, VideoFeedbackAction.dontRecommendChannel)
                        : null,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }
}

class RefreshableEmptyView extends StatelessWidget {
  final String message;
  final bool isTv;
  final Future<void> Function() onRefresh;

  const RefreshableEmptyView({
    super.key,
    required this.message,
    required this.isTv,
    required this.onRefresh,
  });

  @override
  Widget build(BuildContext context) {
    final empty = Center(
      child: Text(message, style: TextStyle(color: Colors.grey[400], fontSize: 15)),
    );
    if (isTv) return empty;
    return RefreshIndicator(
      color: AppColors.brandRed,
      onRefresh: onRefresh,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: constraints.maxHeight),
            child: empty,
          ),
        ),
      ),
    );
  }
}

void showRefreshFailedSnackBar(
  BuildContext context,
  String message, {
  required VoidCallback onRetry,
}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text('Refresh failed: $message'),
        action: SnackBarAction(label: 'Retry', onPressed: onRetry),
      ),
    );
}
