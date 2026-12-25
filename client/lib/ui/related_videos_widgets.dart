import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import 'feed_formatters.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';
import 'app_theme.dart';
import 'resilient_network_image.dart';

/// Shared thumbnail with bottom-right duration or LIVE badge for related video cards.
class _RelatedThumbnail extends StatelessWidget {
  final RecommendedVideo video;

  const _RelatedThumbnail({required this.video});

  @override
  Widget build(BuildContext context) {
    final badgeText = video.isLive ? 'LIVE' : video.durationText;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Container(color: AppColors.surfaceElevated),
            if (video.thumbnailUrl.isNotEmpty)
              ResilientNetworkImage(
                url: video.thumbnailUrl,
                fallbackUrl: youtubeFallbackThumbnailUrl(video.thumbnailUrl, videoId: video.id),
                fit: BoxFit.cover,
                fallbackBuilder: (_) => const Center(
                  child: Icon(Icons.play_arrow_rounded, color: Colors.white30, size: 28),
                ),
              )
            else
              const Center(child: Icon(Icons.play_arrow_rounded, color: Colors.white30, size: 28)),
            if (badgeText.isNotEmpty)
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                  decoration: BoxDecoration(
                    color: video.isLive ? AppColors.brandRed : Colors.black.withValues(alpha: 0.82),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    badgeText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            VideoWatchProgressBar(video: video),
          ],
        ),
      ),
    );
  }
}

/// Vertical YouTube-style "Up next" list rendered below the description in portrait mode.
class PortraitRelatedVideosSection extends StatelessWidget {
  final List<RecommendedVideo> videos;
  final bool loading;
  final String? error;
  final VoidCallback onRetry;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const PortraitRelatedVideosSection({
    super.key,
    required this.videos,
    required this.loading,
    required this.error,
    required this.onRetry,
    required this.onSelectVideo,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('portrait_related_videos'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Up next',
          style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        if (loading && videos.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5, color: AppColors.brandRed),
              ),
            ),
          )
        else if (error != null && videos.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.surfaceBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    error!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: Colors.grey[400], fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(onPressed: onRetry, child: const Text('Retry')),
              ],
            ),
          )
        else if (videos.isEmpty)
          Text('No related videos found.', style: TextStyle(color: Colors.grey[500], fontSize: 13))
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: videos.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, index) {
              final video = videos[index];
              final uploadedAgo = formatRelativeUploadTime(
                uploadTimestamp: video.uploadTimestamp,
                uploadDate: video.uploadDate,
              );
              final metaParts = [
                if (video.channel.isNotEmpty) video.channel,
                if (uploadedAgo.isNotEmpty) uploadedAgo,
              ];
              return Material(
                color: Colors.transparent,
                child: InkWell(
                  key: Key('related_video_card_${video.id}'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => onSelectVideo(video),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 128, child: _RelatedThumbnail(video: video)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              video.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                height: 1.25,
                              ),
                            ),
                            if (metaParts.isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(
                                metaParts.join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(color: Colors.grey[400], fontSize: 12),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }
}

/// Bottom horizontal carousel overlay shown on swipe-up (phone landscape) or D-pad Down (TV).
class FullscreenRelatedCarousel extends StatelessWidget {
  final List<RecommendedVideo> videos;
  final bool isTv;
  final FocusNode firstCardFocusNode;
  final VoidCallback onDismiss;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const FullscreenRelatedCarousel({
    super.key,
    required this.videos,
    required this.isTv,
    required this.firstCardFocusNode,
    required this.onDismiss,
    required this.onSelectVideo,
  });

  @override
  Widget build(BuildContext context) {
    final cardWidth = isTv ? 260.0 : 210.0;
    final textScale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.0);
    final listHeight = cardWidth * 9 / 16 + (isTv ? 96.0 : 84.0) * textScale;
    final bottomPad = MediaQuery.paddingOf(context).bottom;

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: GestureDetector(
        key: const Key('fullscreen_related_carousel'),
        behavior: HitTestBehavior.opaque,
        // Swallow taps on empty carousel space so the parent viewport doesn't dismiss the overlay.
        onTap: () {},
        onVerticalDragEnd: isTv
            ? null
            : (details) {
                if ((details.primaryVelocity ?? 0) > 200) {
                  onDismiss();
                }
              },
        child: Container(
          padding: EdgeInsets.fromLTRB(
            isTv ? 32 : 16,
            10,
            isTv ? 32 : 16,
            bottomPad + (isTv ? 20 : 12),
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.bottomCenter,
              end: Alignment.topCenter,
              colors: [
                Colors.black.withValues(alpha: 0.96),
                Colors.black.withValues(alpha: 0.86),
                Colors.black.withValues(alpha: 0.0),
              ],
              stops: const [0.0, 0.78, 1.0],
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!isTv)
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 8),
                    decoration: BoxDecoration(
                      color: Colors.white38,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Up next',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: isTv ? 18 : 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (isTv)
                    Tooltip(
                      message: 'Hide related videos',
                      excludeFromSemantics: true,
                      child: Semantics(
                        label: 'Hide related videos',
                        button: true,
                        child: TvFocusable(
                          key: const Key('close_related_carousel_button'),
                          style: TvFocusableStyle(
                            borderRadius: BorderRadius.circular(20),
                            focusedBorderColor: Colors.white,
                            padding: const EdgeInsets.all(6),
                          ),
                          onTap: onDismiss,
                          child: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
                        ),
                      ),
                    )
                  else
                    IconButton(
                      key: const Key('close_related_carousel_button'),
                      onPressed: onDismiss,
                      icon: const Icon(Icons.keyboard_arrow_down_rounded, color: Colors.white),
                      tooltip: 'Hide related videos',
                    ),
                ],
              ),
              const SizedBox(height: 6),
              SizedBox(
                height: listHeight,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
                  itemCount: videos.length,
                  separatorBuilder: (_, _) => SizedBox(width: isTv ? 16 : 12),
                  itemBuilder: (_, index) {
                    final video = videos[index];
                    final cardBody = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _RelatedThumbnail(video: video),
                        const SizedBox(height: 6),
                        Text(
                          video.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: isTv ? 14 : 12,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                          ),
                        ),
                        if (video.channel.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            video.channel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Colors.grey[400], fontSize: isTv ? 12 : 11),
                          ),
                        ],
                      ],
                    );

                    if (isTv) {
                      return SizedBox(
                        width: cardWidth,
                        child: TvFocusable(
                          key: Key('related_video_card_${video.id}'),
                          focusNode: index == 0 ? firstCardFocusNode : null,
                          onUp: onDismiss,
                          onTap: () => onSelectVideo(video),
                          style: TvFocusableStyle(
                            borderRadius: BorderRadius.circular(10),
                            focusedBorderColor: AppColors.tvFocusBlue,
                            focusedBorderWidth: 3.0,
                            padding: const EdgeInsets.all(6),
                          ),
                          child: cardBody,
                        ),
                      );
                    }

                    return SizedBox(
                      width: cardWidth,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          key: Key('related_video_card_${video.id}'),
                          borderRadius: BorderRadius.circular(10),
                          onTap: () => onSelectVideo(video),
                          child: Padding(padding: const EdgeInsets.all(4), child: cardBody),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
