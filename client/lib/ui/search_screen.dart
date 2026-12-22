import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import 'tv_focusable.dart';
import 'video_thumbnail_card.dart';

/// Full-screen YouTube-style search page with an auto-focused top search field
/// and scrollable search results for both Phone and TV.
class SearchScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const SearchScreen({
    super.key,
    required this.proxyClient,
    required this.isTv,
    required this.onSelectVideo,
  });

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  int _searchGeneration = 0;
  String _activeQuery = '';
  List<RecommendedVideo> _videos = const [];
  bool _loading = false;
  bool _hasSearched = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _clearQuery() {
    _controller.clear();
    _focusNode.requestFocus();
  }

  Future<void> _runSearch({bool refresh = false}) async {
    final rawText = _controller.text.trim();
    final query = (refresh && rawText.isEmpty) ? _activeQuery : rawText;
    if (query.isEmpty) return;

    _focusNode.unfocus();
    final gen = ++_searchGeneration;
    final isSameQueryRefresh = refresh && query == _activeQuery;

    setState(() {
      _activeQuery = query;
      _hasSearched = true;
      _loading = true;
      _error = null;
      if (!isSameQueryRefresh) {
        _videos = const [];
      }
    });

    try {
      final results = await widget.proxyClient.searchVideos(query, refresh: refresh);
      if (!mounted || gen != _searchGeneration) return;
      if (refresh) {
        widget.proxyClient.watchProgress.reconcileWithServer(results);
      }
      setState(() {
        _videos = results;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || gen != _searchGeneration) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
      if (_videos.isNotEmpty) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Search failed: $e'),
              backgroundColor: const Color(0xFF8B1D1D),
              action: SnackBarAction(
                label: 'Retry',
                textColor: Colors.white,
                onPressed: () => _runSearch(refresh: true),
              ),
            ),
          );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0F0F0F),
      appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F0F),
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: TextField(
            key: const Key('search_query_field'),
            controller: _controller,
            focusNode: _focusNode,
            autofocus: true,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => _runSearch(),
            style: const TextStyle(color: Colors.white, fontSize: 16),
            cursorColor: const Color(0xFFFF0033),
            decoration: InputDecoration(
              hintText: 'Search YouTube...',
              hintStyle: TextStyle(color: Colors.grey[500]),
              filled: true,
              fillColor: const Color(0xFF222228),
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(24),
                borderSide: BorderSide.none,
              ),
              suffixIcon: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (_, value, _) {
                  if (value.text.isEmpty) return const SizedBox.shrink();
                  return IconButton(
                    key: const Key('search_clear_button'),
                    tooltip: 'Clear',
                    onPressed: _clearQuery,
                    icon: const Icon(Icons.close, color: Colors.white70, size: 20),
                  );
                },
              ),
            ),
          ),
        ),
        actions: [
          IconButton(
            key: const Key('search_submit_button'),
            tooltip: 'Search',
            onPressed: _runSearch,
            icon: const Icon(Icons.search, color: Colors.white),
          ),
        ],
      ),
      body: _buildBody(),
    );
  }

  Widget _buildBody() {
    if (!_hasSearched && !_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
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
                  key: const Key('search_retry_button'),
                  autofocus: widget.isTv,
                  onPressed: () => _runSearch(refresh: true),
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

    if (_videos.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'No videos found for "$_activeQuery".',
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.grey[400], fontSize: 15),
          ),
        ),
      );
    }

    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          return GridView.builder(
            key: const Key('search_tv_grid'),
            padding: const EdgeInsets.all(24),
            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 20,
              crossAxisSpacing: 20,
              childAspectRatio: 16 / 14,
            ),
            itemCount: _videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(_videos[index]);
              return TvFocusable(
                autoFocus: index == 0,
                scaleFactor: 1.03,
                normalBackgroundColor: const Color(0xFF181818),
                focusedBackgroundColor: const Color(0xFF22222A),
                focusedBorderColor: Colors.white,
                onTap: () => widget.onSelectVideo(video),
                child: VideoThumbnailCard(video: video, compact: false, showChannelRow: true),
              );
            },
          );
        }

        return RefreshIndicator(
          color: const Color(0xFFFF0033),
          onRefresh: () => _runSearch(refresh: true),
          child: ListView.builder(
            key: const Key('search_video_list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: _videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(_videos[index]);
              return InkWell(
                onTap: () => widget.onSelectVideo(video),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: VideoThumbnailCard(
                    video: video,
                    compact: true,
                    showChannelRow: true,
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
