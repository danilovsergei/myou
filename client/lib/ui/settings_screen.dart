import 'package:flutter/material.dart';

import '../services/app_settings_service.dart';
import '../services/proxy_client.dart';
import 'tv_focusable.dart';

/// Application settings screen for proxy connection details and default playback resolution.
class SettingsScreen extends StatefulWidget {
  final ProxyClient proxyClient;
  final AppSettingsService settingsService;
  final bool isTv;

  const SettingsScreen({
    super.key,
    required this.proxyClient,
    required this.settingsService,
    required this.isTv,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlController;
  bool _serverChanged = false;
  bool _isClosing = false;
  bool _busy = false;
  String? _statusMessage;
  bool? _statusOk;

  @override
  void initState() {
    super.initState();
    _urlController = TextEditingController(text: widget.proxyClient.baseUrl);
  }

  @override
  void dispose() {
    _urlController.dispose();
    super.dispose();
  }

  void _close() {
    if (_isClosing) return;
    _isClosing = true;
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop(_serverChanged);
    }
  }

  Future<void> _autoDiscover() async {
    setState(() {
      _busy = true;
      _statusMessage = 'Scanning LAN (UDP ${ProxyClient.defaultUdpDiscoveryPort})...';
      _statusOk = null;
    });
    final found = await widget.proxyClient.discoverOnLan();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (found != null) {
        _serverChanged = true;
        _urlController.text = found;
        _statusMessage = 'Found proxy at $found';
        _statusOk = true;
      } else {
        _statusMessage = 'No proxy responded to UDP broadcast. Enter host:port manually.';
        _statusOk = false;
      }
    });
  }

  Future<void> _saveAndTest() async {
    setState(() {
      _busy = true;
      _statusMessage = 'Testing connection...';
      _statusOk = null;
    });
    _serverChanged = true;
    await widget.proxyClient.setBaseUrl(_urlController.text);
    final ok = await widget.proxyClient.checkHealth();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (ok) {
        _statusMessage = 'Connected to ${widget.proxyClient.baseUrl}';
        _statusOk = true;
      } else {
        _statusMessage = 'Could not reach ${widget.proxyClient.baseUrl}/health';
        _statusOk = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _close();
        }
      },
      child: Scaffold(
        backgroundColor: const Color(0xFF0F0F0F),
        appBar: AppBar(
          backgroundColor: const Color(0xFF0F0F0F),
          surfaceTintColor: Colors.transparent,
          leading: IconButton(
            key: const Key('settings_back_button'),
            onPressed: _close,
            icon: const Icon(Icons.arrow_back, color: Colors.white),
            tooltip: 'Back',
          ),
          title: const Text('Settings', style: TextStyle(color: Colors.white)),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: EdgeInsets.all(widget.isTv ? 24 : 16),
              children: [
                _buildProxyServerCard(),
                const SizedBox(height: 16),
                _buildResolutionCard(
                  title: 'Wi-Fi Video Quality',
                  description:
                      'Default max resolution when playing on Wi-Fi or Ethernet. You can still pick any resolution in the video player.',
                  icon: Icons.wifi,
                  keyPrefix: 'settings_resolution',
                  defaultHeight: AppSettingsService.defaultWifiMaxVideoHeight,
                  selectHeight: (s) => s.wifiMaxVideoHeight,
                  onSelect: (height) => widget.settingsService.setWifiMaxVideoHeight(height),
                ),
                const SizedBox(height: 16),
                _buildResolutionCard(
                  title: 'Cellular Video Quality',
                  description:
                      'Default max resolution when playing on mobile data (including over VPN). You can still pick any resolution in the video player.',
                  icon: Icons.signal_cellular_alt,
                  keyPrefix: 'settings_cellular_resolution',
                  defaultHeight: AppSettingsService.defaultCellularMaxVideoHeight,
                  selectHeight: (s) => s.cellularMaxVideoHeight,
                  onSelect: (height) => widget.settingsService.setCellularMaxVideoHeight(height),
                ),
                const SizedBox(height: 16),
                _buildDiagnosticsCard(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProxyServerCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF18181F),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Expanded(
                child: Text(
                  'Proxy Server',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              AnimatedBuilder(
                animation: widget.proxyClient,
                builder: (_, _) {
                  final connected = widget.proxyClient.isConnected;
                  return Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.circle,
                        size: 10,
                        color: connected ? const Color(0xFF00E676) : const Color(0xFFFFAB40),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        connected ? 'Connected' : 'Unverified',
                        style: TextStyle(color: Colors.grey[300], fontSize: 12),
                      ),
                    ],
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Address of the Myou yt-dlp proxy server on your network:',
            style: TextStyle(color: Colors.grey[400], fontSize: 13),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('settings_server_url_field'),
            controller: _urlController,
            enabled: !_busy,
            textInputAction: TextInputAction.done,
            onSubmitted: _busy ? null : (_) => _saveAndTest(),
            style: const TextStyle(color: Colors.white),
            decoration: InputDecoration(
              labelText: 'Server URL',
              hintText: ProxyClient.defaultBaseUrl,
              labelStyle: TextStyle(color: Colors.grey[400]),
              hintStyle: TextStyle(color: Colors.grey[600]),
              filled: true,
              fillColor: const Color(0xFF101014),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
            ),
          ),
          if (_statusMessage != null) ...[
            const SizedBox(height: 12),
            Text(
              _statusMessage!,
              style: TextStyle(
                fontSize: 13,
                color: _statusOk == true
                    ? const Color(0xFF00E676)
                    : (_statusOk == false ? const Color(0xFFFF5252) : Colors.grey[300]),
              ),
            ),
          ],
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              _buildServerActionButton(
                key: const Key('settings_discover_button'),
                label: 'Auto-Discover',
                icon: Icons.wifi_find,
                primary: false,
                autoFocus: widget.isTv,
                onTap: _busy ? null : _autoDiscover,
              ),
              _buildServerActionButton(
                key: const Key('settings_save_server_button'),
                label: 'Save & Test',
                primary: true,
                showSpinner: _busy,
                onTap: _busy ? null : _saveAndTest,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildServerActionButton({
    required Key key,
    required String label,
    IconData? icon,
    required bool primary,
    bool autoFocus = false,
    bool showSpinner = false,
    required VoidCallback? onTap,
  }) {
    if (widget.isTv) {
      return TvFocusable(
        key: key,
        autoFocus: autoFocus,
        normalBackgroundColor: primary ? const Color(0xFFFF0033) : const Color(0xFF121218),
        normalBorderColor: primary ? Colors.transparent : Colors.white24,
        focusedBackgroundColor: const Color(0xFF0D7FF2),
        focusedBorderColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
        onTap: onTap ?? () {},
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showSpinner)
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            else if (icon != null)
              Icon(icon, color: Colors.white, size: 18),
            if (showSpinner || icon != null) const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      );
    }

    if (primary) {
      return ElevatedButton(
        key: key,
        onPressed: onTap,
        style: ElevatedButton.styleFrom(
          backgroundColor: const Color(0xFFFF0033),
          foregroundColor: Colors.white,
        ),
        child: showSpinner
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
              )
            : Text(label),
      );
    }

    return OutlinedButton.icon(
      key: key,
      onPressed: onTap,
      icon: Icon(icon ?? Icons.settings, size: 18),
      label: Text(label),
    );
  }

  Widget _buildResolutionCard({
    required String title,
    required String description,
    required IconData icon,
    required String keyPrefix,
    required int? defaultHeight,
    required int? Function(AppSettingsService) selectHeight,
    required ValueChanged<int?> onSelect,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF18181F),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: Colors.white70, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            description,
            style: TextStyle(color: Colors.grey[400], fontSize: 13),
          ),
          const SizedBox(height: 12),
          AnimatedBuilder(
            animation: widget.settingsService,
            builder: (_, _) {
              final currentMax = selectHeight(widget.settingsService);
              return Column(
                children: AppSettingsService.resolutionOptions
                    .map(
                      (height) => _buildResolutionOption(
                        height: height,
                        selected: currentMax == height,
                        keyPrefix: keyPrefix,
                        isDefault: height == defaultHeight,
                        onSelect: onSelect,
                      ),
                    )
                    .toList(),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildResolutionOption({
    required int? height,
    required bool selected,
    required String keyPrefix,
    required bool isDefault,
    required ValueChanged<int?> onSelect,
  }) {
    final key = Key('${keyPrefix}_${height ?? "best"}');
    final label = AppSettingsService.labelForMaxHeight(height);

    final rowContent = Row(
      children: [
        Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_off,
          color: selected ? const Color(0xFFFF0033) : Colors.grey[500],
          size: 20,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
        if (isDefault)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: Colors.white10,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              'Default',
              style: TextStyle(color: Colors.grey[300], fontSize: 11),
            ),
          ),
      ],
    );

    if (widget.isTv) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: TvFocusable(
          key: key,
          normalBackgroundColor: selected ? const Color(0xFF28181D) : const Color(0xFF121218),
          normalBorderColor: selected ? const Color(0xFFFF0033) : Colors.white12,
          focusedBackgroundColor: const Color(0xFF163554),
          focusedBorderColor: Colors.white,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          onTap: () => onSelect(height),
          child: rowContent,
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? const Color(0xFF28181D) : const Color(0xFF121218),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(
            color: selected ? const Color(0xFFFF0033) : Colors.white12,
          ),
        ),
        child: InkWell(
          key: key,
          borderRadius: BorderRadius.circular(8),
          onTap: () => onSelect(height),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: rowContent,
          ),
        ),
      ),
    );
  }

  Widget _buildDiagnosticsCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFF18181F),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.speed_outlined, color: Colors.white70, size: 20),
              SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Player Diagnostics',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Show live codec, hardware decoder, video output pipeline, and dropped frame counts over the video player.',
            style: TextStyle(color: Colors.grey[400], fontSize: 13),
          ),
          const SizedBox(height: 12),
          AnimatedBuilder(
            animation: widget.settingsService,
            builder: (_, _) {
              final enabled = widget.settingsService.showPlayerDiagnostics;
              final toggleRow = Semantics(
                toggled: enabled,
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'On-screen diagnostics overlay',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                    IgnorePointer(
                      child: Switch(
                        value: enabled,
                        activeThumbColor: const Color(0xFFFF0033),
                        onChanged: (_) {},
                      ),
                    ),
                  ],
                ),
              );

              if (widget.isTv) {
                return TvFocusable(
                  key: const Key('settings_show_diagnostics_toggle'),
                  normalBackgroundColor: const Color(0xFF121218),
                  normalBorderColor: enabled ? const Color(0xFFFF0033) : Colors.white12,
                  focusedBackgroundColor: const Color(0xFF163554),
                  focusedBorderColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  onTap: () => widget.settingsService.setShowPlayerDiagnostics(!enabled),
                  child: toggleRow,
                );
              }

              return Material(
                color: const Color(0xFF121218),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                  side: BorderSide(
                    color: enabled ? const Color(0xFFFF0033) : Colors.white12,
                  ),
                ),
                child: InkWell(
                  key: const Key('settings_show_diagnostics_toggle'),
                  borderRadius: BorderRadius.circular(8),
                  onTap: () => widget.settingsService.setShowPlayerDiagnostics(!enabled),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    child: toggleRow,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
