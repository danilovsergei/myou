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

class _FakePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();
  bool _playing = false;

  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 300);
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufCtrl.stream;
  @override
  Stream<String> get errorStream => _errCtrl.stream;

  @override
  Future<void> setProperty(String key, String value) async {}
  @override
  Future<void> open(String url, {Duration? start}) async {
    _durCtrl.add(duration);
    _posCtrl.add(Duration.zero);
  }
  @override
  Future<void> setExternalAudio(String audioUrl) async {}
  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }
  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }
  @override
  Future<void> playOrPause() async => _playing ? pause() : play();
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop() async {
    _playing = false;
    _playingCtrl.add(false);
  }
  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) =>
      const SizedBox.expand();
  @override
  Future<void> dispose() async {
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
  }
}

class _RaceLikeProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;
  final Completer<VideoLikeInfo> fetchCompleter = Completer<VideoLikeInfo>();
  final List<Completer<void>> setCompleters = [];

  _RaceLikeProxyClient(this.resolved)
      : super(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;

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
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) {
    final c = Completer<void>();
    setCompleters.add(c);
    return c.future;
  }
}

void main() {
  const sampleVideo = RecommendedVideo(
    id: 'vidRace123',
    title: 'Race Video',
    channel: 'Channel',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    thumbnailUrl: '',
    durationSeconds: 300,
    durationText: '5:00',
  );

  const resolvedVod = ResolvedStreamData(
    youtubeId: 'vidRace123',
    isLive: false,
    durationSeconds: 300,
    title: 'Race Video',
    channel: 'Channel',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    description: 'Desc',
    uploadDate: '20261201',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/137'),
    ],
    audioUrl: 'http://proxy/stream/140',
  );

  testWidgets('merges counts when initial GET resolves after user tap, and rapid double-failure rolls back to confirmed none',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final proxy = _RaceLikeProxyClient(resolvedVod);
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: sampleVideo,
          proxyClient: proxy,
          isTv: false,
          playerBackend: _FakePlayerBackend(),
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final likeBtn = find.byKey(const Key('portrait_like_button'));
    final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));

    // Rapid taps before initial GET returns: Like then Dislike.
    await tester.tap(likeBtn);
    await tester.pump();
    await tester.tap(dislikeBtn);
    await tester.pump();

    // Initial GET resolves with server status=none and counts 99/100.
    // Must merge counts while keeping optimistic Dislike status!
    proxy.fetchCompleter.complete(const VideoLikeInfo(
      videoId: 'vidRace123',
      status: VideoLikeStatus.none,
      likeCountText: '99',
      likedCountText: '100',
      authenticated: true,
    ));
    await tester.pumpAndSettle();
    expect(find.text('99'), findsOneWidget);
    expect(find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_rounded)), findsOneWidget);

    // Fail BOTH queued POSTs -> must roll back to confirmed 'none' (NOT failed intermediate 'like'!).
    proxy.setCompleters[0].completeError(const ProxyHttpException(503, 'fail 1'));
    await tester.pumpAndSettle();
    proxy.setCompleters[1].completeError(const ProxyHttpException(503, 'fail 2'));
    await tester.pumpAndSettle();

    expect(find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_outlined)), findsOneWidget);
    expect(find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_outlined)), findsOneWidget);
  });
}
