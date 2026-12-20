import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';

void main() {
  group('PlayerLifecycleCoordinator', () {
    late List<String> calls;
    late bool isPlaying;

    setUp(() {
      calls = [];
      isPlaying = true;
    });

    PlayerLifecycleCoordinator buildCoordinator({
      required bool allowBackgroundAudio,
      Duration backgroundVideoDisableDelay = const Duration(seconds: 60),
      VoidCallback? onWillReenableVideo,
    }) {
      return PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => isPlaying,
        allowBackgroundAudio: allowBackgroundAudio,
        setProperty: (k, v) async => calls.add('prop:$k=$v'),
        pausePlayer: () async {
          isPlaying = false;
          calls.add('pause');
        },
        onSetScreenWakelock: (enabled) => calls.add('wakelock:$enabled'),
        backgroundVideoDisableDelay: backgroundVideoDisableDelay,
        onWillReenableVideo: onWillReenableVideo,
      );
    }

    test('Phone mode (allowBackgroundAudio: true) keeps audio playing on background and detaches surface cleanly', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);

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
      expect(isPlaying, isTrue);
      expect(calls, [
        'wakelock:false',
        'prop:vo=null',
        'prop:wid=0',
      ]);
      calls.clear();

      // Returning to foreground quickly re-attaches surface & restores vo=gpu + wakelock without toggling vid
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      expect(calls, [
        'wakelock:true',
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
      ]);
      coord.dispose();
    });

    test('Phone mode detaches surface cleanly when already paused without crashing', () async {
      isPlaying = false;
      final coord = buildCoordinator(allowBackgroundAudio: true);
      await coord.onSurfaceCreated(7);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(calls, [
        'wakelock:false',
        'prop:vo=null',
        'prop:wid=0',
      ]);
      coord.dispose();
    });

    test('TV mode (allowBackgroundAudio: false) pauses playback and detaches surface on background', () async {
      final coord = buildCoordinator(allowBackgroundAudio: false);
      await coord.onSurfaceCreated(10);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(isPlaying, isFalse);
      expect(calls, [
        'wakelock:false',
        'pause',
        'prop:vid=no',
        'prop:vo=null',
        'prop:wid=0',
      ]);
    });

    test('Phone mode sets vid=no when backgrounded before surface attaches', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);

      expect(calls, [
        'wakelock:false',
        'prop:vid=no',
      ]);
    });

    test('Long background grace timer disables video, and resume re-enables vid=auto before vo=gpu', () async {
      var willReenableCalls = 0;
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 20),
        onWillReenableVideo: () {
          willReenableCalls++;
          calls.add('onWillReenableVideo');
        },
      );

      await coord.onSurfaceCreated(42);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      expect(calls, [
        'wakelock:false',
        'prop:vo=null',
        'prop:wid=0',
      ]);

      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(calls, [
        'wakelock:false',
        'prop:vo=null',
        'prop:wid=0',
        'prop:vid=no',
      ]);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      expect(willReenableCalls, 1);
      expect(calls, [
        'wakelock:true',
        'onWillReenableVideo',
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vid=auto',
        'prop:vo=gpu',
      ]);
      coord.dispose();
    });

    test('Quick resume cancels background grace timer so vid=no never fires', () async {
      var willReenableCalls = 0;
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 30),
        onWillReenableVideo: () => willReenableCalls++,
      );

      await coord.onSurfaceCreated(42);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      await Future<void>.delayed(const Duration(milliseconds: 55));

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
      coord.dispose();
    });

    test('Returning via inactive attaches surface immediately before resumed without enabling wakelock early', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);
      await coord.onSurfaceCreated(42);
      calls.clear();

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
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
      ]);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(coord.isBackgrounded, isFalse);
      expect(calls, ['wakelock:true']);
      coord.dispose();
    });

    test('disableVideoForBackground sets vid=no once and resume re-enables vid=auto before vo=gpu', () async {
      var willReenableCalls = 0;
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        onWillReenableVideo: () => willReenableCalls++,
      );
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
        'prop:vid=auto',
        'prop:vo=gpu',
      ]);
      coord.dispose();
    });

    test('detachForExit cancels pending background grace timer', () async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.detachForExit();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(calls, isEmpty);
      coord.dispose();
    });

    test('dispose cancels pending background grace timer', () async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      coord.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(calls, isEmpty);
    });

    test('inactive cancels pending grace timer before late onSurfaceCreated arrives', () async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 25),
      );
      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.inactive);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(calls, isEmpty);

      await coord.onSurfaceCreated(99);
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
      ]);
      coord.dispose();
    });

    test('resumed without surface cancels stale grace timer so next pause gets full delay', () async {
      final coord = buildCoordinator(
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 60),
      );
      await coord.onSurfaceCreated(42);
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      await Future<void>.delayed(const Duration(milliseconds: 35));
      calls.clear();

      // Resume before surface exists, then pause again after 40ms (> original remaining 25ms)
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(calls, ['wakelock:true']);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(const Duration(milliseconds: 35));
      // Original timer would have expired by now (35+35=70ms > 60ms)
      expect(calls, isNot(contains('prop:vid=no')));

      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(calls, contains('prop:vid=no'));
      coord.dispose();
    });

    test('detachForExit during in-flight surface detach does not leave grace timer running', () async {
      final detachGate = Completer<void>();
      var gateArmed = false;
      final coord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => true,
        allowBackgroundAudio: true,
        backgroundVideoDisableDelay: const Duration(milliseconds: 20),
        setProperty: (k, v) async {
          calls.add('prop:$k=$v');
          if (k == 'vo' && v == 'null' && !gateArmed) {
            gateArmed = true;
            await detachGate.future;
          }
        },
        pausePlayer: () async {},
        onSetScreenWakelock: (enabled) => calls.add('wakelock:$enabled'),
      );

      await coord.onSurfaceCreated(42);
      calls.clear();

      final pausedFuture = coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);

      final exitFuture = coord.detachForExit();
      detachGate.complete();
      await pausedFuture;
      await exitFuture;
      calls.clear();

      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(calls, isEmpty);
      coord.dispose();
    });
  });
}
