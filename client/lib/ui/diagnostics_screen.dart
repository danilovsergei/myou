import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:qr_flutter/qr_flutter.dart';

import '../services/log_service.dart';
import 'tv_focusable.dart';

class DiagnosticsScreen extends StatefulWidget {
  final String? proxyBaseUrl;
  final bool isTv;
  final http.Client? httpClient;

  const DiagnosticsScreen({
    super.key,
    this.proxyBaseUrl,
    this.isTv = false,
    this.httpClient,
  });

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  final ScrollController _scrollController = ScrollController();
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
    _scrollController.dispose();
    super.dispose();
  }

  void _applyLogRefresh() {
    if (!mounted) return;
    final shouldAutoScroll = _scrollController.hasClients &&
        _scrollController.position.pixels >=
            _scrollController.position.maxScrollExtent - 48;
    setState(() {});
    if (shouldAutoScroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_scrollController.hasClients) {
          _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
        }
      });
    }
  }

  void _onLogsUpdated() {
    if (!mounted) return;
    if (LogService.instance.logs.isEmpty) {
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
        SnackBar(
          content: Text('Upload failed: $e'),
          backgroundColor: Colors.red[800],
        ),
      );
    }
  }

  void _showShareDialog(String url) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF141F2B),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Color(0xFF223649), width: 1.5),
        ),
        title: const Row(
          children: [
            Icon(Icons.share, color: Color(0xFF0D7FF2)),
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
                    child: QrImageView(
                      data: url,
                      version: QrVersions.auto,
                      size: 180.0,
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: const Color(0xFF0D1319),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: const Color(0xFF223649)),
                ),
                child: SelectableText(
                  url,
                  style: const TextStyle(
                    color: Color(0xFF0D7FF2),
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
            borderRadius: BorderRadius.circular(8),
            focusedBorderColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            onTap: () async {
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
            },
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.copy, size: 18, color: Color(0xFF38BDF8)),
                SizedBox(width: 6),
                Text('Copy Link', style: TextStyle(color: Color(0xFF38BDF8), fontWeight: FontWeight.w600)),
              ],
            ),
          ),
          const SizedBox(width: 8),
          TvFocusable(
            borderRadius: BorderRadius.circular(8),
            normalBackgroundColor: const Color(0xFF0D7FF2),
            focusedBackgroundColor: const Color(0xFF0D7FF2),
            focusedBorderColor: Colors.white,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            onTap: () => Navigator.of(dialogContext).pop(),
            child: const Text('Close', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Color _getLogColor(String msg) {
    if (msg.contains('EXCEPTION') ||
        msg.contains('ERROR') ||
        msg.contains('error') ||
        msg.contains('Failed') ||
        msg.contains('[CRASH]')) {
      return const Color(0xFFFF5252);
    }
    if (msg.contains('[MPV')) return const Color(0xFF69F0AE);
    if (msg.contains('[PROXY]') || msg.contains('[UPDATE]')) return const Color(0xFF38BDF8);
    if (msg.contains('[MYOU_PLAYER]') || msg.contains('[LIFECYCLE]')) {
      return const Color(0xFFFFD740);
    }
    return Colors.white70;
  }

  bool _matchesFilter(LogEntry entry) {
    final msg = entry.message;
    switch (_activeFilter) {
      case 'Player':
        return msg.contains('[MYOU_PLAYER]') || msg.contains('[LIFECYCLE]');
      case 'MPV':
        return msg.contains('[MPV');
      case 'Proxy':
        return msg.contains('[PROXY]') || msg.contains('[UPDATE]');
      case 'Errors':
        return msg.contains('error') ||
            msg.contains('ERROR') ||
            msg.contains('EXCEPTION') ||
            msg.contains('Failed') ||
            msg.contains('[CRASH]');
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final filteredLogs = LogService.instance.logs.where(_matchesFilter).toList();

    return Scaffold(
      backgroundColor: const Color(0xFF090D12),
      appBar: AppBar(
        backgroundColor: const Color(0xFF141F2B),
        surfaceTintColor: Colors.transparent,
        title: const Row(
          children: [
            Icon(Icons.terminal, color: Color(0xFF0D7FF2)),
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
                color: const Color(0xFF223649),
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
            color: const Color(0xFF0D1319),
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
                  borderRadius: BorderRadius.circular(8),
                  normalBackgroundColor: const Color(0xFF0D7FF2),
                  focusedBackgroundColor: const Color(0xFF0D7FF2),
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                  onTap: () {
                    if (!_isUploading) _handleUpload();
                  },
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
                TvFocusable(
                  key: const Key('diagnostics_clear_button'),
                  borderRadius: BorderRadius.circular(8),
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.all(8),
                  onTap: () => LogService.instance.clear(),
                  child: const Icon(Icons.delete_outline, color: Colors.grey, size: 20),
                ),
              ],
            ),
          ),
          Expanded(
            child: Container(
              margin: const EdgeInsets.all(8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFF223649)),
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
                                style: TextStyle(
                                  color: _getLogColor(entry.message),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                          style: const TextStyle(fontFamily: 'monospace'),
                        );
                      },
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(String label) {
    final isSelected = _activeFilter == label;
    return TvFocusable(
      borderRadius: BorderRadius.circular(6),
      normalBackgroundColor: isSelected ? const Color(0xFF0D7FF2) : const Color(0xFF1E2D3D),
      focusedBackgroundColor: isSelected ? const Color(0xFF0D7FF2) : const Color(0xFF283C52),
      focusedBorderColor: Colors.white,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
