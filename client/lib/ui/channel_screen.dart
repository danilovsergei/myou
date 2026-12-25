import 'dart:async';
import 'package:flutter/material.dart';

import 'package:myou_protocol/myou_protocol.dart';
import '../player/player_screen.dart';
import '../services/app_settings_service.dart';
import '../services/log_service.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
import 'media_collection_widgets.dart';
import 'search_screen.dart';
import 'tv_focusable.dart';

/// Displays an author's channel header and newest-to-oldest uploads (YouTube Videos tab style).
class ChannelScreen extends StatefulWidget {
  final String channelId;
  final String initialChannelName;
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final bool isTv;
  final ValueChanged<RecommendedVideo>? onSelectVideo;

  const ChannelScreen({
    super.key,
    required this.channelId,
    required this.initialChannelName,
    required this.proxyClient,
    this.settingsService,
    required this.isTv,
    this.onSelectVideo,
  });

  @override
  State<ChannelScreen> createState() => _ChannelScreenState();
}

class _ChannelScreenState extends State<ChannelScreen> {
  ChannelVideosData? _data;
  bool _loading = true;
  String? _error;

  ChannelSubscriptionInfo? _subscriptionInfo;
  String _subscriptionChannelId = '';
  bool _subscriptionUpdating = false;
  int _subscriptionFetchSeq = 0;
  int _subscriptionMutationSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadVideos();
    final initialId = widget.channelId.trim();
    if (kUcChannelIdRegex.hasMatch(initialId)) {
      _loadSubscriptionStatus(initialId);
    }
  }

  Future<void> _loadSubscriptionStatus(String channelId, {bool refresh = false}) async {
    final trimmed = channelId.trim();
    if (!kUcChannelIdRegex.hasMatch(trimmed) || _subscriptionUpdating) return;
    _subscriptionChannelId = trimmed;
    final seq = ++_subscriptionFetchSeq;
    final mutationSeq = _subscriptionMutationSeq;
    try {
      final info = await widget.proxyClient.fetchChannelSubscriptionStatus(
        trimmed,
        refresh: refresh,
      );
      if (!mounted ||
          seq != _subscriptionFetchSeq ||
          mutationSeq != _subscriptionMutationSeq ||
          _subscriptionUpdating) {
        return;
      }
      setState(() {
        _subscriptionInfo = info;
      });
    } catch (e) {
      // Leave previous subscription state unchanged on failed lookups so channel browsing works.
      LogService.instance.log('[CHANNEL] fetchChannelSubscriptionStatus($trimmed) failed: $e');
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
                  style: TvFocusableStyle(
                    borderRadius: BorderRadius.circular(20),
                    normalBackgroundColor: AppColors.surfaceHover,
                    focusedBackgroundColor: AppColors.surfaceHover,
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  ),
                  onTap: () => Navigator.of(dialogContext).pop(false),
                  child: const Text(
                    'Cancel',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                TvFocusable(
                  key: const Key('unsubscribe_confirm_button'),
                  style: TvFocusableStyle(
                    borderRadius: BorderRadius.circular(20),
                    normalBackgroundColor: AppColors.brandRed,
                    focusedBackgroundColor: AppColors.brandRed,
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 8),
                  ),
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
                    style: TextStyle(color: AppColors.errorRed, fontWeight: FontWeight.w700),
                  ),
                ),
              ];
        return AlertDialog(
          backgroundColor: AppColors.surfaceBg,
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
    _subscriptionMutationSeq++;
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

  int _loadSeq = 0;

  Future<void> _loadVideos({bool refresh = false}) async {
    final seq = ++_loadSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final fetched = await widget.proxyClient.fetchChannelVideos(
        widget.channelId,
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
      final canonicalId = fetched.channelId.trim();
      if (kUcChannelIdRegex.hasMatch(canonicalId) &&
          (_subscriptionChannelId != canonicalId || refresh)) {
        unawaited(_loadSubscriptionStatus(canonicalId, refresh: refresh));
      }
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
          settingsService: widget.settingsService,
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
            AppBarRefreshButton(
              isTv: widget.isTv,
              buttonKey: const Key('channel_refresh_button'),
              enabled: !_loading,
              onPressed: () => _loadVideos(refresh: true),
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
      padding: EdgeInsets.symmetric(horizontal: widget.isTv ? 24 : 16, vertical: 14),
      color: AppColors.scaffoldBg,
      child: Row(
        children: [
          ChannelAvatar(imageUrl: avatarUrl, name: channelName, size: 52),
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
                Text(subtitle, style: TextStyle(color: Colors.grey[400], fontSize: 13)),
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
    final bgColor = isSubscribed ? AppColors.surfaceElevated : Colors.white;
    final fgColor = isSubscribed ? Colors.white : AppColors.scaffoldBg;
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
            style: TextStyle(color: fgColor, fontSize: 13, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );

    if (widget.isTv) {
      return TvFocusable(
        key: const Key('channel_subscribe_button'),
        allowFocusWhenDisabled: _subscriptionUpdating,
        style: TvFocusableStyle(
          borderRadius: BorderRadius.circular(20),
          normalBackgroundColor: bgColor,
          normalBorderColor: isSubscribed ? Colors.white24 : Colors.transparent,
          focusedBackgroundColor: isSubscribed ? AppColors.surfaceHover : Colors.white70,
          focusedBorderColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        ),
        onTap: _subscriptionUpdating ? null : () => _onSubscribePressed(channelName),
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
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
            child: Center(widthFactor: 1.0, child: content),
          ),
        ),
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
        error: _error!,
        retryKey: const Key('channel_retry_button'),
        onRetry: () => _loadVideos(refresh: true),
      );
    }

    if (videos.isEmpty) {
      return RefreshableEmptyView(
        message: 'No videos found for this channel.',
        isTv: widget.isTv,
        onRefresh: () => _loadVideos(refresh: true),
      );
    }

    return VideoCollectionBody(
      isTv: widget.isTv,
      videos: videos,
      watchProgress: widget.proxyClient.watchProgress,
      onSelectVideo: _openVideo,
      onRefresh: () => _loadVideos(refresh: true),
      gridKey: const Key('channel_tv_grid'),
      listKey: const Key('channel_video_list'),
      showChannelRow: false,
    );
  }
}
