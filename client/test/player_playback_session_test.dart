import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';
import 'package:myou_client/player/player_playback_session.dart';
import 'package:myou_client/player/player_state.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_player_session_host.dart';
import 'test_helpers/fake_proxy_client.dart';

class _GatedAudioBackend extends FakePlayerBackend {
  final Future<void> Function()? onAudio;

  _GatedAudioBackend({this.onAudio});

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (onAudio != null) await onAudio!();
    await super.setExternalAudio(audioUrl);
  }
}

void main() {
  const sampleVideo = RecommendedVideo(
    id: 'vid_sess',
    title: 'Initial Title',
    channel: 'Initial Channel',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolvedData = ResolvedStreamData(
    youtubeId: 'vid_sess',
    isLive: false,
    durationSeconds: 200,
    title: 'Resolved Title',
    channel: 'Resolved Channel',
    channelId: 'UC_res',
    description: 'Full description',
    uploadDate: '20261201',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://127.0.0.1:8090/v1080'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://127.0.0.1:8090/v720'),
    ],
    audioUrl: 'http://127.0.0.1:8090/a140',
  );

  PlayerPlaybackSession makeSession({
    required FakeProxyClient proxy,
    required FakePlayerBackend backend,
    required ValueNotifier<Duration> position,
    PlayerTiming timing = const PlayerTiming(errorRetryDelay: Duration(milliseconds: 10)),
    PlayerSessionHost? host,
  }) {
    final coordinator = PlayerLifecycleCoordinator(
      isAndroid: false,
      backend: backend,
      allowBackgroundAudio: true,
      onSetScreenWakelock: (_) {},
    );
    final watchTracker = WatchProgressTracker(
      videoId: sampleVideo.id,
      duration: const Duration(seconds: 120),
      initialPosition: Duration.zero,
      isLive: false,
      startThreshold: timing.watchStartThreshold,
      heartbeatInterval: timing.watchHeartbeatInterval,
      onReport: ({required videoId, required payload}) =>
          proxy.reportWatchProgress(videoId: videoId, payload: payload),
    );
    addTearDown(coordinator.dispose);
    addTearDown(watchTracker.dispose);
    return PlayerPlaybackSession(
      video: sampleVideo,
      proxyClient: proxy,
      backend: backend,
      lifecycleCoordinator: coordinator,
      positionListenable: position,
      watchTracker: watchTracker,
      timing: timing,
      host: host ?? FakePlayerSessionHost(),
    );
  }

  group('PlayerPlaybackSession', () {
    test('loadAndPlay resolves metadata, opens stream, attaches audio, and notifies', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolvedData);
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(Duration.zero);
      final host = FakePlayerSessionHost();
      final session = makeSession(proxy: proxy, backend: backend, position: position, host: host);
      addTearDown(() async {
        session.cancelActiveTimers();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      await session.loadAndPlay();

      expect(session.loading, isFalse);
      expect(session.error, isNull);
      expect(session.title, 'Resolved Title');
      expect(session.channel, 'Resolved Channel');
      expect(session.channelId, 'UC_res');
      expect(session.description, 'Full description');
      expect(session.duration, const Duration(seconds: 200));
      expect(session.selectedStream?.height, 1080);
      expect(backend.openUrls, ['http://127.0.0.1:8090/v1080']);
      expect(backend.externalAudioUrls, ['http://127.0.0.1:8090/a140']);
      expect(host.events, ['loading', 'ready']);

      await session.selectQuality(resolvedData.videoStreams.last);
      expect(session.selectedStream?.height, 720);
      expect(backend.openUrls.last, 'http://127.0.0.1:8090/v720');
    });

    test('re-selecting the active quality does not reload playback', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolvedData);
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(Duration.zero);
      final host = FakePlayerSessionHost();
      final session = makeSession(proxy: proxy, backend: backend, position: position, host: host);
      addTearDown(() async {
        session.cancelActiveTimers();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      await session.loadAndPlay();
      host.events.clear();

      await session.selectQuality(session.selectedStream!);
      expect(host.events, ['control']);
      expect(backend.openCalls, 1);
    });

    test('sets error state when no video streams are returned', () async {
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => const ResolvedStreamData(
          youtubeId: 'vid_sess',
          isLive: false,
          durationSeconds: 0,
          videoStreams: [],
          audioUrl: '',
        ),
      );
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(Duration.zero);
      final host = FakePlayerSessionHost();
      final session = makeSession(proxy: proxy, backend: backend, position: position, host: host);
      addTearDown(() async {
        session.cancelActiveTimers();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      await session.loadAndPlay();

      expect(session.loading, isFalse);
      expect(session.error, 'No playable video streams found.');
      expect(host.events.last, 'error');
    });

    test('auto-retries once on fatal error then surfaces error on second failure', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolvedData);
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(Duration.zero);
      final host = FakePlayerSessionHost();
      final session = makeSession(proxy: proxy, backend: backend, position: position, host: host);
      addTearDown(() async {
        session.cancelActiveTimers();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      await session.loadAndPlay();
      expect(backend.openCalls, 1);

      final retryOpened = Completer<void>();
      backend.onOpen = (_, _) async {
        if (!retryOpened.isCompleted) retryOpened.complete();
      };
      session.handleFatalPlaybackError('HTTP error 503');
      expect(session.isAutoRetrying, isTrue);
      await retryOpened.future;
      await pumpEventQueue();
      expect(backend.openCalls, 2);
      expect(session.error, isNull);

      session.handleFatalPlaybackError('HTTP error 503');
      expect(session.error, 'HTTP error 503');
      expect(host.events.where((e) => e == 'error'), hasLength(1));
    });

    for (final errorMsg in const [
      'HTTP error 403 Forbidden',
      'Failed to open https://rr1.googlevideo.com/expired',
    ]) {
      test('auto-retry refreshes stream URL on "$errorMsg"', () async {
        final refreshFlags = <bool>[];
        final proxy = FakeProxyClient(
          onResolve: (_, refresh) async {
            refreshFlags.add(refresh);
            return resolvedData;
          },
        );
        final backend = FakePlayerBackend();
        final position = ValueNotifier<Duration>(Duration.zero);
        final session = makeSession(
          proxy: proxy,
          backend: backend,
          position: position,
          host: FakePlayerSessionHost(),
        );
        addTearDown(() async {
          session.cancelActiveTimers();
          position.dispose();
          await backend.dispose();
          proxy.dispose();
        });

        await session.loadAndPlay();
        final retryOpened = Completer<void>();
        backend.onOpen = (_, _) async {
          if (!retryOpened.isCompleted) retryOpened.complete();
        };
        session.handleFatalPlaybackError(errorMsg);
        await retryOpened.future;
        await pumpEventQueue();
        expect(refreshFlags, [false, true]);
      });
    }

    test('non-reopen fallback does not emit ready while in error or loading phase', () async {
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => const ResolvedStreamData(
          youtubeId: 'vid_sess',
          isLive: false,
          durationSeconds: 0,
          videoStreams: [],
          audioUrl: '',
        ),
      );
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(const Duration(seconds: 42));
      final host = FakePlayerSessionHost();
      final session = makeSession(proxy: proxy, backend: backend, position: position, host: host);
      addTearDown(() async {
        session.cancelActiveTimers();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      // Default initialAnchor stays zero even if positionListenable starts non-zero.
      expect(session.loadStartAnchor, Duration.zero);

      await session.loadAndPlay();
      expect(session.error, 'No playable video streams found.');
      host.events.clear();

      await session.triggerDirectSurfaceFallback(reason: 'test', awaitingFirstFrame: false);
      expect(host.events, isEmpty);
    });

    test('consumePendingResumePlay notifies ready when deferred', () async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolvedData);
      final backend = FakePlayerBackend();
      final position = ValueNotifier<Duration>(Duration.zero);
      final host = FakePlayerSessionHost();
      final coordinator = PlayerLifecycleCoordinator(
        isAndroid: false,
        backend: backend,
        allowBackgroundAudio: false,
        onSetScreenWakelock: (_) {},
      );
      final watchTracker = WatchProgressTracker(
        videoId: sampleVideo.id,
        duration: const Duration(seconds: 120),
        initialPosition: Duration.zero,
        isLive: false,
        startThreshold: const Duration(seconds: 5),
        heartbeatInterval: const Duration(seconds: 60),
        onReport: ({required videoId, required payload}) =>
            proxy.reportWatchProgress(videoId: videoId, payload: payload),
      );
      final session = PlayerPlaybackSession(
        video: sampleVideo,
        proxyClient: proxy,
        backend: backend,
        lifecycleCoordinator: coordinator,
        positionListenable: position,
        watchTracker: watchTracker,
        timing: const PlayerTiming(),
        host: host,
      );
      addTearDown(() async {
        session.cancelActiveTimers();
        watchTracker.dispose();
        coordinator.dispose();
        position.dispose();
        await backend.dispose();
        proxy.dispose();
      });

      await coordinator.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await session.loadAndPlay();
      expect(session.pendingResumePlay, isTrue);
      host.events.clear();

      expect(session.consumePendingResumePlay(), isTrue);
      expect(host.events, ['ready']);
    });
  });

  group('matchAudioTrack', () {
    const tracks = [
      AudioTrackOption(
        formatId: '140-en',
        url: 'http://p/140-en',
        language: 'en',
        label: 'English',
        isOriginal: false,
      ),
      AudioTrackOption(
        formatId: '140-en-desc',
        url: 'http://p/140-en-desc',
        language: 'en',
        label: 'English (Descriptive)',
        isOriginal: false,
      ),
      AudioTrackOption(
        formatId: '140-es',
        url: 'http://p/140-es',
        language: 'es',
        label: 'Spanish',
        isOriginal: true,
      ),
    ];

    test('returns null for empty list and prefers exact formatId', () {
      expect(matchAudioTrack(const [], tracks.first), isNull);
      final exact = matchAudioTrack(
        tracks,
        const AudioTrackOption(
          formatId: '140-en-desc',
          url: 'http://p/other',
          language: 'fr',
          label: 'French',
          isOriginal: true,
        ),
      );
      expect(exact?.formatId, '140-en-desc');
    });

    test('matches descriptive flag, then original track, then first track', () {
      final descMatch = matchAudioTrack(
        tracks,
        const AudioTrackOption(
          formatId: '251-en-desc',
          url: 'http://p/251-en-desc',
          language: 'en',
          label: 'English (Descriptive)',
          isOriginal: false,
        ),
      );
      expect(descMatch?.formatId, '140-en-desc');

      final origFallback = matchAudioTrack(
        tracks,
        const AudioTrackOption(
          formatId: '140-fr',
          url: 'http://p/140-fr',
          language: 'fr',
          label: 'French',
          isOriginal: false,
        ),
      );
      expect(origFallback?.formatId, '140-es');

      final firstFallback = matchAudioTrack(
        [tracks[0], tracks[1]],
        const AudioTrackOption(
          formatId: '140-fr',
          url: 'http://p/140-fr',
          language: 'fr',
          label: 'French',
          isOriginal: false,
        ),
      );
      expect(firstFallback?.formatId, '140-en');
    });
  });

  group('PlayerPlaybackSession audio tracks & playback speed', () {
    PlayerPlaybackSession makeSession({
      required PlayerBackend backend,
      required ProxyClient proxy,
      required ResolvedStreamData resolved,
      PlayerSessionHost? host,
    }) {
      final pos = ValueNotifier<Duration>(Duration.zero);
      addTearDown(pos.dispose);
      final tracker = WatchProgressTracker(
        videoId: resolved.youtubeId,
        duration: Duration(seconds: resolved.durationSeconds ?? 120),
        initialPosition: Duration.zero,
        isLive: resolved.isLive,
        onReport: ({required videoId, required payload}) async {},
      );
      addTearDown(tracker.dispose);
      final lifecycle = PlayerLifecycleCoordinator(
        isAndroid: false,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(lifecycle.dispose);
      final session = PlayerPlaybackSession(
        video: RecommendedVideo(
          id: resolved.youtubeId,
          title: 'Test',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: resolved.durationSeconds ?? 120,
          durationText: '2:00',
          isLive: resolved.isLive,
        ),
        proxyClient: proxy,
        backend: backend,
        lifecycleCoordinator: lifecycle,
        positionListenable: pos,
        watchTracker: tracker,
        timing: const PlayerTiming(errorRetryDelay: Duration.zero),
        host: host ?? FakePlayerSessionHost(),
      );
      addTearDown(session.cancelActiveTimers);
      return session;
    }

    test('ignores overlapping stale audio and speed failures', () async {
      final slowAudio = Completer<void>();
      final slowSpeed = Completer<void>();
      var armed = false;
      var audioCalls = 0;
      var speedCalls = 0;
      final backend =
          _GatedAudioBackend(
              onAudio: () async {
                if (!armed) return;
                audioCalls++;
                if (audioCalls == 1) {
                  await slowAudio.future;
                  throw StateError('stale audio failure');
                }
              },
            )
            ..onSetSpeed = (_) async {
              if (!armed) return;
              speedCalls++;
              if (speedCalls == 1) {
                await slowSpeed.future;
                throw StateError('stale speed failure');
              }
            };
      addTearDown(backend.dispose);

      const en = AudioTrackOption(
        formatId: '140-en',
        url: 'http://p/140-en',
        language: 'en',
        label: 'English',
        isOriginal: true,
      );
      const es = AudioTrackOption(
        formatId: '140-es',
        url: 'http://p/140-es',
        language: 'es',
        label: 'Spanish',
        isOriginal: false,
      );
      const fr = AudioTrackOption(
        formatId: '140-fr',
        url: 'http://p/140-fr',
        language: 'fr',
        label: 'French',
        isOriginal: false,
      );
      const resolved = ResolvedStreamData(
        youtubeId: 'v1',
        isLive: false,
        durationSeconds: 120,
        videoStreams: [VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136')],
        audioTracks: [en, es, fr],
        audioUrl: 'http://p/140-en',
      );
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
      addTearDown(proxy.dispose);
      final session = makeSession(backend: backend, proxy: proxy, resolved: resolved);
      await session.loadAndPlay();
      armed = true;

      final f1 = session.selectAudioTrack(es);
      final f2 = session.selectAudioTrack(fr);
      await f2;
      slowAudio.complete();
      await f1;
      expect(session.selectedAudioTrack?.formatId, '140-fr');

      final s1 = session.selectPlaybackSpeed(1.5);
      final s2 = session.selectPlaybackSpeed(2.0);
      await s2;
      slowSpeed.complete();
      await s1;
      expect(session.playbackSpeed, 2.0);
    });

    test('applies speed via PlayerBackend.setPlaybackSpeed and reapplies after reload', () async {
      final appliedSpeeds = <double>[];
      final backend = FakePlayerBackend()..onSetSpeed = (speed) async => appliedSpeeds.add(speed);
      addTearDown(backend.dispose);
      const resolved = ResolvedStreamData(
        youtubeId: 'v2',
        isLive: false,
        durationSeconds: 120,
        videoStreams: [VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136')],
        audioUrl: '',
      );
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final host = FakePlayerSessionHost();
      final session = makeSession(backend: backend, proxy: proxy, resolved: resolved, host: host);
      await session.loadAndPlay();
      host.events.clear();

      await session.selectPlaybackSpeed(1.5);
      expect(host.events, ['control']);
      expect(appliedSpeeds, [1.5]);
      expect(session.playbackSpeed, 1.5);

      host.events.clear();
      await session.selectPlaybackSpeed(1.5);
      expect(host.events, ['control']);

      appliedSpeeds.clear();
      await session.loadAndPlay();
      expect(appliedSpeeds, [1.5]);
    });

    test('resets speed for live streams and rejects speed changes on live', () async {
      final appliedSpeeds = <double>[];
      final backend = FakePlayerBackend()..onSetSpeed = (speed) async => appliedSpeeds.add(speed);
      addTearDown(backend.dispose);
      var live = false;
      final proxy = FakeProxyClient(
        onResolve: (_, _) async => ResolvedStreamData(
          youtubeId: 'v3',
          isLive: live,
          durationSeconds: 120,
          videoStreams: const [
            VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136'),
          ],
          audioUrl: '',
        ),
      );
      addTearDown(proxy.dispose);
      final host = FakePlayerSessionHost();
      final session = makeSession(
        backend: backend,
        proxy: proxy,
        host: host,
        resolved: const ResolvedStreamData(
          youtubeId: 'v3',
          isLive: false,
          durationSeconds: 120,
          videoStreams: [VideoStreamOption(height: 720, formatId: '136', url: 'http://p/136')],
          audioUrl: '',
        ),
      );
      await session.loadAndPlay();
      host.events.clear();
      await session.selectPlaybackSpeed(1.5);
      expect(host.events, ['control']);

      live = true;
      await session.loadAndPlay();
      expect(session.playbackSpeed, kDefaultPlaybackSpeed);
      expect(appliedSpeeds.last, kDefaultPlaybackSpeed);
      host.events.clear();
      await session.selectPlaybackSpeed(2.0);
      expect(host.events, isEmpty);
      expect(session.playbackSpeed, kDefaultPlaybackSpeed);
    });

    test('triggerDirectSurfaceFallback enters error state if reapplyPipeline throws', () async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = FakeProxyClient.resolving(resolvedData);
      addTearDown(proxy.dispose);
      final coordinator = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: false,
        onSetScreenWakelock: (_) {},
      );
      final position = ValueNotifier<Duration>(Duration.zero);
      addTearDown(position.dispose);
      final tracker = WatchProgressTracker(
        videoId: sampleVideo.id,
        duration: const Duration(seconds: 120),
        initialPosition: Duration.zero,
        isLive: false,
        onReport: ({required videoId, required payload}) async {},
      );
      addTearDown(coordinator.dispose);
      addTearDown(tracker.dispose);
      final session = PlayerPlaybackSession(
        video: sampleVideo,
        proxyClient: proxy,
        backend: backend,
        lifecycleCoordinator: coordinator,
        positionListenable: position,
        watchTracker: tracker,
        timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 10)),
        host: FakePlayerSessionHost(),
      );
      addTearDown(session.cancelActiveTimers);

      await session.loadAndPlay();
      await coordinator.onSurfaceCreated(12);
      session.handleFatalPlaybackError('HTTP error 503');
      expect(session.isAutoRetrying, isTrue);
      backend.onSetProperty = (_, _) async => throw StateError('property write failed');

      await session.triggerDirectSurfaceFallback(reason: 'codec fail', awaitingFirstFrame: false);
      expect(session.error, contains('Playback fallback failed'));
      expect(session.isAutoRetrying, isFalse);
    });

    test('overlapping failing speed changes roll back to last confirmed speed', () async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = FakeProxyClient.resolving(resolvedData);
      addTearDown(proxy.dispose);
      final session = makeSession(backend: backend, proxy: proxy, resolved: resolvedData);

      await session.loadAndPlay();
      backend.throwOnNextSpeed = true;
      final f1 = session.selectPlaybackSpeed(1.5);
      backend.throwOnNextSpeed = true;
      final f2 = session.selectPlaybackSpeed(2.0);
      await Future.wait([f1, f2]);
      expect(session.playbackSpeed, kDefaultPlaybackSpeed);
    });
  });
}
