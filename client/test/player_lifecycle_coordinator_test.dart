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

    PlayerLifecycleCoordinator buildCoordinator({required bool allowBackgroundAudio}) {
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
      );
    }

    test('Phone mode (allowBackgroundAudio: true) keeps audio playing on background and detaches surface cleanly', () async {
      final coord = buildCoordinator(allowBackgroundAudio: true);

      await coord.onSurfaceCreated(42);
      expect(calls, [
        'prop:android-surface-size=1920x1080',
        'prop:wid=42',
        'prop:vo=gpu',
        'prop:hwdec=auto',
        'prop:hwdec-codecs=all',
        'prop:vid=auto',
      ]);
      calls.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();

      expect(calls, isNot(contains('pause')));
      expect(isPlaying, isTrue);
      expect(calls, [
        'wakelock:false',
        'prop:vid=no',
        'prop:vo=null',
        'prop:wid=0',
      ]);
      calls.clear();

      // Returning to foreground re-attaches surface & restores video + wakelock
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(99);

      expect(calls, [
        'wakelock:true',
        'prop:android-surface-size=1920x1080',
        'prop:wid=99',
        'prop:vo=gpu',
        'prop:hwdec=auto',
        'prop:hwdec-codecs=all',
        'prop:vid=auto',
      ]);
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
        'prop:vid=no',
        'prop:vo=null',
        'prop:wid=0',
      ]);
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
  });
}
