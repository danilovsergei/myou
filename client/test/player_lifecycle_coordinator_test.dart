import 'dart:async';

// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/android_playback_pipeline.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';

import 'test_helpers/fake_player_backend.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlayerLifecycleCoordinator', () {
    late List<String> calls;
    late FakePlayerBackend backend;

    setUp(() {
      backend = FakePlayerBackend()..emitPlaying(true);
      calls = backend.ops;
    });

    tearDown(() => backend.dispose());

    PlayerLifecycleCoordinator buildCoordinator({
      required bool allowBackgroundAudio,
      Duration backgroundVideoDisableDelay = const Duration(seconds: 60),
      VoidCallback? onWillReenableVideo,
    }) {
      return PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: allowBackgroundAudio,
        onSetScreenWakelock: (enabled) => calls.add('wakelock:$enabled'),
        backgroundVideoDisableDelay: backgroundVideoDisableDelay,
        onWillReenableVideo: onWillReenableVideo,
      );
    }

    test('phone mode keeps audio playing on background and detaches surface cleanly', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=42',
        'prop:hwdec=auto',
        'prop:hwdec-codecs=all',
        'prop:vo=gpu',
        'prop:vid=auto',
      ]);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(calls, isNot(contains('pause')));
      expect(backend.isPlaying, isTrue);
      expect(calls, ['wakelock:false', 'prop:vo=null', 'prop:wid=0']);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      expect(calls, [
        'wakelock:true',
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
      ]);
    });

    test('phone mode detaches surface cleanly when already paused', () async {
      backend.emitPlaying(false);
      final coord = buildCoordinator(allowBackgroundAudio: true);
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(7);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(calls, ['wakelock:false', 'prop:vo=null', 'prop:wid=0']);
    });

    test('TV mode pauses playback and detaches surface on background', () async {
      final coord = buildCoordinator(allowBackgroundAudio: false);
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(10);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(backend.isPlaying, isFalse);
      expect(calls, ['wakelock:false', 'pause', 'prop:vid=no', 'prop:vo=null', 'prop:wid=0']);
    });

    test('phone mode sets vid=no when backgrounded before surface attaches', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);
      addTearDown(coord.dispose);

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);

      expect(calls, ['wakelock:false', 'prop:vid=no']);
    });

    testWidgets(
      'background grace timer disables video and resume re-enables vo=gpu before vid=auto',
      (tester) async {
        var willReenableCalls = 0;
        final coord = buildCoordinator(
          allowBackgroundAudio: true,
          backgroundVideoDisableDelay: const Duration(milliseconds: 20),
          onWillReenableVideo: () {
            willReenableCalls++;
            calls.add('onWillReenableVideo');
          },
        );
        addTearDown(coord.dispose);

        await coord.onSurfaceCreated(42);
        calls.clear();

        await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
        await coord.onSurfaceDestroyed();
        expect(calls, ['wakelock:false', 'prop:vo=null', 'prop:wid=0']);

        await tester.pump(const Duration(milliseconds: 25));
        expect(calls, ['wakelock:false', 'prop:vo=null', 'prop:wid=0', 'prop:vid=no']);
        calls.clear();

        await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
        await coord.onSurfaceCreated(99);

        expect(willReenableCalls, 1);
        expect(calls, [
          'wakelock:true',
          'onWillReenableVideo',
          'prop:android-surface-size=1920x1080',
          'prop:wid=99',
          'prop:vo=gpu',
          'prop:vid=auto',
        ]);
      },
    );

    testWidgets('quick resume cancels background grace timer so vid=no never fires', (
      tester,
    ) async {
      var willReenableCalls = 0;
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 30),
        onWillReenableVideo: () => willReenableCalls++,
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      await tester.pump(const Duration(milliseconds: 50));

      expect(willReenableCalls, 0);
      expect(calls, isNot(contains('prop:vid=no')));
      expect(calls, [
        'wakelock:false',
        'prop:vo=null',
        'prop:wid=0',
        'wakelock:true',
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
      ]);
    });

    test('inactive attaches surface before resumed without enabling wakelock early', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.hidden);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(coord.isBackgrounded, isTrue);
      expect(coord.isSurfaceHidden, isFalse);
      calls.clear();

      await coord.onSurfaceCreated(99);
      expect(coord.isBackgrounded, isTrue);
      expect(calls, ['prop:android-surface-size=1920x1080', 'prop:wid=99', 'prop:vo=gpu']);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(coord.isBackgrounded, isFalse);
      expect(calls, ['wakelock:true']);
    });

    test('disableVideoForBackground sets vid=no once and resume re-enables vid=auto', () async {
      var willReenableCalls = 0;
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        onWillReenableVideo: () => willReenableCalls++,
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.disableVideoForBackground();
      await coord.disableVideoForBackground();
      expect(calls, ['prop:vid=no']);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      await coord.onSurfaceCreated(99);
      expect(willReenableCalls, 1);
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
        'prop:vid=auto',
      ]);
    });

    testWidgets('detachForExit cancels pending background grace timer', (tester) async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.detachForExit();
      await tester.pump(const Duration(milliseconds: 50));

      expect(calls, isEmpty);
    });

    testWidgets('dispose cancels pending background grace timer', (tester) async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      coord.dispose();
      await tester.pump(const Duration(milliseconds: 50));

      expect(calls, isEmpty);
    });

    testWidgets('inactive cancels pending grace timer before late onSurfaceCreated', (
      tester,
    ) async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 50));
      expect(calls, isEmpty);

      await coord.onSurfaceCreated(99);
      expect(calls, ['prop:android-surface-size=1920x1080', 'prop:wid=99', 'prop:vo=gpu']);
    });

    testWidgets('resumed without surface cancels stale grace timer', (tester) async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 60),
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      await tester.pump(const Duration(milliseconds: 35));
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(calls, ['wakelock:true']);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(milliseconds: 35));
      expect(calls, isNot(contains('prop:vid=no')));

      await tester.pump(const Duration(milliseconds: 30));
      expect(calls, contains('prop:vid=no'));
    });

    testWidgets('detachForExit during in-flight detach does not leave grace timer running', (
      tester,
    ) async {
      final detachGate = Completer<void>();
      var gateArmed = false;
      final gatedBackend = FakePlayerBackend()..emitPlaying(true);
      gatedBackend.onSetProperty = (k, v) async {
        if (k == 'vo' && v == 'null' && !gateArmed) {
          gateArmed = true;
          await detachGate.future;
        }
      };
      addTearDown(gatedBackend.dispose);

      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: gatedBackend,
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 20),
        onSetScreenWakelock: (enabled) => gatedBackend.ops.add('wakelock:$enabled'),
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      gatedBackend.ops.clear();

      final pausedFuture = coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();

      final exitFuture = coord.detachForExit();
      detachGate.complete();
      await pausedFuture;
      await exitFuture;
      gatedBackend.ops.clear();

      await tester.pump(const Duration(milliseconds: 50));
      expect(gatedBackend.ops, isEmpty);
    });

    test('disables video immediately on directSurface when wid is unbound', () async {
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        initialPipeline: AndroidPlaybackPipeline.gpuCopy,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(10);
      await coord.onSurfaceDestroyed();
      calls.clear();

      coord.setPipeline(AndroidPlaybackPipeline.directSurface);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      expect(calls, ['prop:vid=no']);
    });

    test('ignores inactive and resumed lifecycle events after detachForExit', () async {
      final wakelocks = <bool>[];
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: wakelocks.add,
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(10);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.detachForExit();
      calls.clear();
      wakelocks.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(calls, isEmpty);
      expect(wakelocks, isEmpty);
    });
  });

  group('PlayerLifecycleCoordinator.waitForSurfaceAttached', () {
    late FakePlayerBackend backend;
    late List<String> calls;

    setUp(() {
      backend = FakePlayerBackend()..emitPlaying(true);
      calls = backend.ops;
    });

    tearDown(() => backend.dispose());

    PlayerLifecycleCoordinator buildDirectCoord() {
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: false,
        initialPipeline: AndroidPlaybackPipeline.directSurface,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);
      return coord;
    }

    test('waits for surface creation and returns immediately when already attached', () async {
      final coord = buildDirectCoord();
      var completed = false;
      final waitFuture = coord
          .waitForSurfaceAttached(timeout: const Duration(seconds: 2))
          .then((_) => completed = true);
      await pumpEventQueue();
      expect(completed, isFalse);
      expect(calls, isEmpty);

      await coord.onSurfaceCreated(901);
      await waitFuture;
      expect(completed, isTrue);
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=901',
        'prop:hwdec=mediacodec',
        'prop:hwdec-codecs=all',
        'prop:vo=mediacodec_embed',
        'prop:vid=auto',
      ]);

      await coord.waitForSurfaceAttached(timeout: const Duration(milliseconds: 20));
      expect(calls, hasLength(6));
    });

    test('exits cleanly when timeout expires without a surface', () {
      fakeAsync((async) {
        final coord = buildDirectCoord();
        var done = false;
        unawaited(
          coord
              .waitForSurfaceAttached(timeout: const Duration(milliseconds: 20))
              .then((_) => done = true),
        );
        async.elapse(const Duration(milliseconds: 19));
        expect(done, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(done, isTrue);
        expect(calls, isEmpty);
      });
    });

    test('unblocks immediately on background', () async {
      final bgCoord = buildDirectCoord();
      final bgWait = bgCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await pumpEventQueue();
      await bgCoord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await expectLater(bgWait.timeout(const Duration(milliseconds: 200)), completes);
    });

    test('unblocks immediately on detachForExit', () async {
      final exitCoord = buildDirectCoord();
      final exitWait = exitCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await pumpEventQueue();
      await exitCoord.detachForExit();
      await expectLater(exitWait.timeout(const Duration(milliseconds: 200)), completes);
    });

    test('unblocks immediately on dispose', () async {
      final disposeCoord = buildDirectCoord();
      final disposeWait = disposeCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await pumpEventQueue();
      disposeCoord.dispose();
      await expectLater(disposeWait.timeout(const Duration(milliseconds: 200)), completes);
    });

    test('background grace timer error emits no uncaught error and keeps state consistent', () {
      fakeAsync((async) {
        final uncaught = <Object>[];
        runZonedGuarded(() {
          var vidNoAttempts = 0;
          final failingBackend = FakePlayerBackend()
            ..emitPlaying(true)
            ..onSetProperty = (key, value) async {
              if (key == 'vid' && value == 'no') {
                vidNoAttempts++;
                throw StateError('vid property failed');
              }
            };
          final coord = PlayerLifecycleCoordinator(
            isAndroid: true,
            backend: failingBackend,
            allowBackgroundAudio: true,
            backgroundVideoDisableDelay: const Duration(milliseconds: 10),
            onSetScreenWakelock: (_) {},
          );

          try {
            coord.onSurfaceCreated(42);
            async.flushMicrotasks();
            coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
            coord.onSurfaceDestroyed();
            async.elapse(const Duration(milliseconds: 15));
            async.flushMicrotasks();

            expect(vidNoAttempts, 1);
            // Re-attaching should take the fast path because vid=no failed.
            failingBackend.ops.clear();
            coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
            coord.onSurfaceCreated(99);
            async.flushMicrotasks();
            expect(failingBackend.ops.any((o) => o == 'prop:vid=auto'), isFalse);
          } finally {
            coord.dispose();
            unawaited(failingBackend.dispose());
          }
        }, (error, _) => uncaught.add(error));
        expect(uncaught, isEmpty);
      });
    });

    test('onSurfaceChanged pushes updated android-surface-size when bound', () async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      backend.ops.clear();
      coord.onSurfaceChanged(1280, 720);
      await pumpEventQueue();

      expect(backend.ops, ['prop:android-surface-size=1280x720']);
    });

    test('onSurfaceDestroyed rejects if disposed without detachForExit', () async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      await coord.onSurfaceCreated(42);
      coord.dispose();

      await expectLater(coord.onSurfaceDestroyed(), throwsA(isA<StateError>()));
    });

    test('onSurfaceDestroyed awaits in-flight detachForExit after dispose', () async {
      final detachStarted = Completer<void>();
      final detachGate = Completer<void>();
      addTearDown(() {
        if (!detachGate.isCompleted) detachGate.complete();
      });
      final backend = FakePlayerBackend()
        ..onSetProperty = (k, v) async {
          if (k == 'vo' && v == 'null') {
            if (!detachStarted.isCompleted) detachStarted.complete();
            await detachGate.future;
          }
        };
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      await coord.onSurfaceCreated(42);

      final exitFut = coord.detachForExit();
      await detachStarted.future;
      coord.dispose();

      var destroyCompleted = false;
      final destroyFut = coord.onSurfaceDestroyed().then((_) => destroyCompleted = true);
      await pumpEventQueue();
      expect(destroyCompleted, isFalse);

      detachGate.complete();
      await Future.wait([exitFut, destroyFut]);
      expect(destroyCompleted, isTrue);
    });

    test('queued paused callback skipped after resumed arrives', () async {
      final attachStarted = Completer<void>();
      final attachGate = Completer<void>();
      addTearDown(() {
        if (!attachGate.isCompleted) attachGate.complete();
      });
      final backend = FakePlayerBackend()
        ..onSetProperty = (k, v) async {
          if (k == 'wid' && v == '42') {
            if (!attachStarted.isCompleted) attachStarted.complete();
            await attachGate.future;
          }
        };
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);

      final createFut = coord.onSurfaceCreated(42);
      await attachStarted.future;
      final pauseFut = coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      final resumeFut = coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      attachGate.complete();
      await Future.wait([createFut, pauseFut, resumeFut]);

      expect(backend.ops, contains('prop:wid=42'));
      expect(backend.ops, isNot(contains('prop:vo=null')));
    });

    test('detachForExit blocks subsequent attach, resize, and reapplyPipeline calls', () async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final coord = PlayerLifecycleCoordinator(
        isAndroid: true,
        backend: backend,
        allowBackgroundAudio: true,
        onSetScreenWakelock: (_) {},
      );
      addTearDown(coord.dispose);

      await coord.onSurfaceCreated(42);
      await coord.detachForExit();
      backend.ops.clear();

      await coord.onSurfaceCreated(99);
      coord.onSurfaceChanged(1920, 1080);
      await coord.ensureSurfaceAttached();
      await coord.reapplyPipeline();
      await pumpEventQueue();

      expect(backend.ops, isEmpty);
    });
  });
}
