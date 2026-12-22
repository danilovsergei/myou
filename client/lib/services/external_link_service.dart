import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'log_service.dart';

typedef OpenUrlFn = Future<void> Function(String url);

/// Opens external HTTP/HTTPS links via the Android native `myou/device` channel.
class ExternalLinkService {
  static const MethodChannel _deviceChannel = MethodChannel('myou/device');
  static final RegExp _dotsOnlyRe = RegExp(r'^\.+$');

  @visibleForTesting
  static OpenUrlFn? debugOpenUrlOverride;

  /// Returns true when [rawUrl] is an `http` or `https` URL with a valid non-dot host.
  static bool isAllowedHttpUrl(String rawUrl) {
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

  /// Opens [rawUrl] in the system browser (bypassing Myou's own intent filters on Android).
  static Future<void> openUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (!isAllowedHttpUrl(trimmed)) {
      throw ArgumentError.value(rawUrl, 'rawUrl', 'Only valid http/https URLs are supported');
    }
    final normalized = Uri.parse(trimmed).toString();
    LogService.instance.log('[LINK] Opening $normalized');

    final override = debugOpenUrlOverride;
    if (override != null) {
      await override(normalized);
      return;
    }

    await _deviceChannel.invokeMethod<bool>('openUrl', {'url': normalized});
  }

  /// Opens [rawUrl] and displays a SnackBar if launching the browser fails.
  static Future<void> openUrlWithFeedback(BuildContext context, String rawUrl) async {
    try {
      await openUrl(rawUrl);
    } catch (e) {
      LogService.instance.log('[LINK] Failed to open $rawUrl: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to open link: $e')),
        );
      }
    }
  }
}
