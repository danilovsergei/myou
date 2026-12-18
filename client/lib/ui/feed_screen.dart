import 'package:flutter/material.dart';
import '../models/video_models.dart';
import '../services/proxy_client.dart';
import 'server_settings_dialog.dart';
import 'tv_focusable.dart';

class FeedScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const FeedScreen({
    super.key,
    required this.proxyClient,
    required this.isTv,
    required this.onSelectVideo,
  });

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> {
  List<RecommendedVideo> _videos = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadRecommendations();
  }

  Future<void> _loadRecommendations({bool refresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await widget.proxyClient.fetchRecommendations(refresh: refresh);
      if (!mounted) return;
      setState(() {
        _videos = items;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      final message = e.toString();
      setState(() {
        _error = message;
        _loading = false;
      });
      if (_videos.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Refresh failed: $message'),
              action: SnackBarAction(
                label: 'Retry',
                onPressed: () => _loadRecommendations(refresh: true),
              ),
            ),
          );
      }
    }
  }

  Future<void> _openServerSettings() async {
    final saved = await ServerSettingsDialog.show(context, widget.proxyClient);
    if (saved == true && mounted) {
      await _loadRecommendations(refresh: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F0F),
        surfaceTintColor: Colors.transparent,
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: const Color(0xFFFF0033),
                borderRadius: BorderRadius.circular(6),
              ),
              child: const Icon(Icons.play_arrow, color: Colors.white, size: 18),
            ),
            const SizedBox(width: 10),
            const Text(
              'Myou',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 20),
            ),
          ],
        ),
        actions: [
          AnimatedBuilder(
            animation: widget.proxyClient,
            builder: (context, _) {
              final connected = widget.proxyClient.isConnected;
              return TextButton.icon(
                onPressed: _openServerSettings,
                icon: Icon(
                  Icons.circle,
                  size: 10,
                  color: connected ? const Color(0xFF00E676) : const Color(0xFFFFAB40),
                ),
                label: Text(
                  Uri.tryParse(widget.proxyClient.baseUrl)?.host ?? 'Server',
                  style: TextStyle(color: Colors.grey[300], fontSize: 12),
                ),
              );
            },
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _loadRecommendations(refresh: true),
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (_loading && _videos.isEmpty) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFFFF0033)),
      );
    }

    if (_error != null && _videos.isEmpty) {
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
                  'Unable to load recommendations',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
                ),
                const SizedBox(height: 8),
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey[400], fontSize: 13),
                ),
                const SizedBox(height: 20),
                Wrap(
                  spacing: 12,
                  runSpacing: 12,
                  alignment: WrapAlignment.center,
                  children: [
                    ElevatedButton.icon(
                      onPressed: () => _loadRecommendations(refresh: true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFFFF0033),
                        foregroundColor: Colors.white,
                      ),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _openServerSettings,
                      icon: const Icon(Icons.settings),
                      label: const Text('Server Settings'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    if (_videos.isEmpty) {
      return Center(
        child: Text(
          'No recommended videos found.',
          style: TextStyle(color: Colors.grey[400], fontSize: 15),
        ),
      );
    }

    if (widget.isTv) {
      return GridView.builder(
        key: const Key('tv_feed_grid'),
        padding: const EdgeInsets.all(24),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 20,
          crossAxisSpacing: 20,
          childAspectRatio: 16 / 12.5,
        ),
        itemCount: _videos.length,
        itemBuilder: (context, index) {
          final video = _videos[index];
          return TvFocusable(
            autoFocus: index == 0,
            scaleFactor: 1.03,
            normalBackgroundColor: const Color(0xFF181818),
            focusedBackgroundColor: const Color(0xFF22222A),
            focusedBorderColor: Colors.white,
            onTap: () => widget.onSelectVideo(video),
            child: _VideoCardContent(video: video, compact: false),
          );
        },
      );
    }

    return RefreshIndicator(
      color: const Color(0xFFFF0033),
      onRefresh: () => _loadRecommendations(refresh: true),
      child: ListView.builder(
        key: const Key('phone_feed_list'),
        padding: const EdgeInsets.only(bottom: 24),
        itemCount: _videos.length,
        itemBuilder: (context, index) {
          final video = _videos[index];
          return InkWell(
            onTap: () => widget.onSelectVideo(video),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: _VideoCardContent(video: video, compact: true),
            ),
          );
        },
      ),
    );
  }
}

class _VideoCardContent extends StatelessWidget {
  final RecommendedVideo video;
  final bool compact;

  const _VideoCardContent({required this.video, required this.compact});

  @override
  Widget build(BuildContext context) {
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
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(compact ? 12 : 10, 10, compact ? 12 : 10, compact ? 0 : 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                radius: 17,
                backgroundColor: const Color(0xFF2B2B33),
                child: Text(
                  video.channel.isNotEmpty ? video.channel[0].toUpperCase() : 'Y',
                  style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      video.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: compact ? 15 : 14,
                        fontWeight: FontWeight.w600,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      video.channel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.grey[400],
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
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
