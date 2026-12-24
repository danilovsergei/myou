import 'package:myou_client/services/media_service_bridge.dart';

/// Shared no-op [MediaServiceBridge] for client widget/unit tests.
class NoopMediaServiceBridge extends MediaServiceBridge {
  NoopMediaServiceBridge() : super(enabledOverride: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> stop() async {}
}
