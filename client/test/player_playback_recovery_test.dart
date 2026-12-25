import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';
import 'package:myou_client/player/player_playback_session.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_player_session_host.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Loading cover', () {
    const video = RecommendedVideo(
      id: 'vid123',
      title: 'Cover Test Video',
      channel: 'Test Channel',
      thumbnailUrl: 'https://i.ytimg.com/vi/vid123/hqdefault.jpg',
      durationSeconds: 120,
      durationText: '2:00',
    );

    const resolved = ResolvedStreamData(
      youtubeId: 'vid123',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 1080,
          formatId: '137',
          url: 'http://proxy/stream/vid123?itag=137',
        ),
        VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid123?itag=136'),
      ],
      audioUrl: 'http://proxy/stream/vid123?itag=140',
    );

    test(
      'MediaKitPlayerBackend.isFirstFrameLog matches mpv first-frame and restart-complete logs',
      () {
        expect(
          MediaKitPlayerBackend.isFirstFrameLog('cplayer', 'first video frame after restart shown'),
          isTrue,
        );
        expect(
          MediaKitPlayerBackend.isFirstFrameLog(
            'cplayer',
            'playback restart complete @ 0.000000, audio=playing, video=playing',
          ),
          isTrue,
        );
        expect(
          MediaKitPlayerBackend.isFirstFrameLog(
            'cplayer',
            'playback restart complete @ 0.000000, audio=playing, video=no',
          ),
          isFalse,
        );
        expect(MediaKitPlayerBackend.isFirstFrameLog('vd', 'Opening decoder h264'), isFalse);
        expect(
          MediaKitPlayerBackend.isFirstFrameLog('curl', 'Opening http://127.0.0.1:8090/stream/x'),
          isFalse,
        );
      },
    );

    testWidgets(
      'holds opaque thumbnail loading cover and spinner until first frame renders, then lifts cleanly',
      (tester) async {
        final pending = Completer<ResolvedStreamData>();
        final proxy = FakeProxyClient(onResolve: (_, _) => pending.future);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);
        expect(find.byKey(const Key('player_loading_thumbnail')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byKey(const Key('player_play_pause_button')), findsNothing);

        pending.complete(resolved);
        await tester.pump();
        await tester.pump();

        // open() & play() finished, but first frame has not rendered yet -> cover stays up
        expect(backend.isPlaying, isTrue);
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byKey(const Key('player_play_pause_button')), findsNothing);

        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);

        // Mid-playback seek buffering shows spinner WITHOUT bringing back thumbnail cover
        backend.emitBuffering(true);
        await tester.pump();
        await tester.pump();
        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);

        backend.emitBuffering(false);
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      're-shows loading thumbnail cover on quality switch until new stream renders first frame',
      (tester) async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);

        await tester.tap(find.byKey(const Key('player_quality_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('720p'));
        await tester.pump();

        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      },
    );

    testWidgets(
      'clears loading thumbnail cover via position-advance fallback when firstFrameStream does not emit',
      (tester) async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        backend.emitPosition(Duration.zero);
        backend.emitPosition(const Duration(milliseconds: 120));
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
      },
    );

    testWidgets(
      'hides loading cover and shows opaque error overlay when fatal open error persists',
      (tester) async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 20)),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();

        backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
        await tester.pump(const Duration(milliseconds: 40));
        await tester.pump();

        backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Retry'), findsOneWidget);
      },
    );

    testWidgets(
      'ignores pre-seek position jump on quality switch and clears only after advancing past startAt',
      (tester) async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.emitFirstFrame(true);
        backend.emitPosition(const Duration(seconds: 30));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('player_quality_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('720p'));
        await tester.pump();
        await tester.pump();

        // Jumping from stale 0s -> startAt (30s) must NOT lift cover before advancing past 30s
        backend.emitPosition(Duration.zero);
        backend.emitPosition(const Duration(seconds: 30));
        await tester.pump();
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        backend.emitPosition(const Duration(seconds: 30, milliseconds: 120));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      },
    );
  });

  group('Error recovery', () {
    const video = RecommendedVideo(
      id: 'vid123',
      title: 'Recovery Test Video',
      channel: 'Test Channel',
      thumbnailUrl: '',
      durationSeconds: 120,
      durationText: '2:00',
    );

    const resolved = ResolvedStreamData(
      youtubeId: 'vid123',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 1080,
          formatId: '137',
          url: 'http://proxy/stream/vid123?itag=137',
        ),
      ],
      audioUrl: 'http://proxy/stream/vid123?itag=140',
    );

    testWidgets('auto-retries once on fatal mpv open error and recovers without spinner', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 30)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(backend.openCalls, 1);

      backend.emitBuffering(true);
      backend.emitError('Failed to open http://proxy/stream/vid123?itag=140.');
      backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
      await tester.pump();

      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();

      expect(backend.openCalls, 2);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets(
      'surfaces error overlay and clears spinner when fatal mpv open error persists after auto-retry',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 30)),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        backend.emitBuffering(true);
        backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
        await tester.pump();

        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(backend.openCalls, 2);

        // Second failure after auto-retry should stop spinning and present error UI
        backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
        await tester.pumpAndSettle();

        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.textContaining('Failed to open'), findsOneWidget);
        expect(find.text('Retry'), findsOneWidget);
        expect(find.text('Logs'), findsOneWidget);

        await tester.tap(find.text('Retry'));
        await tester.pumpAndSettle();

        expect(backend.openCalls, 3);
        expect(find.text('Retry'), findsNothing);
      },
    );

    testWidgets('ignores non-fatal decoder warnings while playing', (tester) async {
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 30)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(backend.openCalls, 1);

      backend.emitError('Packet corrupt (stream = 0)');
      await tester.pump(const Duration(milliseconds: 60));

      expect(backend.openCalls, 1);
      expect(find.text('Retry'), findsNothing);
    });

    testWidgets(
      'mid-stream fatal error at position > 1s does not loop infinitely and suppresses stray buffering',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 30)),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Advance position past 1s and fail mid-stream; open() re-emits pos=30s on retry,
        // which must NOT reset _autoRetryCount before playback advances beyond startAt + 2s.
        backend.emitPosition(const Duration(seconds: 30));
        backend.emitBuffering(true);
        backend.emitError('HTTP error 410 Gone');
        await tester.pump();

        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(backend.openCalls, 2);

        // Persistent failure immediately after retry must surface error overlay, not loop
        backend.emitError('Failed to recognize file format.');
        backend.emitBuffering(true);
        await tester.pumpAndSettle();

        expect(backend.openCalls, 2);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(find.text('Retry'), findsOneWidget);
      },
    );

    testWidgets('resets auto-retry budget after genuine playback progress beyond startAt + 2s', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 30)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Consume first auto-retry
      backend.emitError('Failed to open http://proxy/stream/vid123?itag=137.');
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();
      expect(backend.openCalls, 2);

      // Genuine forward playback >= 2s clears retry budget
      backend.emitBuffering(false);
      backend.emitPosition(const Duration(seconds: 5));
      await tester.pump();

      // Next transient fatal error gets another auto-retry
      backend.emitError('HTTP error 403 Forbidden');
      await tester.pump(const Duration(milliseconds: 60));
      await tester.pumpAndSettle();
      expect(backend.openCalls, 3);
      expect(find.text('Retry'), findsNothing);
    });

    test('live retry passes startAt: null even when position advanced', () {
      fakeAsync((async) {
        const liveVideo = RecommendedVideo(
          id: 'liveVid1',
          title: 'Live Stream',
          channel: 'Live Chan',
          thumbnailUrl: '',
          durationSeconds: null,
          durationText: 'LIVE',
          isLive: true,
        );
        const liveResolved = ResolvedStreamData(
          youtubeId: 'liveVid1',
          isLive: true,
          durationSeconds: null,
          audioUrl: '',
          videoStreams: [
            VideoStreamOption(
              height: 720,
              formatId: '95',
              url: 'http://proxy/hls/liveVid1/95.m3u8',
              hasAudio: true,
            ),
          ],
        );
        final proxy = FakeProxyClient.resolving(liveResolved);
        final backend = FakePlayerBackend();
        final coord = PlayerLifecycleCoordinator(
          isAndroid: false,
          backend: backend,
          allowBackgroundAudio: true,
          onSetScreenWakelock: (_) {},
        );
        final position = ValueNotifier<Duration>(const Duration(seconds: 45));
        final tracker = WatchProgressTracker(
          videoId: liveVideo.id,
          duration: Duration.zero,
          isLive: true,
          onReport: ({required videoId, required payload}) async {},
        );
        final session = PlayerPlaybackSession(
          video: liveVideo,
          proxyClient: proxy,
          backend: backend,
          lifecycleCoordinator: coord,
          positionListenable: position,
          watchTracker: tracker,
          timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 20)),
          host: FakePlayerSessionHost(),
        );

        unawaited(session.loadAndPlay());
        async.flushMicrotasks();
        session.handleFatalPlaybackError('Failed to open http://proxy/hls/liveVid1/95.m3u8');
        async.elapse(const Duration(milliseconds: 40));
        async.flushMicrotasks();

        expect(backend.opens.length, 2);
        expect(backend.opens.last.start, isNull);

        session.cancelActiveTimers();
        tracker.dispose();
        position.dispose();
        coord.dispose();
        backend.dispose();
        proxy.dispose();
      });
    });

    test('TV backgrounded during play() pauses and enters deferredResume', () async {
      final playStarted = Completer<void>();
      final playGate = Completer<void>();
      addTearDown(() {
        if (!playGate.isCompleted) playGate.complete();
      });
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = _PlayGatedBackend(playGate.future, onPlayStarted: playStarted);
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: false,
        backend: backend,
        allowBackgroundAudio: false,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);
      final position = ValueNotifier<Duration>(Duration.zero);
      addTearDown(position.dispose);
      final tracker = WatchProgressTracker(
        videoId: video.id,
        duration: const Duration(seconds: 120),
        onReport: ({required videoId, required payload}) async {},
      );
      addTearDown(tracker.dispose);
      final session = PlayerPlaybackSession(
        video: video,
        proxyClient: proxy,
        backend: backend,
        lifecycleCoordinator: coord,
        positionListenable: position,
        watchTracker: tracker,
        timing: const PlayerTiming(),
        host: FakePlayerSessionHost(),
      );
      addTearDown(session.cancelActiveTimers);

      final loadFut = session.loadAndPlay();
      await playStarted.future;
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      playGate.complete();
      await loadFut;

      expect(session.pendingResumePlay, isTrue);
      expect(backend.ops, contains('pause'));
    });

    test('live stream reset cancels in-flight selectPlaybackSpeed mutation', () async {
      final speedStarted = Completer<void>();
      final speedGate = Completer<void>();
      addTearDown(() {
        if (!speedGate.isCompleted) speedGate.complete();
      });
      var calls = 0;
      final proxy = FakeProxyClient(
        onResolve: (_, _) async {
          calls++;
          if (calls == 1) return resolved;
          return const ResolvedStreamData(
            youtubeId: 'live_vid',
            isLive: true,
            durationSeconds: 0,
            videoStreams: [VideoStreamOption(height: 720, formatId: '95', url: 'http://p/95')],
            audioUrl: '',
          );
        },
      );
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend()
        ..onSetProperty = (k, v) async {
          if (k == 'speed' && v == '1.5') {
            if (!speedStarted.isCompleted) speedStarted.complete();
            await speedGate.future;
          }
        };
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: false,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);
      final position = ValueNotifier<Duration>(Duration.zero);
      addTearDown(position.dispose);
      final tracker = WatchProgressTracker(
        videoId: video.id,
        duration: const Duration(seconds: 120),
        onReport: ({required videoId, required payload}) async {},
      );
      addTearDown(tracker.dispose);
      final session = PlayerPlaybackSession(
        video: video,
        proxyClient: proxy,
        backend: backend,
        lifecycleCoordinator: coord,
        positionListenable: position,
        watchTracker: tracker,
        timing: const PlayerTiming(),
        host: FakePlayerSessionHost(),
      );
      addTearDown(session.cancelActiveTimers);

      await session.loadAndPlay();
      final speedFut = session.selectPlaybackSpeed(1.5);
      await speedStarted.future;
      await session.loadAndPlay();
      speedGate.complete();
      await speedFut;

      expect(backend.ops, contains('prop:speed=1.5'));
      expect(session.isLive, isTrue);
      expect(session.playbackSpeed, kDefaultPlaybackSpeed);
    });
  });
}

class _PlayGatedBackend extends FakePlayerBackend {
  final Future<void> _gate;
  final Completer<void>? onPlayStarted;
  _PlayGatedBackend(this._gate, {this.onPlayStarted});

  @override
  Future<void> play() async {
    ops.add('play');
    if (onPlayStarted != null && !onPlayStarted!.isCompleted) onPlayStarted!.complete();
    await _gate;
  }
}
