import 'package:flutter/material.dart';
import '../services/proxy_client.dart';

class ServerSettingsDialog extends StatefulWidget {
  final ProxyClient proxyClient;

  const ServerSettingsDialog({super.key, required this.proxyClient});

  static Future<bool?> show(BuildContext context, ProxyClient proxyClient) {
    return showDialog<bool>(
      context: context,
      builder: (_) => ServerSettingsDialog(proxyClient: proxyClient),
    );
  }

  @override
  State<ServerSettingsDialog> createState() => _ServerSettingsDialogState();
}

class _ServerSettingsDialogState extends State<ServerSettingsDialog> {
  late final TextEditingController _controller;
  bool _busy = false;
  String? _statusMessage;
  bool? _statusOk;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.proxyClient.baseUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _autoDiscover() async {
    setState(() {
      _busy = true;
      _statusMessage = 'Scanning LAN (UDP 8091)...';
      _statusOk = null;
    });
    final found = await widget.proxyClient.discoverOnLan();
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (found != null) {
        _controller.text = found;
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
    await widget.proxyClient.setBaseUrl(_controller.text);
    final ok = await widget.proxyClient.checkHealth();
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _statusMessage = 'Could not reach ${widget.proxyClient.baseUrl}/health';
        _statusOk = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: const Color(0xFF1C1C22),
      title: const Text('Proxy Server Settings', style: TextStyle(color: Colors.white)),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter the Myou proxy URL running on your Linux host:',
              style: TextStyle(color: Colors.grey[300], fontSize: 13),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              enabled: !_busy,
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
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        OutlinedButton.icon(
          onPressed: _busy ? null : _autoDiscover,
          icon: const Icon(Icons.wifi_find, size: 18),
          label: const Text('Auto-Discover'),
        ),
        ElevatedButton(
          onPressed: _busy ? null : _saveAndTest,
          style: ElevatedButton.styleFrom(
            backgroundColor: const Color(0xFFFF0033),
            foregroundColor: Colors.white,
          ),
          child: _busy
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Save & Test'),
        ),
      ],
    );
  }
}
