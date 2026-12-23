import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../player/player_backend.dart';
import '../player/player_screen.dart';
import '../services/app_settings_service.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import 'search_screen.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';

/// Displays an author's channel header and newest-to-oldest uploads (YouTube Videos tab style).
class ChannelScreen extends StatefulWidget {
  final String channelId;
  final String initialChannelName;
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final ValueChanged<RecommendedVideo>? onSelectVideo;
  @visibleForTesting
  final PlayerBackend Function()? playerBackendFactory;
  @visibleForTesting
  final MediaServiceBridge? mediaServiceBridgeOverride;

  const ChannelScreen({
    super.key,
    required this.channelId,
    required this.initialChannelName,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    this.onSelectVideo,
    this.playerBackendFactory,
    this.mediaServiceBridgeOverride,
  });

  @override
  State<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends State<ChannelScreen> {
  ChannelVideosData? _data;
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
      final fetched = await widget.proxyClient.fetchChannelVideos(
        widget.channelId,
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

  void _openVideo(RecommendedVideo video) {
    final override = widget.onSelectVideo;
    if (override != null) {
      override(video);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlayerScreen(
          video: video,
          proxyClient: widget.proxyClient,
          settingsService: widget.settingsService,
          isTv: widget.isTv,
          playerBackend: widget.playerBackendFactory?.call(),
          mediaServiceBridge: widget.mediaServiceBridgeOverride,
        ),
      ),
    );
  }

  void _openVoiceSearch() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          proxyClient: widget.proxyClient,
          isTv: widget.isTv,
          onSelectVideo: _openVideo,
          autoStartVoice: true,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channelName = (_data?.channelName.isNotEmpty == true)
        ? _data!.channelName
        : (widget.initialChannelName.isNotEmpty ? widget.initialChannelName : widget.channelId);

    return TvLongPressActionScope(
      onLongPress: widget.isTv ? _openVoiceSearch : null,
      child: Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F0F),
        surfaceTintColor: Colors.transparent,
        title: Text(
          channelName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _loadVideos(refresh: true),
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      body: Column(
        children: [
          _buildChannelHeader(channelName),
          const Divider(height: 1, color: Colors.white12),
          Expanded(child: _buildBody()),
        ],
      ),
      ),
    );
  }

  Widget _buildChannelHeader(String channelName) {
    final avatarUrl = _data?.avatarUrl ?? '';
    final videoCount = _data?.videos.length;
    final subtitle = videoCount != null ? 'Videos • Latest ($videoCount)' : 'Videos • Latest';

    return Container(
      key: const Key('channel_header'),
      padding: EdgeInsets.symmetric(
        horizontal: widget.isTv ? 24 : 16,
        vertical: 14,
      ),
      color: const Color(0xFF141418),
      child: Row(
        children: [
          CircleAvatar(
            radius: 26,
            backgroundColor: const Color(0xFF2B2B33),
            child: ClipOval(
              child: avatarUrl.isNotEmpty
                  ? Image.network(
                      avatarUrl,
                      width: 52,
                      height: 52,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => _avatarFallback(channelName),
                    )
                  : _avatarFallback(channelName),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  channelName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(color: Colors.grey[400], fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _avatarFallback(String channelName) {
    return Center(
      child: Text(
        channelName.isNotEmpty ? channelName[0].toUpperCase() : 'C',
        style: const TextStyle(
          color: Colors.white,
          fontSize: 20,
          fontWeight: FontWeight.bold,
        ),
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
            constraints: const BoxConstraints(maxWidth: 460),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.error_outline, color: Color(0xFFFF5252), size: 44),
                const SizedBox(height: 12),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey[300], fontSize: 13),
                ),
                const SizedBox(height: 16),
                ElevatedButton.icon(
                  onPressed: () => _loadVideos(refresh: true),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFFFF0033),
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
          'No videos found for this channel.',
          style: TextStyle(color: Colors.grey[400], fontSize: 15),
        ),
      );
    }

    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          return GridView.builder(
            key: const Key('channel_tv_grid'),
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
                onTap: () => _openVideo(video),
                child: VideoThumbnailCard(video: video, compact: false, showChannelRow: false),
              );
            },
          );
        }

        return RefreshIndicator(
          color: const Color(0xFFFF0033),
          onRefresh: () => _loadVideos(refresh: true),
          child: ListView.builder(
            key: const Key('channel_video_list'),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
              return InkWell(
                onTap: () => _openVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    showChannelRow: false,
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
