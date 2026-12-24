import 'package:flutter/material.dart';

import '../models/video_models.dart';
import '../player/player_backend.dart';
import '../player/player_screen.dart';
import '../services/app_settings_service.dart';
import '../services/media_service_bridge.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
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
  static final RegExp _ucChannelIdRegex = RegExp(r'^UC[A-Za-z0-9_-]{2,62}$');

  ChannelVideosData? _data;
  bool _loading = true;
  String? _error;

  ChannelSubscriptionInfo? _subscriptionInfo;
  String _subscriptionChannelId = '';
  bool _subscriptionUpdating = false;
  int _subscriptionFetchSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadVideos();
    final initialId = widget.channelId.trim();
    if (_ucChannelIdRegex.hasMatch(initialId)) {
      _loadSubscriptionStatus(initialId);
    }
  }

  Future<void> _loadSubscriptionStatus(String channelId, {bool refresh = false}) async {
    final trimmed = channelId.trim();
    if (!_ucChannelIdRegex.hasMatch(trimmed)) return;
    _subscriptionChannelId = trimmed;
    final seq = ++_subscriptionFetchSeq;
    try {
      final info = await widget.proxyClient.fetchChannelSubscriptionStatus(
        trimmed,
        refresh: refresh,
      );
      if (!mounted || seq != _subscriptionFetchSeq || _subscriptionUpdating) {
        return;
      }
      setState(() {
        _subscriptionInfo = info;
      });
    } catch (_) {
      // Leave previous subscription state unchanged on failed lookups so channel browsing works.
    }
  }

  Future<bool> _confirmUnsubscribe(String channelName) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final message = 'You will no longer see new uploads from $channelName in Subscriptions.';
        final actions = widget.isTv
            ? [
                TvFocusable(
                  key: const Key('unsubscribe_cancel_button'),
                  autoFocus: true,
                  borderRadius: BorderRadius.circular(20),
                  normalBackgroundColor: const Color(0xFF282834),
                  focusedBackgroundColor: const Color(0xFF3A3A48),
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  onTap: () => Navigator.of(dialogContext).pop(false),
                  child: const Text(
                    'Cancel',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                TvFocusable(
                  key: const Key('unsubscribe_confirm_button'),
                  borderRadius: BorderRadius.circular(20),
                  normalBackgroundColor: const Color(0xFFFF0033),
                  focusedBackgroundColor: const Color(0xFFFF1A47),
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  onTap: () => Navigator.of(dialogContext).pop(true),
                  child: const Text(
                    'Unsubscribe',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
              ]
            : [
                TextButton(
                  key: const Key('unsubscribe_cancel_button'),
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Cancel', style: TextStyle(color: Colors.white70)),
                ),
                TextButton(
                  key: const Key('unsubscribe_confirm_button'),
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text(
                    'Unsubscribe',
                    style: TextStyle(color: Color(0xFFFF5252), fontWeight: FontWeight.w700),
                  ),
                ),
              ];
        return AlertDialog(
          backgroundColor: const Color(0xFF1A1A22),
          title: Text(
            'Unsubscribe from $channelName?',
            style: const TextStyle(color: Colors.white),
          ),
          content: Text(message, style: TextStyle(color: Colors.grey[300])),
          actions: actions,
        );
      },
    );
    return result == true;
  }

  Future<void> _onSubscribePressed(String channelName) async {
    var current = _subscriptionInfo;
    if (current == null ||
        !current.authenticated ||
        _subscriptionUpdating ||
        _subscriptionChannelId.isEmpty) {
      return;
    }

    final targetSubscribed = !current.subscribed;
    if (!targetSubscribed) {
      final confirmed = await _confirmUnsubscribe(channelName);
      if (!mounted || !confirmed || _subscriptionUpdating) return;
      current = _subscriptionInfo;
      if (current == null || !current.authenticated || !current.subscribed) {
        return;
      }
    }

    final previous = current;
    _subscriptionFetchSeq++;
    setState(() {
      _subscriptionUpdating = true;
      _subscriptionInfo = previous.copyWith(subscribed: targetSubscribed);
    });

    final resolvedName = _data?.channelName.isNotEmpty == true
        ? _data!.channelName
        : widget.initialChannelName.trim();
    try {
      await widget.proxyClient.setChannelSubscription(
        channelId: _subscriptionChannelId,
        subscribed: targetSubscribed,
        channelName: resolvedName,
        avatarUrl: _data?.avatarUrl ?? '',
      );
      if (!mounted) return;
      setState(() => _subscriptionUpdating = false);
      final feedback = targetSubscribed
          ? 'Subscribed to $channelName'
          : 'Unsubscribed from $channelName';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(feedback)));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _subscriptionUpdating = false;
        _subscriptionInfo = previous;
      });
      final actionLabel = targetSubscribed ? 'subscribe' : 'unsubscribe';
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Failed to $actionLabel: $e')));
    }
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
      final canonicalId = fetched.channelId.trim();
      if (_ucChannelIdRegex.hasMatch(canonicalId) &&
          (_subscriptionChannelId != canonicalId || refresh)) {
        _loadSubscriptionStatus(canonicalId, refresh: refresh);
      }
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
      backgroundColor: AppColors.scaffoldBg,
      appBar: AppBar(
        backgroundColor: AppColors.scaffoldBg,
        surfaceTintColor: Colors.transparent,
        title: Text(
          channelName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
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
                    key: const Key('channel_refresh_button'),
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
          if (_subscriptionInfo?.authenticated == true) ...[
            const SizedBox(width: 12),
            _buildSubscribeButton(channelName),
          ],
        ],
      ),
    );
  }

  Widget _buildSubscribeButton(String channelName) {
    final isSubscribed = _subscriptionInfo?.subscribed == true;
    final bgColor = isSubscribed ? const Color(0xFF27272F) : Colors.white;
    final fgColor = isSubscribed ? Colors.white : const Color(0xFF0F0F0F);
    final label = isSubscribed ? 'Subscribed' : 'Subscribe';
    final content = Opacity(
      opacity: _subscriptionUpdating ? 0.65 : 1.0,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSubscribed) ...[
            Icon(Icons.check_rounded, color: fgColor, size: 17),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            style: TextStyle(
              color: fgColor,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );

    if (widget.isTv) {
      return TvFocusable(
        key: const Key('channel_subscribe_button'),
        borderRadius: BorderRadius.circular(20),
        normalBackgroundColor: bgColor,
        normalBorderColor: isSubscribed ? Colors.white24 : Colors.transparent,
        focusedBackgroundColor: isSubscribed ? const Color(0xFF3A3A46) : const Color(0xFFEAEAEA),
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        onTap: () => _onSubscribePressed(channelName),
        child: content,
      );
    }

    return Material(
      color: bgColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: isSubscribed ? Colors.white24 : Colors.transparent),
      ),
      child: InkWell(
        key: const Key('channel_subscribe_button'),
        borderRadius: BorderRadius.circular(20),
        onTap: _subscriptionUpdating ? null : () => _onSubscribePressed(channelName),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            child: Center(widthFactor: 1.0, child: content),
          ),
        ),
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
                if (widget.isTv)
                  TvFocusable(
                    key: const Key('channel_retry_button'),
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
