import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_controller.dart';
import 'package:myou_client/player/player_state.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

class _FailingPlayerBackend extends FakePlayerBackend {
  bool throwOnPlay = false;
  bool throwOnPause = false;
  bool throwOnPlayOrPause = false;
  bool throwOnGetProperty = false;
  Completer<void>? stopGate;
  int playOrPauseCalls = 0;
  int getPropertyCalls = 0;
  int pauseCalls = 0;

  @override
  Future<String?> getProperty(String key) async {
    getPropertyCalls++;
    if (throwOnGetProperty) throw StateError('mpv disposed');
    return super.getProperty(key);
  }

  @override
  Future<void> play() async {
    if (throwOnPlay) {
      ops.add('play');
      throw StateError('play failed');
    }
    await super.play();
  }

  @override
  Future<void> pause() async {
    pauseCalls++;
    if (throwOnPause) {
      ops.add('pause');
      throw StateError('pause failed');
    }
    await super.pause();
  }

  @override
  Future<void> playOrPause() async {
    playOrPauseCalls++;
    if (throwOnPlayOrPause) throw StateError('toggle failed');
    await super.playOrPause();
  }

  @override
  Future<void> stop() async {
    if (stopGate != null) await stopGate!.future;
    await super.stop();
  }
}

void main() {
  const sampleVideo = RecommendedVideo(
    id: 'ctrl_vid_1',
    title: 'Initial Title',
    channel: 'Initial Channel',
    channelId: 'UCinit00000000000000000',
    thumbnailUrl: '',
    durationSeconds: 180,
    durationText: '3:00',
  );

  const sampleResolved = ResolvedStreamData(
    youtubeId: 'ctrl_vid_1',
    isLive: false,
    durationSeconds: 180,
    title: 'Resolved Title',
    channel: 'Resolved Channel',
    channelId: 'UCres000000000000000000',
    description: 'Description',
    uploadDate: '20261220',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/137'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/136'),
    ],
    audioTracks: [
      AudioTrackOption(
        formatId: '140-en',
        url: 'http://proxy/140-en',
        language: 'en',
        label: 'English',
        isOriginal: true,
      ),
      AudioTrackOption(
        formatId: '140-es',
        url: 'http://proxy/140-es',
        language: 'es',
        label: 'Spanish',
      ),
    ],
    audioUrl: 'http://proxy/140-en',
  );

  PlayerController makeController({
    required FakeProxyClient proxy,
    required FakePlayerBackend backend,
    MediaServiceBridge? mediaServiceBridge,
    VoidCallback? onExitRequested,
    void Function(String message)? onShowMessage,
    PlayerTiming timing = const PlayerTiming(),
    bool isTv = false,
    Duration? initialPosition,
    Future<void> Function(bool enabled)? onSetWakelock,
    RecommendedVideo? video,
  }) {
    final ctrl = PlayerController(
      video: video ?? sampleVideo,
      proxyClient: proxy,
      isTv: isTv,
      initialPosition: initialPosition,
      playerBackend: backend,
      mediaServiceBridge: mediaServiceBridge ?? NoopMediaServiceBridge(),
      isAndroid: false,
      timing: timing,
      onShowMessage: onShowMessage,
      onExitRequested: onExitRequested,
      onSetWakelock: onSetWakelock,
    );
    addTearDown(() async {
      ctrl.dispose();
      await backend.dispose();
    });
    return ctrl;
  }

  test('constructor performs no I/O until start() is called', () {
    var resolveCalls = 0;
    final proxy = FakeProxyClient(
      onResolve: (_, _) async {
        resolveCalls++;
        return sampleResolved;
      },
    );
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    expect(ctrl.session.loading, isTrue);
    expect(resolveCalls, 0);
    expect(backend.openCalls, 0);
  });

  test('start() resolves streams, updates metadata, and notifies listeners', () async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    var notifications = 0;
    ctrl.addListener(() => notifications++);
    ctrl.start();
    await pumpEventQueue();

    expect(ctrl.session.loading, isFalse);
    expect(ctrl.isPlaying, isTrue);
    expect(ctrl.session.title, 'Resolved Title');
    expect(ctrl.session.channel, 'Resolved Channel');
    expect(ctrl.session.selectedStream?.formatId, '137');
    expect(ctrl.session.selectedAudioTrack?.formatId, '140-en');
    expect(backend.openCalls, 1);
    expect(notifications, greaterThan(0));
  });

  test('selectQuality, selectAudioTrack, and selectPlaybackSpeed roll back on error', () async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    ctrl.start();
    await pumpEventQueue();

    await ctrl.session.selectQuality(sampleResolved.videoStreams[1]);
    expect(ctrl.session.selectedStream?.formatId, '136');

    backend.throwOnNextExternalAudio = true;
    await ctrl.session.selectAudioTrack(sampleResolved.audioTracks[1]);
    expect(ctrl.session.selectedAudioTrack?.formatId, '140-en');

    await ctrl.session.selectAudioTrack(sampleResolved.audioTracks[1]);
    expect(ctrl.session.selectedAudioTrack?.formatId, '140-es');

    backend.throwOnNextSpeed = true;
    await ctrl.session.selectPlaybackSpeed(1.5);
    expect(ctrl.session.playbackSpeed, kDefaultPlaybackSpeed);

    await ctrl.session.selectPlaybackSpeed(1.25);
    expect(ctrl.session.playbackSpeed, 1.25);
  });

  test('controls visibility transitions and updateIsTv notify listeners', () {
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    var notifications = 0;
    ctrl.addListener(() => notifications++);

    expect(ctrl.controlsVisible, isTrue);
    ctrl.hideControls();
    expect(ctrl.controlsVisible, isFalse);
    ctrl.showControls();
    expect(ctrl.controlsVisible, isTrue);
    ctrl.toggleControls();
    expect(ctrl.controlsVisible, isFalse);

    ctrl.updateIsTv(true);
    expect(ctrl.isTv, isTrue);
    expect(ctrl.lifecycleCoordinator.allowBackgroundAudio, isFalse);
    expect(notifications, 4);
  });

  test('positionStream ticks update positionListenable without notifying controller', () async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    ctrl.start();
    await pumpEventQueue();

    var ctrlNotifications = 0;
    var posNotifications = 0;
    ctrl.addListener(() => ctrlNotifications++);
    ctrl.positionListenable.addListener(() => posNotifications++);

    backend.emitPosition(const Duration(seconds: 15));
    backend.emitPosition(const Duration(seconds: 16));
    backend.emitPosition(const Duration(seconds: 17));
    await pumpEventQueue();

    expect(ctrl.positionListenable.value, const Duration(seconds: 17));
    expect(posNotifications, 3);
    expect(ctrlNotifications, 0);
  });

  test('async wakelock errors are absorbed without uncaught zone errors', () async {
    final uncaught = <Object>[];
    var wakelockCalls = 0;
    await runZonedGuarded(
      () async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
        addTearDown(proxy.dispose);
        final backend = FakePlayerBackend();
        final ctrl = makeController(
          proxy: proxy,
          backend: backend,
          onSetWakelock: (_) async {
            wakelockCalls++;
            throw StateError('wakelock unavailable');
          },
        );
        try {
          ctrl.start();
          await pumpEventQueue();
          backend.emitPlaying(true);
          await pumpEventQueue();
          expect(ctrl.isPlaying, isTrue);
        } finally {
          await pumpEventQueue();
        }
      },
      (error, _) {
        uncaught.add(error);
      },
    );

    expect(wakelockCalls, greaterThan(0));
    expect(uncaught, isEmpty);
  });

  test('dispose() ignores late async resolve completions', () async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = FakeProxyClient(onResolve: (_, _) => pending.future);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    var notificationsAfterDispose = 0;
    var disposed = false;
    ctrl.addListener(() {
      if (disposed) notificationsAfterDispose++;
    });
    ctrl.start();
    disposed = true;
    ctrl.dispose();

    pending.complete(sampleResolved);
    await pumpEventQueue();

    expect(ctrl.session.title, 'Initial Title');
    expect(backend.openCalls, 0);
    expect(notificationsAfterDispose, 0);
  });

  test('togglePlayPause rolls back isPlaying on failure and no-ops in error state', () async {
    final uncaught = <Object>[];
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = _FailingPlayerBackend()..throwOnPlayOrPause = true;
    final ctrl = makeController(
      proxy: proxy,
      backend: backend,
      timing: const PlayerTiming(errorRetryDelay: Duration.zero),
    );

    ctrl.start();
    await pumpEventQueue();
    expect(ctrl.isPlaying, isTrue);

    await runZonedGuarded(() async {
      await ctrl.togglePlayPause();
    }, (error, _) => uncaught.add(error));
    expect(ctrl.isPlaying, isTrue);
    expect(backend.playOrPauseCalls, 1);

    // First fatal error triggers auto-retry (1/1); second sets session.error.
    backend.emitError('Failed to open http://proxy/137');
    await pumpEventQueue();
    backend.emitError('Failed to open http://proxy/137');
    await pumpEventQueue();
    expect(ctrl.session.error, contains('Failed to open http://proxy/137'));

    await ctrl.togglePlayPause();
    expect(backend.playOrPauseCalls, 1);
    expect(uncaught, isEmpty);
  });

  test(
    'mediaBridge commands absorb errors, guard error/exiting states, and allow stop on error',
    () async {
      final uncaught = <Object>[];
      final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
      addTearDown(proxy.dispose);
      final backend = _FailingPlayerBackend();
      final bridge = RecordingMediaServiceBridge();
      var exitCalls = 0;
      final ctrl = makeController(
        proxy: proxy,
        backend: backend,
        mediaServiceBridge: bridge,
        timing: const PlayerTiming(errorRetryDelay: Duration.zero),
        onExitRequested: () => exitCalls++,
      );
      addTearDown(bridge.dispose);

      await runZonedGuarded(() async {
        ctrl.start();
        await pumpEventQueue();

        backend
          ..throwOnPlay = true
          ..throwOnPause = true;
        bridge.emitCommandForTest('play');
        bridge.emitCommandForTest('pause');
        await pumpEventQueue();
      }, (error, _) => uncaught.add(error));
      expect(backend.ops.where((op) => op == 'play'), hasLength(2)); // start() + bridge play
      expect(backend.ops.where((op) => op == 'pause'), hasLength(1));

      // Route 'toggle' through togglePlayPause() (updates optimistic isPlaying).
      backend.throwOnPause = false;
      bridge.emitCommandForTest('toggle');
      await pumpEventQueue();
      expect(backend.playOrPauseCalls, 1);
      expect(ctrl.isPlaying, isFalse);

      // In error state, playback commands are ignored, but stop still exits.
      backend.emitError('Failed to open http://proxy/137');
      await pumpEventQueue();
      expect(ctrl.session.error, contains('Bad state: play failed'));
      final playsInError = backend.ops.where((op) => op == 'play').length;
      bridge.emitCommandForTest('toggle');
      bridge.emitCommandForTest('play');
      bridge.emitCommandForTest('stop');
      await pumpEventQueue();
      expect(backend.playOrPauseCalls, 1);
      expect(exitCalls, 1);
      expect(backend.ops.where((op) => op == 'play'), hasLength(playsInError));

      // After stopAndCleanupPlayback(), playback commands are ignored.
      await ctrl.stopAndCleanupPlayback();
      bridge.emitCommandForTest('toggle');
      bridge.emitCommandForTest('play');
      await pumpEventQueue();
      expect(backend.playOrPauseCalls, 1);
      expect(backend.ops.where((op) => op == 'play'), hasLength(playsInError));
      expect(uncaught, isEmpty);
    },
  );

  test(
    'positionStream and durationStream ignore ticks while stopAndCleanupPlayback awaits',
    () async {
      final stopGate = Completer<void>();
      final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
      addTearDown(proxy.dispose);
      final backend = _FailingPlayerBackend()..stopGate = stopGate;
      final ctrl = makeController(proxy: proxy, backend: backend);

      ctrl.start();
      await pumpEventQueue();
      final initialPos = ctrl.positionListenable.value;
      final initialDur = ctrl.session.duration;

      final cleanupFuture = ctrl.stopAndCleanupPlayback();
      var notifications = 0;
      var posNotifications = 0;
      ctrl.addListener(() => notifications++);
      ctrl.positionListenable.addListener(() => posNotifications++);

      backend.emitPosition(const Duration(seconds: 77));
      backend.emitDuration(const Duration(seconds: 321));
      await pumpEventQueue();

      expect(ctrl.positionListenable.value, initialPos);
      expect(ctrl.session.duration, initialDur);
      expect(posNotifications, 0);
      expect(notifications, 0);

      stopGate.complete();
      await cleanupFuture;
    },
  );

  test('stopAndCleanupPlayback is idempotent and no-ops after dispose', () async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    final ctrl = makeController(proxy: proxy, backend: backend);

    ctrl.start();
    await pumpEventQueue();
    await ctrl.stopAndCleanupPlayback();
    await ctrl.stopAndCleanupPlayback();
    expect(backend.stopCalls, 1);

    final proxy2 = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
    addTearDown(proxy2.dispose);
    final backend2 = FakePlayerBackend();
    final ctrl2 = makeController(proxy: proxy2, backend: backend2);
    ctrl2.start();
    await pumpEventQueue();
    ctrl2.dispose();
    await ctrl2.stopAndCleanupPlayback();
    expect(backend2.stopCalls, 0);
    expect(ctrl2.isExiting, isTrue);
  });

  group('PlayerController first-frame cover', () {
    const covVideo = RecommendedVideo(
      id: 'cov1',
      title: 'Cover Test',
      channel: 'Chan',
      thumbnailUrl: '',
      durationSeconds: 120,
      durationText: '2:00',
    );
    const covResolved = ResolvedStreamData(
      youtubeId: 'cov1',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136')],
      audioUrl: '',
    );
    const covTiming = PlayerTiming(
      errorRetryDelay: Duration.zero,
      resumeCoverTimeout: Duration(seconds: 5),
    );

    test('lifts cover on first-frame event and re-arms on non-ready event', () async {
      final backend = FakeFirstFramePlayerBackend();
      final proxy = FakeProxyClient(onResolve: (_, _) async => covResolved);
      addTearDown(proxy.dispose);
      final ctrl = makeController(
        backend: backend,
        proxy: proxy,
        video: covVideo,
        timing: covTiming,
      );

      ctrl.start();
      await pumpEventQueue();
      expect(ctrl.showLoadingCover, isTrue);

      backend.emitFirstFrame(true);
      await pumpEventQueue();
      expect(ctrl.showLoadingCover, isFalse);

      backend.emitFirstFrame(false);
      await pumpEventQueue();
      expect(ctrl.showLoadingCover, isTrue);
    });

    test('lifts cover on position progress past 50ms', () async {
      final backend = FakeFirstFramePlayerBackend();
      final proxy = FakeProxyClient(onResolve: (_, _) async => covResolved);
      addTearDown(proxy.dispose);
      final ctrl = makeController(
        backend: backend,
        proxy: proxy,
        video: covVideo,
        timing: covTiming,
      );

      ctrl.start();
      await pumpEventQueue();
      expect(ctrl.showLoadingCover, isTrue);

      backend.emitPlaying(true);
      backend.emitPosition(const Duration(milliseconds: 60));
      await pumpEventQueue();
      expect(ctrl.showLoadingCover, isFalse);
    });
  });

  group('PlayerController error absorption', () {
    test('refreshLiveDiagnostics absorbs backend getProperty exceptions', () async {
      final uncaught = <Object>[];
      final backend = _FailingPlayerBackend()..throwOnGetProperty = true;
      await runZonedGuarded(() async {
        final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
        addTearDown(proxy.dispose);
        final ctrl = makeController(proxy: proxy, backend: backend);

        await ctrl.refreshLiveDiagnostics(logSummary: true);
        await pumpEventQueue();
      }, (error, _) => uncaught.add(error));
      expect(backend.getPropertyCalls, greaterThan(0));
      expect(uncaught, isEmpty);
    });

    test(
      'handleAppLifecycleStateChanged absorbs backend errors without unhandled async throw',
      () async {
        final uncaught = <Object>[];
        final backend = _FailingPlayerBackend()..throwOnPause = true;
        await runZonedGuarded(() async {
          final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
          addTearDown(proxy.dispose);
          final ctrl = makeController(proxy: proxy, backend: backend, isTv: true);
          ctrl.start();
          await pumpEventQueue();
          expect(ctrl.isPlaying, isTrue);

          ctrl.handleAppLifecycleStateChanged(AppLifecycleState.paused);
          await pumpEventQueue();
        }, (error, _) => uncaught.add(error));
        expect(backend.pauseCalls, 1);
        expect(uncaught, isEmpty);
      },
    );

    test('like queue recovers after thrown onShowMessage and hides superseded errors', () async {
      final messages = <String>[];
      var callCount = 0;
      final firstGate = Completer<void>();
      addTearDown(() {
        if (!firstGate.isCompleted) firstGate.complete();
      });
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => sampleResolved,
        onSetVideoLikeStatus: (_, _) async {
          callCount++;
          if (callCount == 1) {
            await firstGate.future;
            throw StateError('stale fail');
          }
          if (callCount == 2) {
            throw StateError('latest fail');
          }
        },
      );
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      final ctrl = makeController(
        proxy: proxy,
        backend: backend,
        onShowMessage: (msg) {
          messages.add(msg);
          if (messages.length == 1) throw StateError('toast threw');
        },
      );

      ctrl.engagement.toggleLike(VideoLikeStatus.like);
      ctrl.engagement.toggleLike(VideoLikeStatus.dislike);
      firstGate.complete();
      await pumpEventQueue();

      expect(messages, hasLength(1));
      expect(messages.single, contains('latest fail'));

      ctrl.engagement.toggleLike(VideoLikeStatus.like);
      await pumpEventQueue();
      expect(callCount, 3);
    });
  });

  group('PlayerController playback & lifecycle', () {
    test('canSeek is false on live streams', () async {
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => const ResolvedStreamData(
          youtubeId: 'live_vid',
          isLive: true,
          durationSeconds: 0,
          videoStreams: [VideoStreamOption(height: 720, formatId: '95', url: 'http://proxy/95')],
          audioUrl: '',
        ),
      );
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      final ctrl = makeController(proxy: proxy, backend: backend);

      ctrl.start();
      await pumpEventQueue();
      expect(ctrl.session.isLive, isTrue);
      expect(ctrl.session.canSeek, isFalse);
    });

    test('TV resume re-backgrounded before lifecycle completes keeps pendingResumePlay', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => sampleResolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      final ctrl = makeController(proxy: proxy, backend: backend, isTv: true);
      ctrl.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      ctrl.start();
      await pumpEventQueue();
      expect(ctrl.session.pendingResumePlay, isTrue);

      ctrl.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      ctrl.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await pumpEventQueue();
      expect(ctrl.session.pendingResumePlay, isTrue);
      expect(backend.ops.where((o) => o == 'play'), isEmpty);

      ctrl.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpEventQueue();
      expect(ctrl.session.pendingResumePlay, isFalse);
      expect(backend.ops.where((o) => o == 'play'), hasLength(1));
    });

    test('load failure stops mediaBridge on phone', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => throw Exception('resolve failed'));
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      final bridge = RecordingMediaServiceBridge();
      addTearDown(bridge.dispose);
      final ctrl = makeController(proxy: proxy, backend: backend, mediaServiceBridge: bridge);
      ctrl.start();
      await pumpEventQueue();
      expect(ctrl.session.error, contains('resolve failed'));
      expect(bridge.events, ['stop']);
    });

    test('ignores positionStream ticks and togglePlayPause while session is loading', () async {
      final resolveGate = Completer<ResolvedStreamData>();
      addTearDown(() => resolveGate.isCompleted ? null : resolveGate.complete(sampleResolved));
      final proxy = FakeProxyClient(onResolve: (_, _) => resolveGate.future);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      final ctrl = makeController(
        proxy: proxy,
        backend: backend,
        initialPosition: const Duration(seconds: 42),
      );
      ctrl.start();
      expect(ctrl.session.loading, isTrue);
      backend.emitPosition(Duration.zero);
      await ctrl.togglePlayPause();
      await pumpEventQueue();
      expect(ctrl.positionListenable.value, const Duration(seconds: 42));
      expect(ctrl.isPlaying, isFalse);
      expect(backend.ops, isNot(anyElement(anyOf('play', 'pause', 'playOrPause'))));
      resolveGate.complete(sampleResolved);
      await pumpEventQueue();
    });
  });
}
