import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';

class _NoopMediaBridge extends MediaServiceBridge {
  _NoopMediaBridge() : super(enabledOverride: false);
  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}
  @override
  Future<void> stop() async {}
}

class _FakeBackend implements PlayerBackend {
  final _p = StreamController<bool>.broadcast();
  final _pos = StreamController<Duration>.broadcast();
  final _d = StreamController<Duration>.broadcast();
  final _b = StreamController<bool>.broadcast();
  final _e = StreamController<String>.broadcast();
  @override
  bool get isPlaying => false;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 120);
  @override
  Stream<bool> get playingStream => _p.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration> get durationStream => _d.stream;
  @override
  Stream<bool> get bufferingStream => _b.stream;
  @override
  Stream<String> get errorStream => _e.stream;
  @override
  Future<void> setProperty(String key, String value) async {}
  @override
  Future<void> open(String url, {Duration? start}) async {
    _d.add(duration);
    _pos.add(Duration.zero);
  }
  @override
  Future<void> setExternalAudio(String audioUrl) async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> playOrPause() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop() async {}
  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) =>
      const SizedBox.expand();
  @override
  Future<void> dispose() async {
    await _p.close();
    await _pos.close();
    await _d.close();
    await _b.close();
    await _e.close();
  }
}

class _DelayedLikeProxy extends ProxyClient {
  final fetchCompleter = Completer<VideoLikeInfo>();
  final setCompleter = Completer<void>();

  _DelayedLikeProxy()
      : super(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async =>
      const ResolvedStreamData(
        youtubeId: 'vidInitLiked',
        isLive: false,
        durationSeconds: 120,
        title: 'Liked Video',
        channel: 'Chan',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        videoStreams: [VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/137')],
        audioUrl: 'http://p/140',
      );

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async =>
      const [];

  @override
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) => fetchCompleter.future;

  @override
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) => setCompleter.future;
}

void main() {
  testWidgets('early tap before initial GET resolves still rolls back to server liked status on POST error',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _DelayedLikeProxy();
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: const RecommendedVideo(
            id: 'vidInitLiked',
            title: 'Liked Video',
            channel: 'Chan',
            channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
            thumbnailUrl: '',
            durationSeconds: 120,
            durationText: '2:00',
          ),
          proxyClient: proxy,
          isTv: false,
          playerBackend: _FakeBackend(),
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final likeBtn = find.byKey(const Key('portrait_like_button'));
    final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));

    // User taps Dislike before initial GET resolves.
    await tester.tap(dislikeBtn);
    await tester.pump();

    // Initial GET resolves revealing the video is ALREADY LIKED on YouTube!
    proxy.fetchCompleter.complete(const VideoLikeInfo(
      videoId: 'vidInitLiked',
      status: VideoLikeStatus.like,
      likeCountText: '19',
      likedCountText: '20',
      authenticated: true,
    ));
    await tester.pumpAndSettle();

    // Dislike POST fails -> must roll back to server's actual 'like' (with count '20'), NOT 'none'!
    proxy.setCompleter.completeError(const ProxyHttpException(503, 'offline'));
    await tester.pumpAndSettle();

    expect(find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_rounded)), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
  });
}
