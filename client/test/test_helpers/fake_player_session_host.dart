import 'package:myou_client/player/player_playback_session.dart';

class FakePlayerSessionHost implements PlayerSessionHost {
  final List<String> events = [];

  @override
  bool get isSessionActive => true;

  @override
  void notifySessionChanged() {}

  @override
  void onSessionLoadStarted() => events.add('loading');

  @override
  void onSessionPlaybackReady() => events.add('ready');

  @override
  void onSessionLoadFailed() => events.add('error');

  @override
  void onSessionControlInteraction() => events.add('control');
}
