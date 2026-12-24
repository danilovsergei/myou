import 'package:flutter/material.dart';
import '../services/app_update_service.dart';
import '../services/proxy_client.dart';
import 'app_theme.dart';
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
      final details = await widget.updateService.getVersionDetails();
      if (mounted) {
        setState(() => _currentDetails = details);
      }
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
          if (widget.isTv)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Tooltip(
                message: 'Check Again',
                excludeFromSemantics: true,
                child: Semantics(
                  button: true,
                  enabled: !_checking && !_installing,
                  label: 'Check Again',
                  child: TvFocusable(
                    key: const Key('update_refresh_button'),
                    borderRadius: BorderRadius.circular(24),
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.all(8),
                    onTap: () {
                      if (!_checking && !_installing) _checkNow();
                    },
                    child: Opacity(
                      opacity: (_checking || _installing) ? 0.4 : 1.0,
                      child: const Icon(Icons.refresh, color: Colors.white),
                    ),
                  ),
                ),
              ),
            )
          else
            IconButton(
              tooltip: 'Check Again',
              onPressed: (_checking || _installing) ? null : _checkNow,
              icon: const Icon(Icons.refresh, color: Colors.white),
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
                      ? const Color(0xFF0D7FF2)
                      : const Color(0xFF22C55E).withValues(alpha: 0.45),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            hasUpdate ? Icons.new_releases_rounded : Icons.check_circle_rounded,
                            color: hasUpdate ? const Color(0xFF38BDF8) : const Color(0xFF4ADE80),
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
                                color: (hasUpdate ? const Color(0xFF0284C7) : const Color(0xFF16A34A))
                                    .withValues(alpha: 0.22),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: Text(
                                hasUpdate ? 'Update Available' : 'Up to date',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: hasUpdate ? const Color(0xFF38BDF8) : const Color(0xFF4ADE80),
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
                        const LinearProgressIndicator(color: Color(0xFF0D7FF2)),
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
                            color: hasUpdate ? const Color(0xFF38BDF8) : Colors.white70,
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
                    borderColor: const Color(0xFFFF5252),
                    child: Text(
                      _error!,
                      style: const TextStyle(color: Color(0xFFFFCDD2), fontSize: 13),
                    ),
                  ),
                ],

                if (_installing || _statusText.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _buildCard(
                    borderColor: const Color(0xFF0D7FF2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_installing) ...[
                          LinearProgressIndicator(
                            value: _progress > 0 ? _progress : null,
                            backgroundColor: const Color(0xFF22222C),
                            color: const Color(0xFF0D7FF2),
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
                if (hasUpdate && !_installing)
                  _buildActionButton(
                    key: const Key('update_install_button'),
                    autoFocus: widget.isTv,
                    color: const Color(0xFF0D7FF2),
                    icon: Icons.system_update_rounded,
                    label: 'Click to Update (${info!.latestVersionDisplay})',
                    onTap: _startInstall,
                  ),
                if (!hasUpdate && !_checking && !_installing)
                  _buildActionButton(
                    key: const Key('update_recheck_button'),
                    autoFocus: widget.isTv,
                    color: const Color(0xFF2B2B36),
                    icon: Icons.refresh,
                    label: 'Check for Updates',
                    onTap: _checkNow,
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
        color: AppColors.surfaceCard,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: child,
    );
  }

  Widget _buildActionButton({
    required Key key,
    required bool autoFocus,
    required Color color,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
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
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
        ),
      ],
    );

    if (widget.isTv) {
      return TvFocusable(
        key: key,
        autoFocus: autoFocus,
        normalBackgroundColor: color,
        focusedBackgroundColor: color,
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        onTap: onTap,
        child: content,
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
