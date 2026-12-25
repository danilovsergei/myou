import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../services/app_settings_service.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
import 'media_collection_widgets.dart';
import 'search_screen.dart';
import 'tv_focusable.dart';

/// Displays the videos inside a YouTube playlist for phone and Google TV.
class PlaylistVideosScreen extends StatefulWidget {
  final PlaylistSummary playlist;
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const PlaylistVideosScreen({
    super.key,
    required this.playlist,
    required this.proxyClient,
    this.settingsService,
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
  int _loadSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadVideos();
  }

  Future<void> _loadVideos({bool refresh = false}) async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await widget.proxyClient.fetchPlaylistVideos(
        widget.playlist.id,
        refresh: refresh,
      );
      if (!mounted || seq != _loadSeq) return;
      if (refresh) {
        widget.proxyClient.watchProgress.reconcileWithServer(fetched.videos);
      }
      setState(() {
        _data = fetched;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      final message = e.toString();
      setState(() {
        _error = message;
        _loading = false;
      });
      if (_data != null && _data!.videos.isNotEmpty) {
        showRefreshFailedSnackBar(context, message, onRetry: () => _loadVideos(refresh: true));
      }
    }
  }

  void _openVoiceSearch() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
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
        backgroundColor: AppColors.scaffoldBg,
        appBar: AppBar(
          backgroundColor: AppColors.scaffoldBg,
          surfaceTintColor: Colors.transparent,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                  fontSize: 18,
                ),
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
            AppBarRefreshButton(
              isTv: widget.isTv,
              buttonKey: const Key('playlist_refresh_button'),
              enabled: !_loading,
              onPressed: () => _loadVideos(refresh: true),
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
      return const Center(child: CircularProgressIndicator(color: AppColors.brandRed));
    }

    if (_error != null && videos.isEmpty) {
      return MediaErrorView(
        isTv: widget.isTv,
        icon: Icons.cloud_off_rounded,
        title: 'Unable to load playlist videos',
        error: _error!,
        retryKey: const Key('playlist_retry_button'),
        onRetry: () => _loadVideos(refresh: true),
      );
    }

    if (videos.isEmpty) {
      return RefreshableEmptyView(
        message: 'No playable videos in this playlist.',
        isTv: widget.isTv,
        onRefresh: () => _loadVideos(refresh: true),
      );
    }

    return VideoCollectionBody(
      isTv: widget.isTv,
      videos: videos,
      watchProgress: widget.proxyClient.watchProgress,
      onSelectVideo: widget.onSelectVideo,
      onRefresh: () => _loadVideos(refresh: true),
      gridKey: const Key('tv_playlist_grid'),
      listKey: const Key('phone_playlist_list'),
    );
  }
}
