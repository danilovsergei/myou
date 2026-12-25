import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/video_share_service.dart';
import 'app_theme.dart';
import 'resilient_network_image.dart';
import 'tv_focusable.dart';

class FeedPlaylistsTab extends StatelessWidget {
  final bool isTv;
  final List<PlaylistSummary> playlists;
  final Future<void> Function() onRefresh;
  final ValueChanged<PlaylistSummary> onOpenPlaylist;

  const FeedPlaylistsTab({
    super.key,
    required this.isTv,
    required this.playlists,
    required this.onRefresh,
    required this.onOpenPlaylist,
  });

  @override
  Widget build(BuildContext context) {
    if (isTv) {
      return GridView.builder(
        key: const Key('tv_playlists_grid'),
        padding: const EdgeInsets.all(24),
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 20,
          crossAxisSpacing: 20,
          childAspectRatio: tvScaledAspectRatio(context, 16 / 15),
        ),
        itemCount: playlists.length,
        itemBuilder: (context, index) {
          final playlist = playlists[index];
          return TvFocusable(
            autoFocus: index == 0,
            style: const TvFocusableStyle(
              scaleFactor: 1.03,
              normalBackgroundColor: AppColors.surfaceBg,
              focusedBackgroundColor: AppColors.surfaceElevated,
              focusedBorderColor: Colors.white,
            ),
            onTap: () => onOpenPlaylist(playlist),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(aspectRatio: 16 / 9, child: _buildPlaylistThumbnail(playlist)),
                Padding(
                  padding: const EdgeInsets.all(8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        playlist.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      if (playlist.subtitle.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(
                          playlist.subtitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Colors.grey[400], fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      );
    }

    return RefreshIndicator(
      color: AppColors.brandRed,
      onRefresh: onRefresh,
      child: ListView.builder(
        key: const Key('phone_playlists_list'),
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        itemCount: playlists.length,
        itemBuilder: (context, index) {
          final playlist = playlists[index];
          return InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => onOpenPlaylist(playlist),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 150,
                    height: 84,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: _buildPlaylistThumbnail(playlist),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          playlist.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                            fontSize: 15,
                          ),
                        ),
                        if (playlist.subtitle.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            playlist.subtitle,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: Colors.grey[400], fontSize: 12),
                          ),
                        ],
                      ],
                    ),
                  ),
                  IconButton(
                    key: Key('playlist_share_button_${playlist.id}'),
                    tooltip: 'Share playlist',
                    onPressed: () => sharePlaylistWithFeedback(
                      context,
                      playlistId: playlist.id,
                      title: playlist.title,
                    ),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                    visualDensity: VisualDensity.standard,
                    icon: Icon(Icons.share_outlined, color: Colors.grey[400], size: 20),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildPlaylistThumbnail(PlaylistSummary playlist) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (playlist.thumbnailUrl.isNotEmpty)
          ResilientNetworkImage(
            url: playlist.thumbnailUrl,
            fallbackUrl: youtubeFallbackThumbnailUrl(playlist.thumbnailUrl),
            fit: BoxFit.cover,
            fallbackBuilder: (_) => _playlistFallbackBox(),
          )
        else
          _playlistFallbackBox(),
        if (playlist.videoCountText.isNotEmpty)
          Positioned(
            right: 6,
            bottom: 6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.playlist_play_rounded, color: Colors.white, size: 14),
                  const SizedBox(width: 2),
                  Text(
                    playlist.videoCountText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _playlistFallbackBox() => Container(
    color: AppColors.surfaceElevated,
    child: const Center(child: Icon(Icons.playlist_play_rounded, color: Colors.white54, size: 36)),
  );
}
