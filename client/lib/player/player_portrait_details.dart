import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../ui/app_theme.dart';
import '../ui/linkified_text.dart';
import '../ui/related_videos_widgets.dart';
import '../ui/video_chapters_widgets.dart';

class PlayerPortraitLikePill extends StatelessWidget {
  final VideoLikeInfo likeInfo;
  final ValueChanged<VideoLikeStatus> onToggle;

  const PlayerPortraitLikePill({
    super.key,
    required this.likeInfo,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final isLiked = likeInfo.status == VideoLikeStatus.like;
    final isDisliked = likeInfo.status == VideoLikeStatus.dislike;
    final countText = likeInfo.displayLikeCount;

    return Row(
      children: [
        Container(
          key: const Key('portrait_like_dislike_pill'),
          decoration: BoxDecoration(
            color: AppColors.surfaceCard,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white12),
          ),
          child: Material(
            color: Colors.transparent,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Tooltip(
                  message: isLiked ? 'Unlike' : 'Like',
                  child: InkWell(
                    key: const Key('portrait_like_button'),
                    borderRadius: const BorderRadius.horizontal(left: Radius.circular(20)),
                    onTap: () => onToggle(VideoLikeStatus.like),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isLiked ? Icons.thumb_up_rounded : Icons.thumb_up_outlined,
                              color: Colors.white,
                              size: 19,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              countText.isNotEmpty ? countText : 'Like',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                Container(width: 1, height: 22, color: Colors.white12),
                Tooltip(
                  message: isDisliked ? 'Remove dislike' : 'Dislike',
                  child: InkWell(
                    key: const Key('portrait_dislike_button'),
                    borderRadius: const BorderRadius.horizontal(right: Radius.circular(20)),
                    onTap: () => onToggle(VideoLikeStatus.dislike),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        child: Icon(
                          isDisliked ? Icons.thumb_down_rounded : Icons.thumb_down_outlined,
                          color: Colors.white,
                          size: 19,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class PlayerPortraitDetailsPanel extends StatelessWidget {
  final String title;
  final String channel;
  final String channelId;
  final String uploadDate;
  final String description;
  final bool loading;
  final VideoLikeInfo likeInfo;
  final List<VideoChapter> chapters;
  final int activeChapterIndex;
  final List<RecommendedVideo> relatedVideos;
  final bool relatedLoading;
  final String? relatedError;
  final VoidCallback onOpenAuthorChannel;
  final VoidCallback onShare;
  final ValueChanged<VideoLikeStatus> onToggleLike;
  final ValueChanged<VideoChapter> onSelectChapter;
  final ValueChanged<String> onTapDescriptionLink;
  final VoidCallback onRetryRelated;
  final ValueChanged<RecommendedVideo> onSelectRelatedVideo;

  const PlayerPortraitDetailsPanel({
    super.key,
    required this.title,
    required this.channel,
    required this.channelId,
    required this.uploadDate,
    required this.description,
    required this.loading,
    required this.likeInfo,
    required this.chapters,
    required this.activeChapterIndex,
    required this.relatedVideos,
    required this.relatedLoading,
    required this.relatedError,
    required this.onOpenAuthorChannel,
    required this.onShare,
    required this.onToggleLike,
    required this.onSelectChapter,
    required this.onTapDescriptionLink,
    required this.onRetryRelated,
    required this.onSelectRelatedVideo,
  });

  @override
  Widget build(BuildContext context) {
    final formattedDate = formatUploadDate(uploadDate);
    final channelInitial = channel.isNotEmpty ? channel[0].toUpperCase() : 'C';
    final canOpenChannel = channelId.isNotEmpty;

    return SingleChildScrollView(
      key: const Key('portrait_video_details'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            key: const Key('portrait_video_title'),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.w700,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: Material(
                  color: AppColors.surfaceCard,
                  borderRadius: BorderRadius.circular(10),
                  child: InkWell(
                    key: const Key('portrait_channel_button'),
                    borderRadius: BorderRadius.circular(10),
                    onTap: canOpenChannel ? onOpenAuthorChannel : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          CircleAvatar(
                            radius: 18,
                            backgroundColor: AppColors.brandRed,
                            child: Text(
                              channelInitial,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  channel,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (canOpenChannel)
                                  Text(
                                    'View channel videos',
                                    style: TextStyle(color: Colors.grey[400], fontSize: 12),
                                  ),
                              ],
                            ),
                          ),
                          if (canOpenChannel) ...[
                            const Icon(Icons.video_library_outlined, color: Colors.white70, size: 20),
                            const SizedBox(width: 4),
                            const Icon(Icons.chevron_right, color: Colors.white54, size: 20),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Material(
                color: AppColors.surfaceCard,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                  side: const BorderSide(color: Colors.white12),
                ),
                child: IconButton(
                  key: const Key('portrait_share_button'),
                  onPressed: onShare,
                  tooltip: 'Share',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  icon: const Icon(Icons.share_outlined, color: Colors.white, size: 20),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          PlayerPortraitLikePill(likeInfo: likeInfo, onToggle: onToggleLike),
          const SizedBox(height: 14),
          if (chapters.isNotEmpty) ...[
            PortraitChaptersSection(
              chapters: chapters,
              activeIndex: activeChapterIndex,
              onSelectChapter: onSelectChapter,
            ),
            const SizedBox(height: 14),
          ],
          Container(
            key: const Key('portrait_description_card'),
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.surfaceCard,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: Colors.white10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (formattedDate.isNotEmpty) ...[
                  Text(
                    'Uploaded $formattedDate',
                    key: const Key('portrait_upload_date'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                if (description.isNotEmpty)
                  LinkifiedSelectableText(
                    key: const Key('portrait_video_description'),
                    text: description,
                    onTapLink: onTapDescriptionLink,
                    style: TextStyle(color: Colors.grey[300], fontSize: 13, height: 1.45),
                  )
                else
                  SelectableText(
                    loading ? 'Loading description...' : 'No description available.',
                    key: const Key('portrait_video_description'),
                    style: TextStyle(color: Colors.grey[500], fontSize: 13, height: 1.45),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          PortraitRelatedVideosSection(
            videos: relatedVideos,
            loading: relatedLoading,
            error: relatedError,
            onRetry: onRetryRelated,
            onSelectVideo: onSelectRelatedVideo,
          ),
        ],
      ),
    );
  }
}
