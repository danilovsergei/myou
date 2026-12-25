import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

const MethodChannel _externalLinkChannel = MethodChannel('myou/device');
final RegExp _dotsOnlyRe = RegExp(r'^\.+$');

/// Returns true when [rawUrl] is an `http` or `https` URL with a valid non-dot host.
bool isAllowedHttpUrl(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  if (scheme != 'http' && scheme != 'https') return false;
  final host = uri.host.trim();
  if (host.isEmpty || _dotsOnlyRe.hasMatch(host)) return false;
  return true;
}

String _safeLogUrl(String rawUrl) {
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null || uri.scheme.isEmpty || uri.host.isEmpty) return '<invalid-url>';
  return '${uri.scheme}://${uri.host}';
}

/// Opens [rawUrl] in the system browser (bypassing Myou's own intent filters on Android).
Future<void> openExternalUrl(String rawUrl) async {
  final trimmed = rawUrl.trim();
  if (!isAllowedHttpUrl(trimmed)) {
    throw ArgumentError('Only valid http/https URLs are supported', 'rawUrl');
  }
  final normalized = Uri.parse(trimmed).toString();
  LogService.instance.log('[LINK] Opening ${_safeLogUrl(normalized)}');
  await _externalLinkChannel.invokeMethod<bool>('openUrl', {'url': normalized});
}

/// Opens [rawUrl] and displays a SnackBar if launching the browser fails.
Future<void> openExternalUrlWithFeedback(BuildContext context, String rawUrl) async {
  try {
    await openExternalUrl(rawUrl);
  } catch (e) {
    LogService.instance.log('[LINK] Failed to open ${_safeLogUrl(rawUrl)}: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Failed to open link: $e')));
    }
  }
}
