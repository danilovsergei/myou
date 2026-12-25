import 'package:myou_client/services/media_service_bridge.dart';

/// Shared no-op [MediaServiceBridge] for client widget/unit tests.
class NoopMediaServiceBridge extends MediaServiceBridge {
  NoopMediaServiceBridge() : super(enabled: false);

  @override
  Stream<String> get commands => const Stream<String>.empty();

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> stop() async {}
}

/// Shared recording [MediaServiceBridge] for tests asserting media service calls.
class RecordingMediaServiceBridge extends MediaServiceBridge {
  final List<String> events = [];

  RecordingMediaServiceBridge() : super(enabled: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {
    events.add('startOrUpdate:$title:$channel:$isPlaying');
  }

  @override
  Future<void> stop() async {
    events.add('stop');
  }
}
