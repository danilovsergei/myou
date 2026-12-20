import 'package:flutter/material.dart';
import '../models/video_models.dart';
import '../services/app_settings_service.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import '../services/video_share_service.dart';
import 'diagnostics_screen.dart';
import 'myou_app_icon.dart';
import 'search_screen.dart';
import 'settings_screen.dart';
import 'tv_focusable.dart';
import 'update_screen.dart';
import 'video_thumbnail_card.dart';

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

class _FeedScreenState extends State<FeedScreen> {
  late final AppSettingsService _settingsService;
  late final AppUpdateService _updateService;
  List<RecommendedVideo> _videos = const [];
  bool _loading = true;
  String? _error;
  AppUpdateInfo? _updateInfo;

  @override
  void initState() {
    super.initState();
    _settingsService = widget.settingsService ?? AppSettingsService();
    if (widget.settingsService == null) {
      _settingsService.load();
    }
    _updateService = widget.updateService ?? AppUpdateService();
    _loadRecommendations();
    _checkForUpdatesSilent();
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
      setState(() => _updateInfo = null);
      await Future.wait([
        _loadRecommendations(refresh: true),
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

  void _openSearch() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SearchScreen(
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
    return Scaffold(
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
            tooltip: 'Refresh',
            onPressed: _loading ? null : () => _loadRecommendations(refresh: true),
            icon: const Icon(Icons.refresh, color: Colors.white),
          ),
        ],
      ),
      body: Column(
        children: [
          if (_updateInfo?.hasUpdate == true) _buildUpdateBanner(),
          Expanded(child: _buildBody()),
        ],
      ),
    );
  }

  Widget _buildActionIconButton({
    Key? buttonKey,
    required String tooltip,
    required VoidCallback? onPressed,
    required Widget icon,
  }) {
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
          childAspectRatio: 16 / 14,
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
            child: VideoThumbnailCard(video: video, compact: false),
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
  }
}
