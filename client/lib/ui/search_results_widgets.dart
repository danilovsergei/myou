import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/video_share_service.dart';
import 'app_theme.dart';
import 'media_collection_widgets.dart';
import 'tv_focusable.dart';
import 'video_search_controller.dart';
import 'video_thumbnail_card.dart';

/// Displays search empty hint, loading indicator, error retry state, or mixed
/// channel + video results for both Google TV and phone layouts.
class SearchResultsBody extends StatelessWidget {
  final VideoSearchController controller;
  final bool isTv;
  final FocusNode queryButtonFocusNode;
  final FocusNode firstResultFocusNode;
  final FocusNode retryFocusNode;
  final Future<void> Function({bool refresh}) onRetry;
  final void Function(SearchChannel channel) onOpenChannel;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const SearchResultsBody({
    super.key,
    required this.controller,
    required this.isTv,
    required this.queryButtonFocusNode,
    required this.firstResultFocusNode,
    required this.retryFocusNode,
    required this.onRetry,
    required this.onOpenChannel,
    required this.onSelectVideo,
  });

  @override
  Widget build(BuildContext context) {
    final hasSearched = controller.hasSearched;
    final loading = controller.loading;
    final error = controller.error;
    final activeQuery = controller.activeQuery;
    final channels = controller.channels;
    final videos = controller.videos;
    final watchProgress = controller.watchProgress;

    if (!hasSearched && !loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: isTv
              ? [
                  Icon(Icons.mic, size: 56, color: Colors.grey[500]),
                  const SizedBox(height: 12),
                  Text(
                    'Hold OK anywhere to voice search',
                    style: TextStyle(color: Colors.grey[300], fontSize: 16),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Short-press OK on the search bar to type',
                    style: TextStyle(color: Colors.grey[500], fontSize: 13),
                  ),
                ]
              : [
                  Icon(Icons.search, size: 56, color: Colors.grey[700]),
                  const SizedBox(height: 12),
                  Text(
                    'Search YouTube videos',
                    style: TextStyle(color: Colors.grey[400], fontSize: 16),
                  ),
                ],
        ),
      );
    }

    if (loading && channels.isEmpty && videos.isEmpty) {
      return const Center(child: CircularProgressIndicator(color: AppColors.brandRed));
    }

    if (error != null && channels.isEmpty && videos.isEmpty) {
      return MediaErrorView(
        isTv: isTv,
        error: error,
        retryKey: const Key('search_retry_button'),
        retryFocusNode: retryFocusNode,
        onRetryUp: () => queryButtonFocusNode.requestFocus(),
        onRetry: () => onRetry(refresh: true),
      );
    }

    if (channels.isEmpty && videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No results found for "$activeQuery".',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey[400], fontSize: 15),
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: watchProgress,
      builder: (context, _) {
        if (isTv) {
          return CustomScrollView(
            key: const Key('search_tv_grid'),
            slivers: [
              if (channels.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(24, 20, 24, videos.isNotEmpty ? 4 : 24),
                  sliver: SliverList.separated(
                    itemCount: channels.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 12),
                    itemBuilder: (context, index) {
                      final channel = channels[index];
                      return TvFocusable(
                        key: Key('search_channel_${channel.channelId}'),
                        focusNode: index == 0 ? firstResultFocusNode : null,
                        onUp: index == 0 ? () => queryButtonFocusNode.requestFocus() : null,
                        style: TvFocusableStyle(
                          normalBackgroundColor: AppColors.surfaceBg,
                          normalBorderColor: Colors.white12,
                          focusedBackgroundColor: AppColors.surfaceElevated,
                          focusedBorderColor: Colors.white,
                          borderRadius: BorderRadius.circular(14),
                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
                        ),
                        onTap: () => onOpenChannel(channel),
                        child: _SearchChannelCardContent(channel: channel, isTv: true),
                      );
                    },
                  ),
                ),
              if (videos.isNotEmpty)
                SliverPadding(
                  padding: const EdgeInsets.all(24),
                  sliver: SliverGrid(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 3,
                      mainAxisSpacing: 20,
                      crossAxisSpacing: 20,
                      childAspectRatio: tvScaledAspectRatio(context, 16 / 14),
                    ),
                    delegate: SliverChildBuilderDelegate((context, index) {
                      final video = watchProgress.applyTo(videos[index]);
                      return TvFocusable(
                        focusNode: (channels.isEmpty && index == 0) ? firstResultFocusNode : null,
                        onUp: (channels.isEmpty && index < 3)
                            ? () => queryButtonFocusNode.requestFocus()
                            : null,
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
                          showChannelRow: true,
                        ),
                      );
                    }, childCount: videos.length),
                  ),
                ),
            ],
          );
        }

        final totalCount = channels.length + videos.length;
        return RefreshIndicator(
          color: AppColors.brandRed,
          onRefresh: () => onRetry(refresh: true),
          child: ListView.builder(
            key: const Key('search_video_list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: totalCount,
            itemBuilder: (context, index) {
              if (index < channels.length) {
                final channel = channels[index];
                return Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
                  child: Material(
                    color: AppColors.surfaceBg,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: const BorderSide(color: Colors.white12),
                    ),
                    child: InkWell(
                      key: Key('search_channel_${channel.channelId}'),
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => onOpenChannel(channel),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                        child: _SearchChannelCardContent(channel: channel, isTv: false),
                      ),
                    ),
                  ),
                );
              }
              final video = watchProgress.applyTo(videos[index - channels.length]);
              return InkWell(
                onTap: () => onSelectVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    showChannelRow: true,
                    onShare: () =>
                        shareVideoWithFeedback(context, videoId: video.id, title: video.title),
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

class _SearchChannelCardContent extends StatelessWidget {
  final SearchChannel channel;
  final bool isTv;

  const _SearchChannelCardContent({required this.channel, required this.isTv});

  @override
  Widget build(BuildContext context) {
    final avatarSize = isTv ? 60.0 : 48.0;
    final subParts = <String>[
      if (channel.handle.isNotEmpty) channel.handle,
      if (channel.formattedSubscriberCount.isNotEmpty) channel.formattedSubscriberCount,
    ];
    final subtitle = subParts.join(' • ');

    return Row(
      children: [
        ChannelAvatar(
          imageUrl: channel.avatarUrl,
          name: channel.name,
          size: avatarSize,
          usePersonIcon: true,
        ),
        SizedBox(width: isTv ? 16 : 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      channel.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: isTv ? 18 : 15,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.brandRed.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: AppColors.brandRed.withValues(alpha: 0.6)),
                    ),
                    child: const Text(
                      'CHANNEL',
                      style: TextStyle(
                        color: AppColors.accentPinkSoft,
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ],
              ),
              if (subtitle.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: Colors.grey[400], fontSize: isTv ? 13 : 12),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        Icon(Icons.chevron_right, color: Colors.grey[400], size: isTv ? 26 : 22),
      ],
    );
  }
}
