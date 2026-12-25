import 'package:flutter/material.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
import 'media_collection_widgets.dart';
import 'tv_focusable.dart';

class UpdateScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final AppUpdateService updateService;
  final AppUpdateInfo? initialUpdateInfo;
  final bool isTv;

  const UpdateScreen({
    super.key,
    required this.proxyClient,
    required this.updateService,
    this.initialUpdateInfo,
    required this.isTv,
  });

  @override
  State<UpdateScreen> createState() => _UpdateScreenState();
}

class _UpdateScreenState extends State<UpdateScreen> {
  AppVersionDetails? _currentDetails;
  AppUpdateInfo? _updateInfo;
  bool _checking = false;
  bool _installing = false;
  double _progress = 0.0;
  String _statusText = '';
  String? _error;

  @override
  void initState() {
    super.initState();
    _updateInfo = widget.initialUpdateInfo;
    _currentDetails = widget.initialUpdateInfo?.currentDetails;
    if (_updateInfo == null) {
      _checkNow();
    }
  }

  Future<void> _checkNow() async {
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final info = await widget.updateService.checkForUpdates(widget.proxyClient.baseUrl);
      if (!mounted) return;
      setState(() {
        _updateInfo = info;
        _currentDetails = info.currentDetails;
        _checking = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _error = e.toString();
      });
    }
  }

  Future<void> _startInstall() async {
    final info = _updateInfo;
    if (info == null || info.downloadUrl.isEmpty || _installing) return;

    setState(() {
      _installing = true;
      _progress = 0.0;
      _statusText = 'Preparing download...';
      _error = null;
    });

    try {
      await widget.updateService.downloadAndInstallUpdate(
        info.downloadUrl,
        proxyBaseUrl: widget.proxyClient.baseUrl,
        targetApkName: info.apkName,
        onProgress: (progress, status) {
          if (!mounted) return;
          setState(() {
            _progress = progress;
            _statusText = status;
          });
        },
      );
      if (!mounted) return;
      setState(() => _installing = false);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _installing = false;
        _progress = 0.0;
        _statusText = '';
        _error = 'Update failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final info = _updateInfo;
    final hasUpdate = info?.hasUpdate ?? false;

    return Scaffold(
      backgroundColor: AppColors.scaffoldBg,
      appBar: AppBar(
        backgroundColor: AppColors.scaffoldBg,
        surfaceTintColor: Colors.transparent,
        title: const Text('App Updates', style: TextStyle(color: Colors.white)),
        actions: [
          AppBarRefreshButton(
            isTv: widget.isTv,
            buttonKey: const Key('update_refresh_button'),
            tooltip: 'Check Again',
            enabled: !_checking && !_installing,
            onPressed: _checkNow,
          ),
        ],
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildCard(
                  borderColor: hasUpdate
                      ? AppColors.tvFocusBlue
                      : AppColors.successGreen.withValues(alpha: 0.45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            hasUpdate ? Icons.new_releases_rounded : Icons.check_circle_rounded,
                            color: hasUpdate ? AppColors.accentSky : AppColors.successGreen,
                            size: 26,
                          ),
                          const SizedBox(width: 10),
                          const Expanded(
                            child: Text(
                              'Myou Client',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          if (info != null)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: (hasUpdate ? AppColors.tvFocusBlue : AppColors.successGreen)
                                    .withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                hasUpdate ? 'Update Available' : 'Up to date',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: hasUpdate ? AppColors.accentSky : AppColors.successGreen,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(
                        'Current Version',
                        style: TextStyle(color: Colors.grey[400], fontSize: 12),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        _currentDetails?.displayString ?? 'v1.0.0',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontFamily: 'monospace',
                        ),
                      ),
                      if (_checking) ...[
                        const SizedBox(height: 18),
                        const LinearProgressIndicator(color: AppColors.tvFocusBlue),
                        const SizedBox(height: 8),
                        Text(
                          'Checking GitHub Releases and ${widget.proxyClient.baseUrl}...',
                          style: TextStyle(color: Colors.grey[400], fontSize: 12),
                        ),
                      ] else if (info != null) ...[
                        const SizedBox(height: 16),
                        Text(
                          'Latest Version (${info.source})',
                          style: TextStyle(color: Colors.grey[400], fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          info.latestVersionDisplay,
                          style: TextStyle(
                            color: hasUpdate ? AppColors.accentSky : Colors.white70,
                            fontSize: 14,
                            fontWeight: hasUpdate ? FontWeight.w600 : FontWeight.normal,
                            fontFamily: 'monospace',
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Package: ${info.apkName} • ${(info.sizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB',
                          style: TextStyle(color: Colors.grey[400], fontSize: 12),
                        ),
                        if (info.notes != null && info.notes!.trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            info.notes!,
                            style: TextStyle(color: Colors.grey[400], fontSize: 12),
                          ),
                        ],
                      ],
                    ],
                  ),
                ),

                if (_error != null) ...[
                  const SizedBox(height: 16),
                  _buildCard(
                    borderColor: AppColors.errorRed,
                    child: Text(
                      _error!,
                      style: const TextStyle(color: AppColors.accentPinkSoft, fontSize: 13),
                    ),
                  ),
                ],

                if (_installing || _statusText.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildCard(
                    borderColor: AppColors.tvFocusBlue,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_installing) ...[
                          LinearProgressIndicator(
                            value: _progress > 0 ? _progress : null,
                            backgroundColor: AppColors.surfaceElevated,
                            color: AppColors.tvFocusBlue,
                          ),
                          const SizedBox(height: 10),
                        ],
                        Text(
                          _statusText,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                ],

                const SizedBox(height: 20),
                if (hasUpdate)
                  _buildActionButton(
                    key: const Key('update_install_button'),
                    autoFocus: widget.isTv,
                    allowFocusWhenDisabled: true,
                    color: AppColors.tvFocusBlue,
                    icon: Icons.system_update_rounded,
                    label: _installing
                        ? 'Installing (${info!.latestVersionDisplay})...'
                        : 'Update Now (${info!.latestVersionDisplay})',
                    onTap: _installing ? null : _startInstall,
                  ),
                if (!hasUpdate)
                  _buildActionButton(
                    key: const Key('update_recheck_button'),
                    autoFocus: widget.isTv,
                    allowFocusWhenDisabled: true,
                    color: AppColors.surfaceHover,
                    icon: Icons.refresh,
                    label: _checking ? 'Checking...' : 'Check for Updates',
                    onTap: (_checking || _installing) ? null : _checkNow,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCard({required Color borderColor, required Widget child}) {
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppColors.surfaceBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: child,
    );
  }

  Widget _buildActionButton({
    required Key key,
    required bool autoFocus,
    bool allowFocusWhenDisabled = false,
    required Color color,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    final content = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: Colors.white, size: 20),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            label,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 15),
          ),
        ),
      ],
    );

    if (widget.isTv) {
      return TvFocusable(
        key: key,
        autoFocus: autoFocus,
        allowFocusWhenDisabled: allowFocusWhenDisabled,
        style: TvFocusableStyle(
          normalBackgroundColor: color,
          focusedBackgroundColor: color,
          focusedBorderColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
        onTap: onTap,
        child: Opacity(opacity: onTap == null ? 0.6 : 1.0, child: content),
      );
    }

    return ElevatedButton(
      key: key,
      onPressed: onTap,
      style: ElevatedButton.styleFrom(
        backgroundColor: color,
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: content,
    );
  }
}
