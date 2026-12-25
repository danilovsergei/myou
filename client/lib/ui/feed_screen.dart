import 'dart:async';

import 'package:flutter/material.dart';
import 'package:myou_protocol/myou_protocol.dart';
import '../services/app_settings_service.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
import 'channel_screen.dart';
import 'diagnostics_screen.dart';
import 'feed_channels_tab.dart';
import 'feed_chrome_widgets.dart';
import 'feed_controller.dart';
import 'feed_playlists_tab.dart';
import 'media_collection_widgets.dart';
import 'myou_app_icon.dart';
import 'playlist_videos_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'tv_focusable.dart';
import 'update_screen.dart';
import 'video_thumbnail_card.dart';

export 'feed_chrome_widgets.dart' show FeedTab;

class FeedScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final AppSettingsService? settingsService;
  final AppUpdateService? updateService;
  final bool isTv;
  final ValueChanged<RecommendedVideo> onSelectVideo;

  const FeedScreen({
    super.key,
    required this.proxyClient,
    this.settingsService,
    this.updateService,
    required this.isTv,
    required this.onSelectVideo,
  });

  @override
  State<FeedScreen> createState() => _FeedScreenState();
}

class _FeedScreenState extends State<FeedScreen> with WidgetsBindingObserver {
  late final AppSettingsService _settingsService;
  late final bool _ownsSettingsService;
  late final AppUpdateService _updateService;
  late final FeedController _controller;
  late String _observedBaseUrl;
  bool _resetSinceSettingsOpened = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _observedBaseUrl = widget.proxyClient.baseUrl;
    widget.proxyClient.addListener(_onProxyChanged);
    _ownsSettingsService = widget.settingsService == null;
    _settingsService = widget.settingsService ?? AppSettingsService();
    if (_ownsSettingsService) {
      unawaited(_settingsService.load());
    }
    _updateService = widget.updateService ?? AppUpdateService();
    _controller = FeedController(
      proxyClient: widget.proxyClient,
      updateService: _updateService,
      onActionError: _showActionError,
      onShowMessage: _showMessage,
      onRefreshFailed: _showRefreshFailed,
    )..start();
  }

  void _onProxyChanged() {
    if (!mounted) return;
    final nextUrl = widget.proxyClient.baseUrl;
    if (nextUrl != _observedBaseUrl) {
      _observedBaseUrl = nextUrl;
      _resetSinceSettingsOpened = true;
      unawaited(_controller.resetForServerChange());
    }
  }

  @override
  void dispose() {
    widget.proxyClient.removeListener(_onProxyChanged);
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    if (_ownsSettingsService) {
      _settingsService.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _controller.handleAppResumed();
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _showActionError(String action, Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('Failed to $action: $error')));
  }

  void _showRefreshFailed(FeedTab tab, String message) {
    if (!mounted) return;
    showRefreshFailedSnackBar(
      context,
      message,
      onRetry: () => _controller.loadTab(tab, refresh: true),
    );
  }

  FeedTabMeta _metaFor(FeedTab tab) => kFeedTabs.firstWhere((m) => m.tab == tab);

  Future<void> _openSettings() async {
    _resetSinceSettingsOpened = false;
    final serverChanged = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SettingsScreen(
          proxyClient: widget.proxyClient,
          settingsService: _settingsService,
          isTv: widget.isTv,
        ),
      ),
    );
    if (serverChanged == true && mounted && !_resetSinceSettingsOpened) {
      _observedBaseUrl = widget.proxyClient.baseUrl;
      await _controller.resetForServerChange();
    }
  }

  void _openDiagnostics() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) =>
            DiagnosticsScreen(proxyBaseUrl: widget.proxyClient.baseUrl, isTv: widget.isTv),
      ),
    );
  }

  void _openSearch({bool autoStartVoice = false}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          proxyClient: widget.proxyClient,
          settingsService: _settingsService,
          isTv: widget.isTv,
          onSelectVideo: widget.onSelectVideo,
          autoStartVoice: autoStartVoice,
        ),
      ),
    );
  }

  void _openVoiceSearch() {
    if (ModalRoute.of(context)?.isCurrent != true) return;
    _openSearch(autoStartVoice: true);
  }

  Future<void> _openChannel(WatchedChannelSummary channel) async {
    if (channel.channelId.isEmpty) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChannelScreen(
          channelId: channel.channelId,
          initialChannelName: channel.name,
          proxyClient: widget.proxyClient,
          settingsService: _settingsService,
          isTv: widget.isTv,
          onSelectVideo: widget.onSelectVideo,
        ),
      ),
    );
    if (mounted) {
      unawaited(_controller.loadTab(FeedTab.channels, refresh: false, silent: true));
    }
  }

  void _openPlaylist(PlaylistSummary playlist) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlaylistVideosScreen(
          playlist: playlist,
          proxyClient: widget.proxyClient,
          settingsService: _settingsService,
          isTv: widget.isTv,
          onSelectVideo: widget.onSelectVideo,
        ),
      ),
    );
  }

  Future<void> _openUpdatesPage() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => UpdateScreen(
          proxyClient: widget.proxyClient,
          updateService: _updateService,
          initialUpdateInfo: _controller.updateInfo,
          isTv: widget.isTv,
        ),
      ),
    );
    if (mounted) {
      unawaited(_controller.checkForUpdatesSilent());
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final activeTab = _controller.activeTab;
        final isLoading = _controller.isLoading(activeTab);
        final updateInfo = _controller.updateInfo;
        final content = Column(
          children: [
            if (updateInfo?.hasUpdate == true)
              FeedUpdateBanner(isTv: widget.isTv, updateInfo: updateInfo!, onTap: _openUpdatesPage),
            Expanded(child: _buildActiveTabBody(activeTab)),
          ],
        );

        return TvLongPressActionScope(
          onLongPress: widget.isTv ? _openVoiceSearch : null,
          child: Scaffold(
            backgroundColor: AppColors.scaffoldBg,
            appBar: AppBar(
              backgroundColor: AppColors.scaffoldBg,
              surfaceTintColor: Colors.transparent,
              titleSpacing: 12,
              title: const Row(
                children: [
                  MyouAppIcon(key: Key('feed_app_icon'), size: 30),
                  SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      'Myou',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 20,
                      ),
                    ),
                  ),
                ],
              ),
              actions: [
                FeedActionIconButton(
                  isTv: widget.isTv,
                  buttonKey: const Key('feed_search_button'),
                  tooltip: 'Search',
                  onPressed: _openSearch,
                  icon: const Icon(Icons.search, color: Colors.white),
                ),
                FeedActionIconButton(
                  isTv: widget.isTv,
                  buttonKey: const Key('feed_logs_button'),
                  tooltip: 'Diagnostics & Logs',
                  onPressed: _openDiagnostics,
                  icon: const Icon(Icons.bug_report_outlined, color: Colors.white),
                ),
                FeedActionIconButton(
                  isTv: widget.isTv,
                  buttonKey: const Key('feed_updates_button'),
                  tooltip: 'Updates',
                  onPressed: _openUpdatesPage,
                  icon: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      const Icon(Icons.system_update_outlined, color: Colors.white),
                      if (updateInfo?.hasUpdate == true)
                        const Positioned(
                          right: -2,
                          top: -2,
                          child: CircleAvatar(radius: 4.5, backgroundColor: AppColors.accentSky),
                        ),
                    ],
                  ),
                ),
                FeedActionIconButton(
                  isTv: widget.isTv,
                  buttonKey: const Key('feed_settings_button'),
                  tooltip: 'Settings',
                  onPressed: _openSettings,
                  icon: const Icon(Icons.settings_outlined, color: Colors.white),
                ),
                FeedActionIconButton(
                  isTv: widget.isTv,
                  buttonKey: const Key('feed_refresh_button'),
                  tooltip: 'Refresh',
                  onPressed: isLoading ? null : () => _controller.loadTab(activeTab, refresh: true),
                  icon: const Icon(Icons.refresh, color: Colors.white),
                ),
              ],
            ),
            body: widget.isTv
                ? Row(
                    children: [
                      FeedTvNavRail(activeTab: activeTab, onSelectTab: _controller.selectTab),
                      Expanded(child: content),
                    ],
                  )
                : content,
            bottomNavigationBar: widget.isTv
                ? null
                : FeedPhoneBottomBar(activeTab: activeTab, onSelectTab: _controller.selectTab),
          ),
        );
      },
    );
  }

  Widget _buildActiveTabBody(FeedTab tab) {
    final meta = _metaFor(tab);
    final loading = _controller.isLoading(tab);
    final error = _controller.errorFor(tab);
    final hasContent = _controller.hasContentFor(tab);

    if (loading && !hasContent) {
      return const Center(child: CircularProgressIndicator(color: AppColors.brandRed));
    }

    if (error != null && !hasContent) {
      return _buildErrorState(tab, meta.errorTitle, error);
    }

    if (!hasContent) {
      return RefreshableEmptyView(
        message: meta.emptyMessage,
        isTv: widget.isTv,
        onRefresh: () => _controller.loadTab(tab, refresh: true),
      );
    }

    if (tab == FeedTab.channels) {
      return FeedChannelsTab(
        isTv: widget.isTv,
        controller: _controller,
        onOpenChannel: _openChannel,
      );
    }
    if (tab == FeedTab.playlists) {
      return FeedPlaylistsTab(
        isTv: widget.isTv,
        playlists: _controller.playlists,
        onRefresh: () => _controller.loadTab(FeedTab.playlists, refresh: true),
        onOpenPlaylist: _openPlaylist,
      );
    }
    return _buildVideosBody(tab, _controller.videosFor(tab));
  }

  Widget _buildErrorState(FeedTab tab, String title, String error) {
    return MediaErrorView(
      isTv: widget.isTv,
      icon: Icons.cloud_off_rounded,
      title: title,
      error: error,
      retryKey: const Key('feed_retry_button'),
      onRetry: () => _controller.loadTab(tab, refresh: true),
      secondaryAction: widget.isTv
          ? TvFocusable(
              key: const Key('feed_error_settings_button'),
              style: TvFocusableStyle(
                normalBackgroundColor: AppColors.surfaceBg,
                normalBorderColor: Colors.white24,
                focusedBackgroundColor: AppColors.surfaceHover,
                focusedBorderColor: Colors.white,
                borderRadius: BorderRadius.circular(24),
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
              ),
              onTap: _openSettings,
              child: const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.settings, color: Colors.white, size: 18),
                  SizedBox(width: 6),
                  Text(
                    'Server Settings',
                    style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                  ),
                ],
              ),
            )
          : OutlinedButton.icon(
              key: const Key('feed_error_settings_button'),
              onPressed: _openSettings,
              icon: const Icon(Icons.settings),
              label: const Text('Server Settings'),
            ),
    );
  }

  Widget _buildTvHomeFeedbackButton({
    required Key actionKey,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      key: actionKey,
      style: TvFocusableStyle(
        borderRadius: BorderRadius.circular(8),
        normalBackgroundColor: AppColors.surfaceElevated,
        normalBorderColor: Colors.white12,
        focusedBackgroundColor: AppColors.surfaceHover,
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      onTap: onTap,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.white70, size: 16),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideosBody(FeedTab tab, List<RecommendedVideo> videos) {
    final isHome = tab == FeedTab.home;
    final gridKey = isHome ? const Key('tv_feed_grid') : Key('tv_${tab.name}_grid');
    final listKey = isHome ? const Key('phone_feed_list') : Key('phone_${tab.name}_list');
    final hasHomeFeedback =
        isHome && videos.any((v) => v.canMarkNotInterested || v.canDontRecommendChannel);

    if (widget.isTv && hasHomeFeedback && _controller.homeManageMode) {
      return ListenableBuilder(
        listenable: widget.proxyClient.watchProgress,
        builder: (context, _) {
          final grid = GridView.custom(
            key: gridKey,
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 3,
              mainAxisSpacing: 20,
              crossAxisSpacing: 20,
              childAspectRatio: tvScaledAspectRatio(context, 16 / 19.5),
            ),
            childrenDelegate: SliverChildBuilderDelegate(
              (context, index) {
                final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
                return Container(
                  key: ValueKey('tv_home_card_${video.id}'),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white12),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      VideoThumbnailCard(video: video, compact: false),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (video.canMarkNotInterested)
                              _buildTvHomeFeedbackButton(
                                actionKey: Key('tv_home_not_interested_${video.id}'),
                                icon: Icons.not_interested_rounded,
                                label: 'Not interested',
                                onTap: () => _controller.submitHomeVideoFeedback(
                                  video,
                                  VideoFeedbackAction.notInterested,
                                ),
                              ),
                            if (video.canMarkNotInterested && video.canDontRecommendChannel)
                              const SizedBox(height: 6),
                            if (video.canDontRecommendChannel)
                              _buildTvHomeFeedbackButton(
                                actionKey: Key('tv_home_dont_recommend_${video.id}'),
                                icon: Icons.remove_circle_outline_rounded,
                                label: "Don't recommend channel",
                                onTap: () => _controller.submitHomeVideoFeedback(
                                  video,
                                  VideoFeedbackAction.dontRecommendChannel,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                );
              },
              childCount: videos.length,
              findChildIndexCallback: (key) {
                for (var i = 0; i < videos.length; i++) {
                  if (ValueKey('tv_home_card_${videos[i].id}') == key) return i;
                }
                return null;
              },
            ),
          );
          return Column(
            children: [
              FeedTvManageToggle(
                toggleKey: const Key('tv_home_manage_toggle'),
                manageMode: true,
                onToggle: () => _controller.setHomeManageMode(false),
              ),
              Expanded(child: grid),
            ],
          );
        },
      );
    }

    final body = VideoCollectionBody(
      isTv: widget.isTv,
      videos: videos,
      watchProgress: widget.proxyClient.watchProgress,
      onSelectVideo: widget.onSelectVideo,
      onRefresh: () => _controller.loadTab(tab, refresh: true),
      gridKey: gridKey,
      listKey: listKey,
      gridPadding: hasHomeFeedback ? const EdgeInsets.fromLTRB(24, 12, 24, 24) : null,
      autoFocusFirst: true,
      onVideoFeedback: isHome ? _controller.submitHomeVideoFeedback : null,
    );

    if (!widget.isTv || !hasHomeFeedback) return body;
    return Column(
      children: [
        FeedTvManageToggle(
          toggleKey: const Key('tv_home_manage_toggle'),
          manageMode: false,
          onToggle: () => _controller.setHomeManageMode(true),
        ),
        Expanded(child: body),
      ],
    );
  }
}
