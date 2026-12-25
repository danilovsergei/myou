import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';

import '../services/log_service.dart';
import 'tv_focusable.dart';
import 'app_theme.dart';

class DiagnosticsScreen extends StatefulWidget {
  final String? proxyBaseUrl;
  final bool isTv;
  final http.Client? httpClient;

  const DiagnosticsScreen({super.key, this.proxyBaseUrl, this.isTv = false, this.httpClient});

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  final ScrollController _scrollController = ScrollController();
  final FocusNode _logFocusNode = FocusNode();
  bool _logFocused = false;
  bool _isUploading = false;
  String _activeFilter = 'All';
  Timer? _uiThrottleTimer;

  @override
  void initState() {
    super.initState();
    LogService.instance.addListener(_onLogsUpdated);
  }

  @override
  void dispose() {
    _uiThrottleTimer?.cancel();
    LogService.instance.removeListener(_onLogsUpdated);
    _logFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  KeyEventResult _handleLogKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (!_scrollController.hasClients) return KeyEventResult.ignored;
    const step = 120.0;
    final pos = _scrollController.position;
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      final target = (pos.pixels + step).clamp(0.0, pos.maxScrollExtent);
      if (target == pos.pixels) return KeyEventResult.ignored;
      _scrollController.jumpTo(target);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      final target = (pos.pixels - step).clamp(0.0, pos.maxScrollExtent);
      if (target == pos.pixels) return KeyEventResult.ignored;
      _scrollController.jumpTo(target);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _applyLogRefresh() {
    if (!mounted) return;
    final shouldAutoScroll =
        _scrollController.hasClients &&
        _scrollController.position.pixels >= _scrollController.position.maxScrollExtent - 48;
    setState(() {});
    if (shouldAutoScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  void _onLogsUpdated() {
    if (!mounted) return;
    if (LogService.instance.isEmpty) {
      _uiThrottleTimer?.cancel();
      _uiThrottleTimer = null;
      _applyLogRefresh();
      return;
    }
    if (_uiThrottleTimer?.isActive ?? false) return;
    _uiThrottleTimer = Timer(const Duration(milliseconds: 150), () {
      _uiThrottleTimer = null;
      _applyLogRefresh();
    });
  }

  Future<void> _handleUpload() async {
    setState(() => _isUploading = true);
    try {
      final url = await LogService.instance.uploadLogs(
        proxyBaseUrl: widget.proxyBaseUrl,
        httpClient: widget.httpClient,
      );
      if (!mounted) return;
      setState(() => _isUploading = false);
      _showShareDialog(url);
    } catch (e) {
      if (!mounted) return;
      setState(() => _isUploading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Upload failed: $e'), backgroundColor: Colors.red[800]),
      );
    }
  }

  void _showShareDialog(String url) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppColors.surfaceBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.bannerBgFocused, width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.share, color: AppColors.tvFocusBlue),
            SizedBox(width: 10),
            Expanded(
              child: Text(
                'Logs Uploaded Successfully',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 340,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Share this link or scan the QR code to view logs (valid for 7 days):',
                  style: TextStyle(color: Colors.grey, fontSize: 13),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SizedBox(
                    width: 180,
                    height: 180,
                    child: QrImageView(data: url, version: QrVersions.auto, size: 180.0),
                  ),
                ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: AppColors.surfaceBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: AppColors.bannerBgFocused),
                  ),
                  child: SelectableText(
                    url,
                    style: const TextStyle(
                      color: AppColors.tvFocusBlue,
                      fontWeight: FontWeight.bold,
                      fontSize: 15,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TvFocusable(
            autoFocus: widget.isTv,
            style: TvFocusableStyle(
              borderRadius: BorderRadius.circular(8),
              focusedBorderColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            ),
            onTap: () async {
              try {
                await LogService.instance.copyToClipboard(url);
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    const SnackBar(
                      content: Text('Link copied to clipboard!'),
                      duration: Duration(seconds: 2),
                    ),
                  );
                  Navigator.of(dialogContext).pop();
                }
              } catch (e) {
                LogService.instance.log('[DIAGNOSTICS] Copy link failed: $e');
                if (dialogContext.mounted) {
                  ScaffoldMessenger.of(dialogContext).showSnackBar(
                    SnackBar(
                      content: Text('Failed to copy link: $e'),
                      duration: const Duration(seconds: 2),
                    ),
                  );
                }
              }
            },
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.copy, size: 18, color: AppColors.accentSky),
                SizedBox(width: 6),
                Text(
                  'Copy Link',
                  style: TextStyle(color: AppColors.accentSky, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TvFocusable(
            style: TvFocusableStyle(
              borderRadius: BorderRadius.circular(8),
              normalBackgroundColor: AppColors.tvFocusBlue,
              focusedBackgroundColor: AppColors.tvFocusBlue,
              focusedBorderColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            ),
            onTap: () => Navigator.of(dialogContext).pop(),
            child: const Text(
              'Close',
              style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  static String _classifyLogCategory(String msg) {
    if (msg.contains('EXCEPTION') ||
        msg.contains('ERROR') ||
        msg.contains('error') ||
        msg.contains('Failed') ||
        msg.contains('[CRASH]')) {
      return 'Errors';
    }
    if (msg.contains('[MPV')) return 'MPV';
    if (msg.contains('[PROXY]') || msg.contains('[UPDATE]')) return 'Proxy';
    if (msg.contains('[MYOU_PLAYER]') || msg.contains('[LIFECYCLE]')) return 'Player';
    return 'Other';
  }

  Color _getLogColor(String msg) {
    switch (_classifyLogCategory(msg)) {
      case 'Errors':
        return AppColors.errorRed;
      case 'MPV':
        return AppColors.successGreen;
      case 'Proxy':
        return AppColors.accentSky;
      case 'Player':
        return AppColors.warningAmber;
      default:
        return Colors.white70;
    }
  }

  bool _matchesFilter(LogEntry entry) {
    if (_activeFilter == 'All') return true;
    return _classifyLogCategory(entry.message) == _activeFilter;
  }

  @override
  Widget build(BuildContext context) {
    final filteredLogs = LogService.instance.logs.where(_matchesFilter).toList();

    return Scaffold(
      backgroundColor: AppColors.scaffoldBg,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceBg,
        surfaceTintColor: Colors.transparent,
        title: const Row(
          children: [
            Icon(Icons.terminal, color: AppColors.tvFocusBlue),
            SizedBox(width: 8),
            Text(
              'Diagnostics & Logs',
              style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(right: 12),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.bannerBgFocused,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                Platform.operatingSystem.toUpperCase(),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            color: AppColors.surfaceBg,
            child: Row(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (final label in const ['All', 'Player', 'MPV', 'Proxy', 'Errors']) ...[
                          _buildFilterChip(label),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                TvFocusable(
                  key: const Key('diagnostics_share_button'),
                  autoFocus: widget.isTv,
                  allowFocusWhenDisabled: _isUploading,
                  style: TvFocusableStyle(
                    borderRadius: BorderRadius.circular(8),
                    normalBackgroundColor: AppColors.tvFocusBlue,
                    focusedBackgroundColor: AppColors.tvFocusBlue,
                    focusedBorderColor: Colors.white,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  ),
                  onTap: _isUploading ? null : _handleUpload,
                  child: _isUploading
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.cloud_upload, color: Colors.white, size: 16),
                            SizedBox(width: 6),
                            Text(
                              'Share Link',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 13,
                              ),
                            ),
                          ],
                        ),
                ),
                const SizedBox(width: 6),
                Semantics(
                  label: 'Clear logs',
                  button: true,
                  child: Tooltip(
                    message: 'Clear logs',
                    excludeFromSemantics: true,
                    child: TvFocusable(
                      key: const Key('diagnostics_clear_button'),
                      style: TvFocusableStyle(
                        borderRadius: BorderRadius.circular(8),
                        focusedBorderColor: Colors.white,
                        padding: const EdgeInsets.all(12),
                      ),
                      onTap: () => LogService.instance.clear(),
                      child: const Icon(Icons.delete_outline, color: Colors.grey, size: 20),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: _buildLogViewer(filteredLogs)),
        ],
      ),
    );
  }

  Widget _buildLogViewer(List<LogEntry> filteredLogs) {
    final container = Container(
      margin: const EdgeInsets.all(8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.black,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _logFocused ? Colors.white : AppColors.bannerBgFocused,
          width: _logFocused ? 2 : 1,
        ),
      ),
      child: filteredLogs.isEmpty
          ? const Center(
              child: Text(
                'No logs recorded yet. Play a video to capture logs.',
                style: TextStyle(color: Colors.grey, fontSize: 14),
              ),
            )
          : ListView.builder(
              controller: _scrollController,
              itemCount: filteredLogs.length,
              itemBuilder: (context, index) {
                final entry = filteredLogs[index];
                return SelectableText.rich(
                  TextSpan(
                    children: [
                      TextSpan(
                        text: '[${entry.formattedTime}] ',
                        style: TextStyle(color: Colors.grey[600], fontSize: 12),
                      ),
                      TextSpan(
                        text: entry.message,
                        style: TextStyle(color: _getLogColor(entry.message), fontSize: 12),
                      ),
                    ],
                  ),
                  style: const TextStyle(fontFamily: 'monospace'),
                );
              },
            ),
    );
    if (!widget.isTv) return container;
    return Focus(
      key: const Key('diagnostics_log_viewer'),
      focusNode: _logFocusNode,
      onFocusChange: (focused) {
        if (mounted && _logFocused != focused) {
          setState(() => _logFocused = focused);
        }
      },
      onKeyEvent: _handleLogKeyEvent,
      child: container,
    );
  }

  Widget _buildFilterChip(String label) {
    final isSelected = _activeFilter == label;
    return TvFocusable(
      style: TvFocusableStyle(
        borderRadius: BorderRadius.circular(6),
        normalBackgroundColor: isSelected ? AppColors.tvFocusBlue : AppColors.bannerBg,
        focusedBackgroundColor: isSelected ? AppColors.tvFocusBlue : AppColors.bannerBgFocused,
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      ),
      onTap: () => setState(() => _activeFilter = label),
      child: Text(
        label,
        style: TextStyle(
          color: isSelected ? Colors.white : Colors.grey[400],
          fontSize: 12,
          fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        ),
      ),
    );
  }
}
