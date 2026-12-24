import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
import '../services/video_share_service.dart';
import 'search_screen.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';

/// Displays the videos inside a YouTube playlist for phone and Google TV.
class PlaylistVideosScreen extends StatefulWidget {
  final PlaylistSummary playlist;
  final ProxyClient proxyClient;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const PlaylistVideosScreen({
    super.key,
    required this.playlist,
    required this.proxyClient,
    required this.isTv,
    required this.onSelectVideo,
  });

  @override
  State<PlaylistVideosScreen> createState() => _PlaylistVideosScreenState();
}

class _PlaylistVideosScreenState extends State<PlaylistVideosScreen> {
  PlaylistVideosData? _data;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadVideos();
  }

  Future<void> _loadVideos({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await widget.proxyClient.fetchPlaylistVideos(
        widget.playlist.id,
        refresh: refresh,
      );
      if (!mounted) return;
      if (refresh) {
        widget.proxyClient.watchProgress.reconcileWithServer(fetched.videos);
      }
      setState(() {
        _data = fetched;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
      setState(() {
        _error = message;
        _loading = false;
      });
      if (_data != null && _data!.videos.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Refresh failed: $message'),
              action: SnackBarAction(
                label: 'Retry',
                onPressed: () => _loadVideos(refresh: true),
              ),
            ),
          );
      }
    }
  }

  void _openVoiceSearch() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          proxyClient: widget.proxyClient,
          isTv: widget.isTv,
          onSelectVideo: widget.onSelectVideo,
          autoStartVoice: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = (_data?.title.isNotEmpty == true) ? _data!.title : widget.playlist.title;
    final subtitle = (_data?.subtitle.isNotEmpty == true)
        ? _data!.subtitle
        : (widget.playlist.videoCountText.isNotEmpty
            ? widget.playlist.videoCountText
            : widget.playlist.subtitle);

    return TvLongPressActionScope(
      onLongPress: widget.isTv ? _openVoiceSearch : null,
      child: Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F0F),
        surfaceTintColor: Colors.transparent,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 18),
            ),
            if (subtitle.isNotEmpty)
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Colors.grey[400], fontSize: 12),
              ),
          ],
        ),
        actions: [
          if (widget.isTv)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: 'Refresh',
                excludeFromSemantics: true,
                child: Semantics(
                  button: true,
                  enabled: !_loading,
                  label: 'Refresh',
                  child: TvFocusable(
                    key: const Key('playlist_refresh_button'),
                    borderRadius: BorderRadius.circular(24),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.all(8),
                    onTap: () {
                      if (!_loading) _loadVideos(refresh: true);
                    },
                    child: Opacity(
                      opacity: _loading ? 0.4 : 1.0,
                      child: const Icon(Icons.refresh, color: Colors.white),
                    ),
                  ),
                ),
              ),
            )
          else
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : () => _loadVideos(refresh: true),
              icon: const Icon(Icons.refresh, color: Colors.white),
            ),
        ],
      ),
      body: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    final videos = _data?.videos ?? const <RecommendedVideo>[];
    if (_loading && videos.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFFFF0033)),
      );
    }

    if (_error != null && videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.cloud_off_rounded, color: Color(0xFFFF5252), size: 48),
                const SizedBox(height: 16),
                Text(
                  'Unable to load playlist videos',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 8),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey[400], fontSize: 13),
                ),
                const SizedBox(height: 20),
                if (widget.isTv)
                  TvFocusable(
                    key: const Key('playlist_retry_button'),
                    autoFocus: true,
                    borderRadius: BorderRadius.circular(20),
                    normalBackgroundColor: AppColors.brandRed,
                    focusedBackgroundColor: AppColors.brandRed,
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                    onTap: () => _loadVideos(refresh: true),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.refresh, color: Colors.white, size: 18),
                        SizedBox(width: 6),
                        Text('Retry', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                      ],
                    ),
                  )
                else
                  ElevatedButton.icon(
                    onPressed: () => _loadVideos(refresh: true),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.brandRed,
                      foregroundColor: Colors.white,
                    ),
                    icon: const Icon(Icons.refresh),
                    label: const Text('Retry'),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    if (videos.isEmpty) {
      return Center(
        child: Text(
          'No playable videos in this playlist.',
          style: TextStyle(color: Colors.grey[400], fontSize: 15),
        ),
      );
    }

    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          return GridView.builder(
            key: const Key('tv_playlist_grid'),
            padding: const EdgeInsets.all(24),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 20,
              crossAxisSpacing: 20,
              childAspectRatio: 16 / 14,
            ),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
              return TvFocusable(
                autoFocus: index == 0,
                scaleFactor: 1.03,
                normalBackgroundColor: const Color(0xFF181818),
                focusedBackgroundColor: const Color(0xFF22222A),
                focusedBorderColor: Colors.white,
                onTap: () => widget.onSelectVideo(video),
                child: VideoThumbnailCard(video: video, compact: false),
              );
            },
          );
        }

        return RefreshIndicator(
          color: const Color(0xFFFF0033),
          onRefresh: () => _loadVideos(refresh: true),
          child: ListView.builder(
            key: const Key('phone_playlist_list'),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
              return InkWell(
                onTap: () => widget.onSelectVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    onShare: () => VideoShareService.shareVideoWithFeedback(
                      context,
                      videoId: video.id,
                      title: video.title,
                    ),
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
