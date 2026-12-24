import 'dart:async';

import 'package:flutter/material.dart';
import '../models/video_models.dart';
import '../services/app_settings_service.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import 'app_theme.dart';
import 'channel_screen.dart';
import 'diagnostics_screen.dart';
import 'feed_channels_tab.dart';
import 'feed_chrome_widgets.dart';
import 'feed_playlists_tab.dart';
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
  late final AppUpdateService _updateService;
  FeedTab _activeTab = FeedTab.home;
  final Map<FeedTab, List<RecommendedVideo>> _videoTabs = {};
  List<WatchedChannelSummary> _channels = const [];
  bool _homeManageMode = false;
  List<RecommendedVideo> _homeBaseVideos = const [];
  final List<({int id, RecommendedVideo video, VideoFeedbackAction action})> _activeHomeFeedback =
      [];
  int _homeFeedbackMutationSeq = 0;
  bool _channelsManageMode = false;
  int _channelMutationSeq = 0;
  Future<void> _channelsOrderQueue = Future<void>.value();
  List<PlaylistSummary> _playlists = const [];
  final Set<FeedTab> _loadedTabs = {};
  final Set<FeedTab> _loadingTabs = {};
  final Map<FeedTab, String> _tabErrors = {};
  final Map<FeedTab, int> _tabRequestId = {};
  int _serverGeneration = 0;
  AppUpdateInfo? _updateInfo;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settingsService = widget.settingsService ?? AppSettingsService();
    if (widget.settingsService == null) {
      _settingsService.load();
    }
    _updateService = widget.updateService ?? AppUpdateService();
    _loadTab(FeedTab.home);
    _checkForUpdatesSilent();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent != true) return;
    if (!_hasContentFor(_activeTab) &&
        _tabErrors.containsKey(_activeTab) &&
        !_loadingTabs.contains(_activeTab)) {
      unawaited(_loadTab(_activeTab, refresh: true));
    }
  }

  Future<void> _checkForUpdatesSilent() async {
    try {
      final info = await _updateService.checkForUpdates(widget.proxyClient.baseUrl);
      if (!mounted) return;
      setState(() => _updateInfo = info);
    } catch (_) {
      if (!mounted) return;
      if (_updateInfo != null) {
        setState(() => _updateInfo = null);
      }
    }
  }

  FeedTabMeta _metaFor(FeedTab tab) => kFeedTabs.firstWhere((m) => m.tab == tab);

  bool _hasContentFor(FeedTab tab) {
    if (tab == FeedTab.channels) return _channels.isNotEmpty;
    if (tab == FeedTab.playlists) return _playlists.isNotEmpty;
    return (_videoTabs[tab] ?? const <RecommendedVideo>[]).isNotEmpty;
  }

  void _selectTab(FeedTab tab) {
    if (_activeTab != tab) {
      setState(() {
        _activeTab = tab;
        if (tab != FeedTab.home) {
          _homeManageMode = false;
        }
        if (tab != FeedTab.channels) {
          _channelsManageMode = false;
        }
      });
    }
    if (!_loadedTabs.contains(tab) && !_loadingTabs.contains(tab)) {
      _loadTab(tab);
    }
  }

  Future<void> _loadTab(FeedTab tab, {bool refresh = false, bool silent = false}) async {
    final requestId = (_tabRequestId[tab] ?? 0) + 1;
    _tabRequestId[tab] = requestId;
    final generation = _serverGeneration;
    bool isStale() =>
        !mounted || _serverGeneration != generation || _tabRequestId[tab] != requestId;

    if (!silent) {
      setState(() {
        _loadingTabs.add(tab);
        _tabErrors.remove(tab);
      });
    }
    try {
      if (tab == FeedTab.channels) {
        final items = await widget.proxyClient.fetchWatchedChannels(refresh: refresh);
        if (isStale()) return;
        setState(() {
          _channels = items;
          _loadedTabs.add(tab);
          _loadingTabs.remove(tab);
        });
      } else if (tab == FeedTab.playlists) {
        final items = await widget.proxyClient.fetchPlaylists(refresh: refresh);
        if (isStale()) return;
        setState(() {
          _playlists = items;
          _loadedTabs.add(tab);
          _loadingTabs.remove(tab);
        });
      } else {
        final List<RecommendedVideo> items;
        if (tab == FeedTab.home) {
          items = await widget.proxyClient.fetchRecommendations(refresh: refresh);
        } else if (tab == FeedTab.subscriptions) {
          items = await widget.proxyClient.fetchSubscriptions(refresh: refresh);
        } else {
          items = await widget.proxyClient.fetchHistory(refresh: refresh);
        }
        if (isStale()) return;
        if (refresh) {
          widget.proxyClient.watchProgress.reconcileWithServer(items);
        }
        setState(() {
          if (tab == FeedTab.home) {
            _homeBaseVideos = items;
            _videoTabs[tab] = _applyHomeFeedbackOverlays(items);
          } else {
            _videoTabs[tab] = items;
          }
          _loadedTabs.add(tab);
          _loadingTabs.remove(tab);
        });
      }
    } catch (e) {
      if (!mounted || isStale()) return;
      if (silent && _hasContentFor(tab)) return;
      final message = e.toString();
      setState(() {
        _tabErrors[tab] = message;
        _loadingTabs.remove(tab);
      });
      if (_hasContentFor(tab) && _activeTab == tab) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('Refresh failed: $message'),
              action: SnackBarAction(
                label: 'Retry',
                onPressed: () => _loadTab(tab, refresh: true),
              ),
            ),
          );
      }
    }
  }

  Future<void> _openSettings() async {
    final serverChanged = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => SettingsScreen(
          proxyClient: widget.proxyClient,
          settingsService: _settingsService,
          isTv: widget.isTv,
        ),
      ),
    );
    if (serverChanged == true && mounted) {
      _serverGeneration++;
      setState(() {
        _updateInfo = null;
        _videoTabs.clear();
        _homeBaseVideos = const [];
        _activeHomeFeedback.clear();
        _homeManageMode = false;
        _channels = const [];
        _channelsManageMode = false;
        _playlists = const [];
        _loadedTabs.clear();
        _loadingTabs.clear();
        _tabErrors.clear();
      });
      await Future.wait([
        _loadTab(_activeTab, refresh: true),
        _checkForUpdatesSilent(),
      ]);
    }
  }

  void _openDiagnostics() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => DiagnosticsScreen(
          proxyBaseUrl: widget.proxyClient.baseUrl,
          isTv: widget.isTv,
        ),
      ),
    );
  }

  void _openSearch({bool autoStartVoice = false}) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
          proxyClient: widget.proxyClient,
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
      unawaited(_loadTab(FeedTab.channels, refresh: false, silent: true));
    }
  }

  void _openPlaylist(PlaylistSummary playlist) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PlaylistVideosScreen(
          playlist: playlist,
          proxyClient: widget.proxyClient,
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
          initialUpdateInfo: _updateInfo,
          isTv: widget.isTv,
        ),
      ),
    );
    if (mounted) {
      _checkForUpdatesSilent();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isLoading = _loadingTabs.contains(_activeTab);
    final content = Column(
      children: [
        if (_updateInfo?.hasUpdate == true)
          FeedUpdateBanner(
            isTv: widget.isTv,
            updateInfo: _updateInfo!,
            onTap: _openUpdatesPage,
          ),
        Expanded(child: _buildActiveTabBody()),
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
                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 20),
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
                if (_updateInfo?.hasUpdate == true)
                  const Positioned(
                    right: -2,
                    top: -2,
                    child: CircleAvatar(
                      radius: 4.5,
                      backgroundColor: AppColors.accentSky,
                    ),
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
            onPressed: isLoading ? null : () => _loadTab(_activeTab, refresh: true),
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      body: widget.isTv
          ? Row(
              children: [
                FeedTvNavRail(activeTab: _activeTab, onSelectTab: _selectTab),
                Expanded(child: content),
              ],
            )
          : content,
      bottomNavigationBar: widget.isTv
          ? null
          : FeedPhoneBottomBar(activeTab: _activeTab, onSelectTab: _selectTab),
      ),
    );
  }

  Widget _buildActiveTabBody() {
    final tab = _activeTab;
    final meta = _metaFor(tab);
    final loading = _loadingTabs.contains(tab);
    final error = _tabErrors[tab];
    final hasContent = _hasContentFor(tab);

    if (loading && !hasContent) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.brandRed),
      );
    }

    if (error != null && !hasContent) {
      return _buildErrorState(tab, meta.errorTitle, error);
    }

    if (!hasContent) {
      return Center(
        child: Text(
          meta.emptyMessage,
          style: TextStyle(color: Colors.grey[400], fontSize: 15),
        ),
      );
    }

    if (tab == FeedTab.channels) {
      return FeedChannelsTab(
        isTv: widget.isTv,
        channels: _channels,
        manageMode: _channelsManageMode,
        onToggleManageMode: () => setState(() => _channelsManageMode = !_channelsManageMode),
        onRefresh: () => _loadTab(FeedTab.channels, refresh: true),
        onOpenChannel: _openChannel,
        onTogglePin: _togglePinChannel,
        onMovePinned: _movePinnedChannel,
        onHideChannel: _hideChannel,
        onConfirmSwipeHide: _confirmSwipeHideChannel,
        onCompleteSwipeHide: _completeSwipeHideChannel,
        onReorderPhoneChannel: _onReorderPhoneChannel,
      );
    }
    if (tab == FeedTab.playlists) {
      return FeedPlaylistsTab(
        isTv: widget.isTv,
        playlists: _playlists,
        onRefresh: () => _loadTab(FeedTab.playlists, refresh: true),
        onOpenPlaylist: _openPlaylist,
      );
    }
    return _buildVideosBody(tab, _videoTabs[tab] ?? const <RecommendedVideo>[]);
  }

  Widget _buildErrorState(FeedTab tab, String title, String error) {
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
                title,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(color: Colors.white),
              ),
              const SizedBox(height: 8),
              Text(
                error,
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey[400], fontSize: 13),
              ),
              const SizedBox(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.center,
                children: widget.isTv
                    ? [
                        TvFocusable(
                          key: const Key('feed_retry_button'),
                          autoFocus: true,
                          normalBackgroundColor: const Color(0xFFFF0033),
                          focusedBackgroundColor: const Color(0xFFFF1A47),
                          focusedBorderColor: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                          onTap: () => _loadTab(tab, refresh: true),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.refresh, color: Colors.white, size: 20),
                              SizedBox(width: 8),
                              Text(
                                'Retry',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                        TvFocusable(
                          key: const Key('feed_error_settings_button'),
                          normalBackgroundColor: const Color(0xFF1A1A22),
                          normalBorderColor: Colors.white24,
                          focusedBackgroundColor: const Color(0xFF282834),
                          focusedBorderColor: Colors.white,
                          borderRadius: BorderRadius.circular(24),
                          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                          onTap: _openSettings,
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.settings, color: Colors.white, size: 20),
                              SizedBox(width: 8),
                              Text(
                                'Server Settings',
                                style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
                              ),
                            ],
                          ),
                        ),
                      ]
                    : [
                        ElevatedButton.icon(
                          key: const Key('feed_retry_button'),
                          onPressed: () => _loadTab(tab, refresh: true),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFFF0033),
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry'),
                        ),
                        OutlinedButton.icon(
                          key: const Key('feed_error_settings_button'),
                          onPressed: _openSettings,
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

  bool _matchesHomeFeedback(
    RecommendedVideo candidate,
    RecommendedVideo target,
    VideoFeedbackAction action,
  ) {
    if (action == VideoFeedbackAction.notInterested) {
      return candidate.id == target.id;
    }
    if (target.channelId.isNotEmpty) {
      return candidate.channelId == target.channelId;
    }
    final lowerChannel = target.channel.trim().toLowerCase();
    if (lowerChannel.isNotEmpty) {
      return candidate.channel.trim().toLowerCase() == lowerChannel;
    }
    return candidate.id == target.id;
  }

  List<RecommendedVideo> _applyHomeFeedbackOverlays(List<RecommendedVideo> base) {
    if (_activeHomeFeedback.isEmpty) return base;
    return base
        .where(
          (candidate) => !_activeHomeFeedback.any(
            (overlay) => _matchesHomeFeedback(candidate, overlay.video, overlay.action),
          ),
        )
        .toList();
  }

  Future<void> _submitHomeVideoFeedback(
    RecommendedVideo video,
    VideoFeedbackAction action,
  ) async {
    final generation = _serverGeneration;
    final mutationId = ++_homeFeedbackMutationSeq;
    _tabRequestId[FeedTab.home] = (_tabRequestId[FeedTab.home] ?? 0) + 1;

    setState(() {
      _loadingTabs.remove(FeedTab.home);
      _activeHomeFeedback.add((id: mutationId, video: video, action: action));
      final updated = _applyHomeFeedbackOverlays(_homeBaseVideos);
      _videoTabs[FeedTab.home] = updated;
      if (!updated.any((v) => v.canMarkNotInterested || v.canDontRecommendChannel)) {
        _homeManageMode = false;
      }
    });

    try {
      await widget.proxyClient.submitVideoFeedback(
        videoId: video.id,
        action: action,
        channelId: video.channelId,
        channel: video.channel,
      );
      if (!mounted || _serverGeneration != generation) return;
      setState(() {
        _activeHomeFeedback.removeWhere((m) => m.id == mutationId);
        _homeBaseVideos = _homeBaseVideos
            .where((candidate) => !_matchesHomeFeedback(candidate, video, action))
            .toList();
        _videoTabs[FeedTab.home] = _applyHomeFeedbackOverlays(_homeBaseVideos);
      });
      final label = action == VideoFeedbackAction.notInterested
          ? 'Removed from Home feed'
          : "Won't recommend ${video.channel.isNotEmpty ? video.channel : 'channel'}";
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(label)));
    } catch (e) {
      if (!mounted || _serverGeneration != generation) return;
      setState(() {
        _activeHomeFeedback.removeWhere((m) => m.id == mutationId);
        _videoTabs[FeedTab.home] = _applyHomeFeedbackOverlays(_homeBaseVideos);
      });
      final actionLabel = action == VideoFeedbackAction.notInterested
          ? 'mark not interested'
          : 'hide channel recommendations';
      _showActionError(actionLabel, e);
    }
  }

  Widget _buildTvHomeFeedbackButton({
    required Key actionKey,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return TvFocusable(
      key: actionKey,
      borderRadius: BorderRadius.circular(8),
      normalBackgroundColor: const Color(0xFF24242E),
      normalBorderColor: Colors.white12,
      focusedBackgroundColor: const Color(0xFF353545),
      focusedBorderColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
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
              style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildVideosBody(FeedTab tab, List<RecommendedVideo> videos) {
    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          final isHome = tab == FeedTab.home;
          final hasHomeFeedback = isHome &&
              videos.any((v) => v.canMarkNotInterested || v.canDontRecommendChannel);
          final manageMode = hasHomeFeedback && _homeManageMode;
          final gridKey = isHome ? const Key('tv_feed_grid') : Key('tv_${tab.name}_grid');

          final grid = manageMode
              ? GridView.custom(
                  key: gridKey,
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    mainAxisSpacing: 20,
                    crossAxisSpacing: 20,
                    childAspectRatio: 16 / 19.5,
                  ),
                  childrenDelegate: SliverChildBuilderDelegate(
                    (context, index) {
                      final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
                      return Container(
                        key: ValueKey('tv_home_card_${video.id}'),
                        decoration: BoxDecoration(
                          color: const Color(0xFF181818),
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
                                      onTap: () => _submitHomeVideoFeedback(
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
                                      onTap: () => _submitHomeVideoFeedback(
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
                )
              : GridView.builder(
                  key: gridKey,
                  padding: hasHomeFeedback
                      ? const EdgeInsets.fromLTRB(24, 12, 24, 24)
                      : const EdgeInsets.all(24),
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
                      autoFocus: isHome && index == 0,
                      scaleFactor: 1.03,
                      normalBackgroundColor: const Color(0xFF181818),
                      focusedBackgroundColor: const Color(0xFF22222A),
                      focusedBorderColor: Colors.white,
                      onTap: () => widget.onSelectVideo(video),
                      child: VideoThumbnailCard(video: video, compact: false),
                    );
                  },
                );

          if (!hasHomeFeedback) return grid;
          return Column(
            children: [
              FeedTvManageToggle(
                toggleKey: const Key('tv_home_manage_toggle'),
                manageMode: manageMode,
                onToggle: () => setState(() => _homeManageMode = !_homeManageMode),
              ),
              Expanded(child: grid),
            ],
          );
        }

        return RefreshIndicator(
          color: const Color(0xFFFF0033),
          onRefresh: () => _loadTab(tab, refresh: true),
          child: ListView.builder(
            key: tab == FeedTab.home ? const Key('phone_feed_list') : Key('phone_${tab.name}_list'),
            padding: const EdgeInsets.only(bottom: 24),
            itemCount: videos.length,
            itemBuilder: (context, index) {
              final video = widget.proxyClient.watchProgress.applyTo(videos[index]);
              final isHome = tab == FeedTab.home;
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
                    onNotInterested: (isHome && video.canMarkNotInterested)
                        ? () => _submitHomeVideoFeedback(video, VideoFeedbackAction.notInterested)
                        : null,
                    onDontRecommendChannel: (isHome && video.canDontRecommendChannel)
                        ? () => _submitHomeVideoFeedback(
                              video,
                              VideoFeedbackAction.dontRecommendChannel,
                            )
                        : null,
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  void _showActionError(String action, Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Failed to $action: $error')),
      );
  }

  Future<void> _hideChannel(WatchedChannelSummary channel) async {
    final previous = _channels;
    final generation = _serverGeneration;
    final mutationSeq = ++_channelMutationSeq;
    _tabRequestId[FeedTab.channels] = (_tabRequestId[FeedTab.channels] ?? 0) + 1;
    setState(() {
      _channels = _channels.where((c) => c.stableKey != channel.stableKey).toList();
    });
    try {
      await widget.proxyClient.hideWatchedChannel(
        channelId: channel.channelId,
        name: channel.name,
      );
    } catch (e) {
      if (!mounted || _serverGeneration != generation) return;
      if (_channelMutationSeq == mutationSeq) {
        setState(() => _channels = previous);
      } else {
        unawaited(_loadTab(FeedTab.channels, refresh: false, silent: true));
      }
      _showActionError('hide channel', e);
    }
  }

  Future<bool> _confirmSwipeHideChannel(WatchedChannelSummary channel) async {
    final generation = _serverGeneration;
    _tabRequestId[FeedTab.channels] = (_tabRequestId[FeedTab.channels] ?? 0) + 1;
    try {
      await widget.proxyClient.hideWatchedChannel(
        channelId: channel.channelId,
        name: channel.name,
      );
      return mounted && _serverGeneration == generation;
    } catch (e) {
      if (mounted && _serverGeneration == generation) {
        _showActionError('hide channel', e);
      }
      return false;
    }
  }

  void _completeSwipeHideChannel(WatchedChannelSummary channel) {
    ++_channelMutationSeq;
    _tabRequestId[FeedTab.channels] = (_tabRequestId[FeedTab.channels] ?? 0) + 1;
    setState(() {
      _channels = _channels.where((c) => c.stableKey != channel.stableKey).toList();
    });
  }

  Future<void> _applyPinnedOrder(
    List<WatchedChannelSummary> optimistic,
    List<String> pinnedIds,
  ) {
    final previous = _channels;
    final generation = _serverGeneration;
    final mutationSeq = ++_channelMutationSeq;
    _tabRequestId[FeedTab.channels] = (_tabRequestId[FeedTab.channels] ?? 0) + 1;
    setState(() => _channels = optimistic);

    final next = _channelsOrderQueue.then((_) async {
      if (!mounted || _serverGeneration != generation) return;
      try {
        await widget.proxyClient.updatePinnedChannels(pinnedIds);
        if (mounted && _serverGeneration == generation && _channelMutationSeq == mutationSeq) {
          unawaited(_loadTab(FeedTab.channels, refresh: false, silent: true));
        }
      } catch (e) {
        if (!mounted || _serverGeneration != generation) return;
        if (_channelMutationSeq == mutationSeq) {
          setState(() => _channels = previous);
        }
        _showActionError('save channel order', e);
      }
    });
    _channelsOrderQueue = next;
    return next;
  }

  void _applyPinnedIds(List<String> nextPinnedIds) {
    final nextSet = nextPinnedIds.toSet();
    final byKey = {for (final c in _channels) c.stableKey: c};
    final optimistic = [
      for (final id in nextPinnedIds)
        if (byKey.containsKey(id)) byKey[id]!.copyWith(isPinned: true),
      for (final c in _channels)
        if (!nextSet.contains(c.stableKey)) c.copyWith(isPinned: false),
    ];
    unawaited(_applyPinnedOrder(optimistic, nextPinnedIds));
  }

  void _onReorderPhoneChannel(int oldIndex, int newIndex) {
    final result = computeReorderedPinnedChannels(_channels, oldIndex, newIndex);
    if (identical(result.channels, _channels)) return;
    unawaited(_applyPinnedOrder(result.channels, result.pinnedIds));
  }

  void _togglePinChannel(WatchedChannelSummary channel) {
    final pinnedIds = _channels.where((c) => c.isPinned).map((c) => c.stableKey).toList();
    final nextPinnedIds = channel.isPinned
        ? pinnedIds.where((id) => id != channel.stableKey).toList()
        : [...pinnedIds, channel.stableKey];
    _applyPinnedIds(nextPinnedIds);
  }

  void _movePinnedChannel(WatchedChannelSummary channel, int delta) {
    final pinnedIds = _channels.where((c) => c.isPinned).map((c) => c.stableKey).toList();
    final idx = pinnedIds.indexOf(channel.stableKey);
    if (idx < 0) return;
    final target = idx + delta;
    if (target < 0 || target >= pinnedIds.length) return;
    final nextPinnedIds = List<String>.from(pinnedIds);
    final moved = nextPinnedIds.removeAt(idx);
    nextPinnedIds.insert(target, moved);
    _applyPinnedIds(nextPinnedIds);
  }

}
