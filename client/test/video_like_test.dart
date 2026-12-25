import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

class _VideoLikeProxyClient extends FakeProxyClient {
  final ResolvedStreamData resolved;
  VideoLikeInfo likeInfoToReturn;
  Completer<VideoLikeInfo>? fetchCompleter;
  final bool queueSetCompleters;
  final List<Completer<void>> setCompleters = [];
  int fetchLikeCalls = 0;
  final List<({String videoId, VideoLikeStatus status})> setLikeCalls = [];
  Exception? setLikeError;

  _VideoLikeProxyClient({
    required this.resolved,
    this.likeInfoToReturn = const VideoLikeInfo(videoId: ''),
    this.fetchCompleter,
    this.queueSetCompleters = false,
  });

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async => const [];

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
    if (queueSetCompleters) {
      final c = Completer<void>();
      setCompleters.add(c);
      return c.future;
    }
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
      await expectLater(
        () => client.fetchVideoLikeStatus('dQw4w9WgXcQ'),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
      await expectLater(
        () => client.setVideoLikeStatus('dQw4w9WgXcQ', VideoLikeStatus.like),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });
  });

  group('PlayerScreen portrait Like | Dislike pill', () {
    testWidgets('renders below channel row, toggles like/dislike, and rolls back on error', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _VideoLikeProxyClient(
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
          home: PlayerEnvironment(
            backendFactory: () => FakePlayerBackend(currentDuration: const Duration(seconds: 300)),
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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
      expect(
        find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_rounded)),
        findsOneWidget,
      );

      // Tap Dislike: like -> dislike (shows 41 & filled thumb_down).
      await tester.tap(dislikeBtn);
      await tester.pumpAndSettle();
      expect(proxy.setLikeCalls.last.status, VideoLikeStatus.dislike);
      expect(find.text('41'), findsOneWidget);
      expect(
        find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_rounded)),
        findsOneWidget,
      );

      // Tap Dislike again: dislike -> none.
      await tester.tap(dislikeBtn);
      await tester.pumpAndSettle();
      expect(proxy.setLikeCalls.last.status, VideoLikeStatus.none);
      expect(
        find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_outlined)),
        findsOneWidget,
      );

      // Error rolls back optimistic change and shows SnackBar.
      proxy.setLikeError = const ProxyHttpException(503, 'not logged in');
      await tester.tap(likeBtn);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_outlined)),
        findsOneWidget,
      );
      expect(find.textContaining('not logged in'), findsOneWidget);
    });

    testWidgets('late fetchVideoLikeStatus does not overwrite an earlier user tap', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final completer = Completer<VideoLikeInfo>();
      final proxy = _VideoLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      )..fetchCompleter = completer;
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => FakePlayerBackend(currentDuration: const Duration(seconds: 300)),
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: proxy, isTv: false),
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
      completer.complete(
        const VideoLikeInfo(
          videoId: 'dQw4w9WgXcQ',
          status: VideoLikeStatus.none,
          likeCountText: '10',
          likedCountText: '11',
          authenticated: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('portrait_like_button')),
          matching: find.byIcon(Icons.thumb_up_rounded),
        ),
        findsOneWidget,
      );
    });

    testWidgets('hidden on phone landscape', (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final phoneProxy = _VideoLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      );
      addTearDown(phoneProxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => FakePlayerBackend(currentDuration: const Duration(seconds: 300)),
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: phoneProxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_like_button')), findsNothing);
      expect(find.byKey(const Key('portrait_dislike_button')), findsNothing);
    });

    testWidgets('hidden on Google TV and skips initial like fetch', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final tvProxy = _VideoLikeProxyClient(
        resolved: resolvedVod,
        likeInfoToReturn: const VideoLikeInfo(videoId: 'dQw4w9WgXcQ'),
      );
      addTearDown(tvProxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => FakePlayerBackend(currentDuration: const Duration(seconds: 300)),
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: sampleVideo, proxyClient: tvProxy, isTv: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_like_button')), findsNothing);
      expect(find.byKey(const Key('portrait_dislike_button')), findsNothing);
      expect(tvProxy.fetchLikeCalls, 0);
    });
  });

  group('like status race safety and rollback', () {
    testWidgets(
      'early tap before initial GET resolves still rolls back to server liked status on POST error',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final proxy = _VideoLikeProxyClient(
          resolved: const ResolvedStreamData(
            youtubeId: 'vidInitLiked',
            isLive: false,
            durationSeconds: 120,
            title: 'Liked Video',
            channel: 'Chan',
            channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
            videoStreams: [VideoStreamOption(height: 1080, formatId: '137', url: 'http://p/137')],
            audioUrl: 'http://p/140',
          ),
          fetchCompleter: Completer<VideoLikeInfo>(),
          queueSetCompleters: true,
        );
        final backend = FakePlayerBackend();
        addTearDown(proxy.dispose);
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(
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
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final likeBtn = find.byKey(const Key('portrait_like_button'));
        final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));

        await tester.tap(dislikeBtn);
        await tester.pump();

        proxy.fetchCompleter!.complete(
          const VideoLikeInfo(
            videoId: 'vidInitLiked',
            status: VideoLikeStatus.like,
            likeCountText: '19',
            likedCountText: '20',
            authenticated: true,
          ),
        );
        await tester.pumpAndSettle();

        proxy.setCompleters.single.completeError(const ProxyHttpException(503, 'offline'));
        await tester.pumpAndSettle();

        expect(
          find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_rounded)),
          findsOneWidget,
        );
        expect(find.text('20'), findsOneWidget);
      },
    );

    Future<_VideoLikeProxyClient> pumpRacePlayer(WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const raceVideo = RecommendedVideo(
        id: 'vidRace123',
        title: 'Race Video',
        channel: 'Channel',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        thumbnailUrl: '',
        durationSeconds: 300,
        durationText: '5:00',
      );
      const resolvedRaceVideo = ResolvedStreamData(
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
      final proxy = _VideoLikeProxyClient(
        resolved: resolvedRaceVideo,
        fetchCompleter: Completer<VideoLikeInfo>(),
        queueSetCompleters: true,
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => FakePlayerBackend(currentDuration: const Duration(seconds: 300)),
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: raceVideo, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return proxy;
    }

    testWidgets('merges counts when initial GET resolves after user tap', (tester) async {
      final proxy = await pumpRacePlayer(tester);
      final likeBtn = find.byKey(const Key('portrait_like_button'));
      final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));

      await tester.tap(likeBtn);
      await tester.pump();
      await tester.tap(dislikeBtn);
      await tester.pump();

      proxy.fetchCompleter!.complete(
        const VideoLikeInfo(
          videoId: 'vidRace123',
          status: VideoLikeStatus.none,
          likeCountText: '99',
          likedCountText: '100',
          authenticated: true,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('99'), findsOneWidget);
      expect(
        find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_rounded)),
        findsOneWidget,
      );
    });

    testWidgets('rapid double-failure rolls back to confirmed none', (tester) async {
      final proxy = await pumpRacePlayer(tester);
      final likeBtn = find.byKey(const Key('portrait_like_button'));
      final dislikeBtn = find.byKey(const Key('portrait_dislike_button'));

      await tester.tap(likeBtn);
      await tester.pump();
      await tester.tap(dislikeBtn);
      await tester.pump();
      proxy.fetchCompleter!.complete(
        const VideoLikeInfo(
          videoId: 'vidRace123',
          status: VideoLikeStatus.none,
          likeCountText: '99',
          likedCountText: '100',
          authenticated: true,
        ),
      );
      await tester.pumpAndSettle();

      proxy.setCompleters[0].completeError(const ProxyHttpException(503, 'fail 1'));
      await tester.pumpAndSettle();
      proxy.setCompleters[1].completeError(const ProxyHttpException(503, 'fail 2'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: likeBtn, matching: find.byIcon(Icons.thumb_up_outlined)),
        findsOneWidget,
      );
      expect(
        find.descendant(of: dislikeBtn, matching: find.byIcon(Icons.thumb_down_outlined)),
        findsOneWidget,
      );
    });
  });
}
