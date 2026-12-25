import 'package:myou_server/watch_progress_reporter.dart';

/// Shared configurable [WatchSessionExtractor] fake for server tests.
class FakeWatchSessionExtractor implements WatchSessionExtractor {
  final List<String> calls = [];
  Future<YouTubeWatchSession?> Function(String videoId, int callIndex)? handler;

  FakeWatchSessionExtractor({this.handler});

  factory FakeWatchSessionExtractor.withSample() => FakeWatchSessionExtractor(
        handler: (videoId, _) async => sampleWatchSession(videoId: videoId),
      );

  @override
  Future<YouTubeWatchSession?> extractWatchSession(String videoId) async {
    calls.add(videoId);
    if (handler != null) {
      return handler!(videoId, calls.length);
    }
    return sampleWatchSession(videoId: videoId);
  }
}

YouTubeWatchSession sampleWatchSession({
  String videoId = 'abc123',
  String playbackUrl = 'https://s.youtube.com/api/stats/playback?ei=ei1&len=120&docid=abc123',
  String watchtimeUrl = 'https://s.youtube.com/api/stats/watchtime?ei=ei1&len=120&docid=abc123',
  String cookieHeader = 'SID=secret_cookie; SAPISID=secret_sapi',
  String userAgent = 'TestAgent/1.0',
  String cpn = 'CPN1234567890abc',
  double lengthSec = 120,
}) =>
    YouTubeWatchSession(
      videoId: videoId,
      playbackUrl: playbackUrl,
      watchtimeUrl: watchtimeUrl,
      cookieHeader: cookieHeader,
      userAgent: userAgent,
      cpn: cpn,
      lengthSec: lengthSec,
    );
