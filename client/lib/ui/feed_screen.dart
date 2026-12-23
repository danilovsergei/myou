import 'dart:async';

import 'package:flutter/material.dart';
import '../models/video_models.dart';
import '../services/app_settings_service.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import 'diagnostics_screen.dart';
import 'myou_app_icon.dart';
import 'playlist_videos_screen.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'tv_focusable.dart';
import 'update_screen.dart';
import 'video_thumbnail_card.dart';

enum FeedTab { home, subscriptions, history, playlists }

class _FeedTabMeta {
  final FeedTab tab;
  final Key key;
  final String label;
  final IconData icon;
  final IconData activeIcon;
  final String errorTitle;
  final String emptyMessage;

  const _FeedTabMeta({
    required this.tab,
    required this.key,
    required this.label,
    required this.icon,
    required this.activeIcon,
    required this.errorTitle,
    required this.emptyMessage,
  });
}

const List<_FeedTabMeta> _feedTabs = [
  _FeedTabMeta(
    tab: FeedTab.home,
    key: Key('feed_tab_home'),
    label: 'Home',
    icon: Icons.home_outlined,
    activeIcon: Icons.home_rounded,
    errorTitle: 'Unable to load recommendations',
    emptyMessage: 'No recommended videos found.',
  ),
  _FeedTabMeta(
    tab: FeedTab.subscriptions,
    key: Key('feed_tab_subscriptions'),
    label: 'Subscriptions',
    icon: Icons.subscriptions_outlined,
    activeIcon: Icons.subscriptions_rounded,
    errorTitle: 'Unable to load subscriptions',
    emptyMessage: 'No subscription videos found.',
  ),
  _FeedTabMeta(
    tab: FeedTab.history,
    key: Key('feed_tab_history'),
    label: 'History',
    icon: Icons.history_outlined,
    activeIcon: Icons.history_rounded,
    errorTitle: 'Unable to load history',
    emptyMessage: 'No watch history found.',
  ),
  _FeedTabMeta(
    tab: FeedTab.playlists,
    key: Key('feed_tab_playlists'),
    label: 'Playlists',
    icon: Icons.playlist_play_outlined,
    activeIcon: Icons.playlist_play_rounded,
    errorTitle: 'Unable to load playlists',
    emptyMessage: 'No playlists found.',
  ),
];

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

  _FeedTabMeta _metaFor(FeedTab tab) => _feedTabs.firstWhere((m) => m.tab == tab);

  bool _hasContentFor(FeedTab tab) {
    if (tab == FeedTab.playlists) return _playlists.isNotEmpty;
    return (_videoTabs[tab] ?? const <RecommendedVideo>[]).isNotEmpty;
  }

  void _selectTab(FeedTab tab) {
    if (_activeTab != tab) {
      setState(() => _activeTab = tab);
    }
    if (!_loadedTabs.contains(tab) && !_loadingTabs.contains(tab)) {
      _loadTab(tab);
    }
  }

  Future<void> _loadTab(FeedTab tab, {bool refresh = false}) async {
    final requestId = (_tabRequestId[tab] ?? 0) + 1;
    _tabRequestId[tab] = requestId;
    final generation = _serverGeneration;
    bool isStale() =>
        !mounted || _serverGeneration != generation || _tabRequestId[tab] != requestId;

    setState(() {
      _loadingTabs.add(tab);
      _tabErrors.remove(tab);
    });
    try {
      if (tab == FeedTab.playlists) {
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
          _videoTabs[tab] = items;
          _loadedTabs.add(tab);
          _loadingTabs.remove(tab);
        });
      }
    } catch (e) {
      if (!mounted || isStale()) return;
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
        if (_updateInfo?.hasUpdate == true) _buildUpdateBanner(),
        Expanded(child: _buildActiveTabBody()),
      ],
    );

    return TvLongPressActionScope(
      onLongPress: widget.isTv ? _openVoiceSearch : null,
      child: Scaffold(
        backgroundColor: const Color(0xFF0F0F0F),
        appBar: AppBar(
        backgroundColor: const Color(0xFF0F0F0F),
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
          _buildActionIconButton(
            buttonKey: const Key('feed_search_button'),
            tooltip: 'Search',
            onPressed: _openSearch,
            icon: const Icon(Icons.search, color: Colors.white),
          ),
          _buildActionIconButton(
            buttonKey: const Key('feed_logs_button'),
            tooltip: 'Diagnostics & Logs',
            onPressed: _openDiagnostics,
            icon: const Icon(Icons.bug_report_outlined, color: Colors.white),
          ),
          _buildActionIconButton(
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
                      backgroundColor: Color(0xFF38BDF8),
                    ),
                  ),
              ],
            ),
          ),
          _buildActionIconButton(
            buttonKey: const Key('feed_settings_button'),
            tooltip: 'Settings',
            onPressed: _openSettings,
            icon: const Icon(Icons.settings_outlined, color: Colors.white),
          ),
          _buildActionIconButton(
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
                _buildTvNavRail(),
                Expanded(child: content),
              ],
            )
          : content,
      bottomNavigationBar: widget.isTv ? null : _buildPhoneBottomBar(),
      ),
    );
  }

  Widget _buildPhoneBottomBar() {
    return Container(
      key: const Key('phone_bottom_nav'),
      decoration: const BoxDecoration(
        color: Color(0xFF0F0F0F),
        border: Border(top: BorderSide(color: Colors.white12)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 52,
          child: Row(
            children: _feedTabs.map((meta) {
              final selected = _activeTab == meta.tab;
              return Expanded(
                child: Semantics(
                  button: true,
                  selected: selected,
                  label: meta.label,
                  child: Tooltip(
                    message: meta.label,
                    excludeFromSemantics: true,
                    child: InkWell(
                      key: meta.key,
                      onTap: () => _selectTab(meta.tab),
                      child: Center(
                        child: Icon(
                          selected ? meta.activeIcon : meta.icon,
                          color: selected ? const Color(0xFFFF0033) : Colors.white60,
                          size: 26,
                        ),
                      ),
                    ),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }

  Widget _buildTvNavRail() {
    return Container(
      key: const Key('tv_nav_rail'),
      width: 72,
      decoration: const BoxDecoration(
        color: Color(0xFF141418),
        border: Border(right: BorderSide(color: Colors.white12)),
      ),
      padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
      child: Column(
        children: _feedTabs.map((meta) {
          final selected = _activeTab == meta.tab;
          return Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Semantics(
              button: true,
              selected: selected,
              label: meta.label,
              child: Tooltip(
                message: meta.label,
                excludeFromSemantics: true,
                child: TvFocusable(
                  key: meta.key,
                  normalBackgroundColor: selected ? const Color(0xFF281217) : Colors.transparent,
                  normalBorderColor: selected ? const Color(0xFFFF0033) : Colors.transparent,
                  focusedBackgroundColor: const Color(0xFF2A2A35),
                  focusedBorderColor: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  padding: const EdgeInsets.all(12),
                  onTap: () => _selectTab(meta.tab),
                  child: Center(
                    child: Icon(
                      selected ? meta.activeIcon : meta.icon,
                      color: selected ? const Color(0xFFFF0033) : Colors.white70,
                      size: 26,
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildActionIconButton({
    Key? buttonKey,
    required String tooltip,
    required VoidCallback? onPressed,
    required Widget icon,
  }) {
    if (widget.isTv) {
      return Tooltip(
        message: tooltip,
        excludeFromSemantics: true,
        child: Semantics(
          button: true,
          enabled: onPressed != null,
          label: tooltip,
          child: TvFocusable(
            key: buttonKey,
            borderRadius: BorderRadius.circular(20),
            focusedBackgroundColor: const Color(0xFF2A2A35),
            focusedBorderColor: Colors.white,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            padding: const EdgeInsets.all(8),
            onTap: onPressed ?? () {},
            child: Opacity(
              opacity: onPressed == null ? 0.4 : 1.0,
              child: icon,
            ),
          ),
        ),
      );
    }

    return IconButton(
      key: buttonKey,
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
      visualDensity: VisualDensity.compact,
      icon: icon,
    );
  }

  Widget _buildUpdateBanner() {
    final info = _updateInfo!;
    final content = Row(
      children: [
        const Icon(Icons.new_releases_rounded, color: Color(0xFF38BDF8), size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Update available — Tap to open update page',
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              Text(
                'Current: ${info.currentDetails.displayString}  →  New: ${info.latestVersionDisplay}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Color(0xFFBAE6FD), fontSize: 11),
              ),
            ],
          ),
        ),
        const Icon(Icons.arrow_forward_ios, color: Color(0xFF38BDF8), size: 14),
      ],
    );

    if (widget.isTv) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 4),
        child: TvFocusable(
          key: const Key('feed_update_banner'),
          normalBackgroundColor: const Color(0xFF0C2D48),
          normalBorderColor: const Color(0xFF0D7FF2),
          focusedBackgroundColor: const Color(0xFF103F66),
          focusedBorderColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          onTap: _openUpdatesPage,
          child: content,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Material(
        color: const Color(0xFF0C2D48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: const BorderSide(color: Color(0xFF0D7FF2)),
        ),
        child: InkWell(
          key: const Key('feed_update_banner'),
          borderRadius: BorderRadius.circular(10),
          onTap: _openUpdatesPage,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: content,
          ),
        ),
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
        child: CircularProgressIndicator(color: Color(0xFFFF0033)),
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

    if (tab == FeedTab.playlists) {
      return _buildPlaylistsBody();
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

  Widget _buildVideosBody(FeedTab tab, List<RecommendedVideo> videos) {
    return ListenableBuilder(
      listenable: widget.proxyClient.watchProgress,
      builder: (context, _) {
        if (widget.isTv) {
          return GridView.builder(
            key: tab == FeedTab.home ? const Key('tv_feed_grid') : Key('tv_${tab.name}_grid'),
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
                autoFocus: tab == FeedTab.home && index == 0,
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
          onRefresh: () => _loadTab(tab, refresh: true),
          child: ListView.builder(
            key: tab == FeedTab.home ? const Key('phone_feed_list') : Key('phone_${tab.name}_list'),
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

  Widget _buildPlaylistsBody() {
    if (widget.isTv) {
      return GridView.builder(
        key: const Key('tv_playlists_grid'),
        padding: const EdgeInsets.all(24),
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 20,
          crossAxisSpacing: 20,
          childAspectRatio: 16 / 15,
        ),
        itemCount: _playlists.length,
        itemBuilder: (context, index) {
          final playlist = _playlists[index];
          return TvFocusable(
            scaleFactor: 1.03,
            normalBackgroundColor: const Color(0xFF181818),
            focusedBackgroundColor: const Color(0xFF22222A),
            focusedBorderColor: Colors.white,
            onTap: () => _openPlaylist(playlist),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _buildPlaylistThumbnail(playlist),
                ),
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
      color: const Color(0xFFFF0033),
      onRefresh: () => _loadTab(FeedTab.playlists, refresh: true),
      child: ListView.builder(
        key: const Key('phone_playlists_list'),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
        itemCount: _playlists.length,
        itemBuilder: (context, index) {
          final playlist = _playlists[index];
          return InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _openPlaylist(playlist),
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
                    onPressed: () => VideoShareService.sharePlaylistWithFeedback(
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
          Image.network(
            playlist.thumbnailUrl,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => _playlistFallbackBox(),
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
        color: const Color(0xFF1F1F26),
        child: const Center(
          child: Icon(Icons.playlist_play_rounded, color: Colors.white54, size: 36),
        ),
      );
}
