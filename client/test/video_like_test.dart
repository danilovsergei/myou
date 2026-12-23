import 'dart:async';
import 'dart:convert';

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

class _FakeLikeProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;
  VideoLikeInfo likeInfoToReturn;
  Completer<VideoLikeInfo>? fetchCompleter;
  int fetchLikeCalls = 0;
  final List<({String videoId, VideoLikeStatus status})> setLikeCalls = [];
  Object? setLikeError;

  _FakeLikeProxyClient({
    required this.resolved,
    required this.likeInfoToReturn,
  }) : super(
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
  Future<VideoLikeInfo> fetchVideoLikeStatus(String videoId) async {
    fetchLikeCalls++;
    final completer = fetchCompleter;
    if (completer != null) return completer.future;
    return likeInfoToReturn;
  }

  @override
  Future<void> setVideoLikeStatus(String videoId, VideoLikeStatus status) async {
    setLikeCalls.add((videoId: videoId, status: status));
    final err = setLikeError;
    if (err != null) throw err;
  }
}

void main() {
  const sampleVideo = RecommendedVideo(
    id: 'dQw4w9WgXcQ',
    title: 'Sample Video',
    channel: 'Sample Channel',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    thumbnailUrl: '',
    durationSeconds: 300,
    durationText: '5:00',
  );

  const resolvedVod = ResolvedStreamData(
    youtubeId: 'dQw4w9WgXcQ',
    isLive: false,
    durationSeconds: 300,
    title: 'Sample Video',
    channel: 'Sample Channel',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    description: 'Description',
    uploadDate: '20261201',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/137'),
    ],
    audioUrl: 'http://proxy/stream/140',
  );

  group('VideoLikeInfo', () {
    test('parses fields, switches count for liked state, and defaults on empty JSON', () {
      final info = VideoLikeInfo.fromJson({
        'videoId': 'vid1',
        'status': 'like',
        'likeCountText': '41',
        'likedCountText': '42',
        'authenticated': true,
      });
      expect(info.status, VideoLikeStatus.like);
      expect(info.displayLikeCount, '42');
      expect(info.copyWith(status: VideoLikeStatus.none).displayLikeCount, '41');
      expect(info.copyWith(status: VideoLikeStatus.dislike).displayLikeCount, '41');
      expect(info.authenticated, isTrue);

      final empty = VideoLikeInfo.fromJson(const {});
      expect(empty.status, VideoLikeStatus.none);
      expect(empty.displayLikeCount, '');
      expect(empty.authenticated, isFalse);
    });
  });

  group('ProxyClient video like methods', () {
    test('GETs and POSTs /api/video/<id>/like and throws ProxyHttpException on non-2xx', () async {
      final calls = <({String method, String path, String body})>[];
      var statusCode = 200;
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          calls.add((method: req.method, path: req.url.path, body: req.body));
          if (statusCode != 200) {
            return http.Response('{"error":"auth required"}', statusCode);
          }
          if (req.method == 'GET') {
            return http.Response(
              jsonEncode({
                'videoId': 'dQw4w9WgXcQ',
                'status': 'dislike',
                'likeCountText': '19M',
                'likedCountText': '19M',
                'authenticated': true,
              }),
              200,
            );
          }
          return http.Response('{"status":"like"}', 200);
        }),
      );
      addTearDown(client.dispose);

      final fetched = await client.fetchVideoLikeStatus('dQw4w9WgXcQ');
      expect(calls.last.method, 'GET');
      expect(calls.last.path, '/api/video/dQw4w9WgXcQ/like');
      expect(fetched.status, VideoLikeStatus.dislike);
      expect(fetched.displayLikeCount, '19M');

      await client.setVideoLikeStatus('dQw4w9WgXcQ', VideoLikeStatus.like);
      expect(calls.last.method, 'POST');
      expect(calls.last.path, '/api/video/dQw4w9WgXcQ/like');
      expect(jsonDecode(calls.last.body), {'status': 'like'});

      statusCode = 503;
      expect(
        () => client.fetchVideoLikeStatus('dQw4w9WgXcQ'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
      expect(
        () => client.setVideoLikeStatus('dQw4w9WgXcQ', VideoLikeStatus.like),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });
  });

  group('PlayerScreen portrait Like | Dislike pill', () {
    testWidgets('renders below channel row, toggles like/dislike, rolls back on error, ignores late fetch',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(
          videoId: 'dQw4w9WgXcQ',
          status: VideoLikeStatus.none,
          likeCountText: '41',
          likedCountText: '42',
          authenticated: true,
        ),
      );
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

      final channelBtn = find.byKey(const Key('portrait_channel_button'));
      final likeBtn = find.byKey(const Key('portrait_like_button'));
      final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));
      expect(likeBtn, findsOneWidget);
      expect(dislikeBtn, findsOneWidget);
      expect(tester.getCenter(likeBtn).dy, greaterThan(tester.getCenter(channelBtn).dy));
      expect(find.text('41'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Tap Like: none -> like (shows 42 & filled thumb_up).
      await tester.tap(likeBtn);
      await tester.pumpAndSettle();
      expect(proxy.setLikeCalls.last.status, VideoLikeStatus.like);
      expect(find.text('42'), findsOneWidget);
      expect(find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_rounded)), findsOneWidget);

      // Tap Dislike: like -> dislike (shows 41 & filled thumb_down).
      await tester.tap(dislikeBtn);
      await tester.pumpAndSettle();
      expect(proxy.setLikeCalls.last.status, VideoLikeStatus.dislike);
      expect(find.text('41'), findsOneWidget);
      expect(find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_rounded)), findsOneWidget);

      // Tap Dislike again: dislike -> none.
      await tester.tap(dislikeBtn);
      await tester.pumpAndSettle();
      expect(proxy.setLikeCalls.last.status, VideoLikeStatus.none);
      expect(find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_outlined)), findsOneWidget);

      // Error rolls back optimistic change and shows SnackBar.
      proxy.setLikeError = const ProxyHttpException(503, 'not logged in');
      await tester.tap(likeBtn);
      await tester.pumpAndSettle();
      expect(find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_outlined)), findsOneWidget);
      expect(find.textContaining('not logged in'), findsOneWidget);
    });

    testWidgets('late fetchVideoLikeStatus does not overwrite an earlier user tap', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final completer = Completer<VideoLikeInfo>();
      final proxy = _FakeLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      )..fetchCompleter = completer;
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

      await tester.tap(find.byKey(const Key('portrait_like_button')));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('portrait_like_button')),
          matching: find.byIcon(Icons.thumb_up_rounded),
        ),
        findsOneWidget,
      );

      // Resolve stale initial GET with 'none' — must NOT clobber user's 'like'.
      completer.complete(const VideoLikeInfo(
        videoId: 'dQw4w9WgXcQ',
        status: VideoLikeStatus.none,
        likeCountText: '10',
        likedCountText: '11',
        authenticated: true,
      ));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('portrait_like_button')),
          matching: find.byIcon(Icons.thumb_up_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('hidden on phone landscape and Google TV (TV skips fetch)', (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final phoneProxy = _FakeLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      );
      addTearDown(phoneProxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: phoneProxy,
            isTv: false,
            playerBackend: _FakePlayerBackend(),
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_like_button')), findsNothing);
      expect(find.byKey(const Key('portrait_dislike_button')), findsNothing);

      tester.view.physicalSize = const Size(1280, 720);
      final tvProxy = _FakeLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      );
      addTearDown(tvProxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          key: const ValueKey('tv_player'),
          home: PlayerScreen(
            video: sampleVideo,
            proxyClient: tvProxy,
            isTv: true,
            playerBackend: _FakePlayerBackend(),
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_like_button')), findsNothing);
      expect(find.byKey(const Key('portrait_dislike_button')), findsNothing);
      expect(tvProxy.fetchLikeCalls, 0);
    });
  });
}
