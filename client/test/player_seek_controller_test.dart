import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_seek_controller.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_player_backend.dart';

WatchProgressTracker _makeTracker(Duration duration, Duration initialPosition) =>
    WatchProgressTracker(
      videoId: 'v_sub',
      duration: duration,
      initialPosition: initialPosition,
      isLive: false,
      startThreshold: const Duration(seconds: 5),
      heartbeatInterval: const Duration(seconds: 60),
      onReport: ({required videoId, required payload}) async {},
    );

void main() {
  group('PlayerSeekController', () {
    testWidgets('tvSeekBy accumulates debounce window and commits target seek', (tester) async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 10));
      final seeks = <Duration>[];
      final backend = FakePlayerBackend(onSeek: (target) async => seeks.add(target));
      final tracker = _makeTracker(const Duration(seconds: 120), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final interactions = <bool>[];
      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: interactions.add,
      );
      addTearDown(controller.dispose);

      controller.tvSeekBy(10);
      controller.tvSeekBy(10);
      expect(controller.tvPendingSeek, const Duration(seconds: 30));
      expect(interactions, [true, true]);

      await tester.pump(const Duration(milliseconds: 300));
      expect(seeks, [const Duration(seconds: 30)]);
      expect(position.value, const Duration(seconds: 30));
      expect(controller.tvPendingSeek, isNull);
      expect(interactions.last, isFalse);
    });

    test('stale in-flight tvSeekBy does not clobber newer seekToPosition', () async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 10));
      final firstSeekStarted = Completer<void>();
      final firstSeek = Completer<void>();
      final calls = <Duration>[];
      final backend = FakePlayerBackend(
        onSeek: (target) async {
          calls.add(target);
          if (calls.length == 1) {
            firstSeekStarted.complete();
            return firstSeek.future;
          }
        },
      );
      final tracker = _makeTracker(const Duration(seconds: 120), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(controller.dispose);

      controller.tvSeekBy(10);
      await firstSeekStarted.future;
      expect(calls, [const Duration(seconds: 20)]);

      await controller.seekToPosition(const Duration(seconds: 75));
      expect(position.value, const Duration(seconds: 75));

      firstSeek.complete();
      await pumpEventQueue();
      expect(position.value, const Duration(seconds: 75));
      expect(controller.tvPendingSeek, isNull);
    });

    test('drag seek updates preview and commits target position', () async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 5));
      final seeks = <Duration>[];
      final backend = FakePlayerBackend(onSeek: (target) async => seeks.add(target));
      final tracker = _makeTracker(const Duration(seconds: 60), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(controller.dispose);

      controller.beginDragSeek(const Duration(seconds: 25));
      expect(controller.isDragSeeking, isTrue);
      await controller.commitDragSeek(const Duration(seconds: 25));
      expect(controller.isDragSeeking, isFalse);
      expect(position.value, const Duration(seconds: 25));
      expect(seeks, [const Duration(seconds: 25)]);
    });

    test('cancelPendingSeek clears pending target and clamps negative chapter start', () async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 5));
      final seeks = <Duration>[];
      final backend = FakePlayerBackend(onSeek: (target) async => seeks.add(target));
      final tracker = _makeTracker(const Duration(seconds: 60), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(controller.dispose);

      controller.tvSeekBy(10);
      expect(controller.tvPendingSeek, const Duration(seconds: 15));
      controller.cancelPendingSeek();
      expect(controller.tvPendingSeek, isNull);

      await controller.seekToChapter(const VideoChapter(title: 'Intro', startSeconds: -5));
      expect(position.value, Duration.zero);
      expect(seeks, [Duration.zero]);
    });

    test('ignores tvSeekBy when duration is zero and seekToPosition when disabled', () async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 5));
      var canSeek = true;
      var changes = 0;
      final backend = FakePlayerBackend();
      final tracker = _makeTracker(Duration.zero, position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => canSeek,
        onChanged: () => changes++,
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(controller.dispose);

      await controller.seekToPosition(const Duration(seconds: 12));
      expect(position.value, const Duration(seconds: 12));

      controller.tvSeekBy(5);
      expect(controller.tvPendingSeek, isNull);

      canSeek = false;
      final before = changes;
      await controller.seekToPosition(const Duration(seconds: 15));
      expect(changes, before);
      expect(position.value, const Duration(seconds: 12));
    });

    testWidgets('dispose cancels pending tvSeekBy debounce timer', (tester) async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 12));
      final seeks = <Duration>[];
      final backend = FakePlayerBackend(onSeek: (target) async => seeks.add(target));
      final tracker = _makeTracker(const Duration(seconds: 60), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: (_) {},
      );

      controller.tvSeekBy(5);
      expect(controller.tvPendingSeek, const Duration(seconds: 17));
      controller.dispose();
      await tester.pump(const Duration(milliseconds: 300));
      expect(seeks, isEmpty);
    });

    testWidgets('tvSeekBy clears pending seek and absorbs errors when seek throws', (tester) async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 10));
      final backend = FakePlayerBackend(onSeek: (_) async => throw StateError('seek failed'));
      final tracker = _makeTracker(const Duration(seconds: 120), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      var changes = 0;
      final controller = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () => changes++,
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(controller.dispose);

      controller.tvSeekBy(10);
      expect(controller.tvPendingSeek, const Duration(seconds: 20));
      final changesBeforeCommit = changes;
      await tester.pump(const Duration(milliseconds: 300));

      expect(controller.tvPendingSeek, isNull);
      expect(position.value, const Duration(seconds: 10));
      expect(changes, greaterThan(changesBeforeCommit));
    });

    test(
      'seekToPosition and commitDragSeek roll back and resume tracking when seek throws',
      () async {
        final position = ValueNotifier<Duration>(const Duration(seconds: 10));
        final reported = <Map<String, dynamic>>[];
        final backend = FakePlayerBackend(onSeek: (_) async => throw StateError('seek failed'));
        final tracker = WatchProgressTracker(
          videoId: 'v_sub',
          duration: const Duration(seconds: 120),
          initialPosition: position.value,
          isLive: false,
          startThreshold: const Duration(seconds: 5),
          heartbeatInterval: const Duration(seconds: 60),
          onReport: ({required videoId, required payload}) async => reported.add(payload),
        );
        addTearDown(tracker.dispose);
        addTearDown(position.dispose);
        addTearDown(backend.dispose);

        final interactions = <bool>[];
        final controller = PlayerSeekController(
          backend: backend,
          watchTracker: tracker,
          positionListenable: position,
          canSeek: () => true,
          onChanged: () {},
          onSeekInteractionChanged: interactions.add,
        );
        addTearDown(controller.dispose);

        await controller.seekToPosition(const Duration(seconds: 40));
        expect(position.value, const Duration(seconds: 10));
        expect(interactions.last, isFalse);

        // WatchProgressTracker must no longer be stuck in seeking mode.
        tracker.onPlayingChanged(true);
        tracker.onPositionTick(const Duration(seconds: 10));
        tracker.onPositionTick(const Duration(seconds: 16));
        await pumpEventQueue();
        expect(reported, isNotEmpty);

        interactions.clear();
        controller.beginDragSeek(const Duration(seconds: 50));
        await controller.commitDragSeek(const Duration(seconds: 50));
        expect(position.value, const Duration(seconds: 10));
        expect(interactions, [true, false]);
      },
    );

    test(
      'in-flight seekToPosition completing after cancelTimers/dispose does not throw or mutate disposed state',
      () async {
        final seekStarted = Completer<void>();
        final seekGate = Completer<void>();
        final position = ValueNotifier<Duration>(const Duration(seconds: 10));
        final backend = FakePlayerBackend(
          onSeek: (_) {
            if (!seekStarted.isCompleted) seekStarted.complete();
            return seekGate.future;
          },
        );
        final tracker = _makeTracker(const Duration(seconds: 120), position.value);
        late final PlayerSeekController controller;
        var tornDown = false;
        addTearDown(() {
          if (!seekGate.isCompleted) seekGate.complete();
          if (!tornDown) {
            controller.dispose();
            tracker.dispose();
            position.dispose();
          }
        });
        addTearDown(backend.dispose);

        final interactions = <bool>[];
        var changes = 0;
        controller = PlayerSeekController(
          backend: backend,
          watchTracker: tracker,
          positionListenable: position,
          canSeek: () => true,
          onChanged: () => changes++,
          onSeekInteractionChanged: interactions.add,
        );

        final seekFuture = controller.seekToPosition(const Duration(seconds: 40));
        await seekStarted.future;
        expect(interactions, [true]);

        // Simulate PlayerController teardown: cancelTimers invalidates _seekSeq, then dispose resources.
        controller.cancelTimers();
        controller.dispose();
        tornDown = true;
        tracker.dispose();
        position.dispose();

        seekGate.complete();
        await seekFuture;
        expect(changes, 0);
        expect(interactions, [true]);
      },
    );

    testWidgets(
      'failing tvSeekBy does not overwrite newer position ticks emitted while seek is in flight',
      (tester) async {
        final seekGate = Completer<void>();
        final position = ValueNotifier<Duration>(const Duration(seconds: 10));
        final backend = FakePlayerBackend(onSeek: (_) => seekGate.future);
        final tracker = _makeTracker(const Duration(seconds: 120), position.value);
        addTearDown(tracker.dispose);
        addTearDown(position.dispose);
        addTearDown(backend.dispose);

        final interactions = <bool>[];
        final controller = PlayerSeekController(
          backend: backend,
          watchTracker: tracker,
          positionListenable: position,
          canSeek: () => true,
          onChanged: () {},
          onSeekInteractionChanged: interactions.add,
        );
        addTearDown(controller.dispose);

        controller.tvSeekBy(10);
        await tester.pump(const Duration(milliseconds: 300));
        // A newer playback tick arrives before the failed seek completes.
        position.value = const Duration(seconds: 14);
        seekGate.completeError(StateError('seek failed'));
        await tester.pump();

        expect(controller.tvPendingSeek, isNull);
        expect(position.value, const Duration(seconds: 14));
        expect(interactions.last, isFalse);
      },
    );

    test('isSeeking stays true during in-flight seek and clears after completion', () async {
      final position = ValueNotifier<Duration>(const Duration(seconds: 10));
      final seekGate = Completer<void>();
      final backend = FakePlayerBackend(onSeek: (_) => seekGate.future);
      final tracker = _makeTracker(const Duration(seconds: 120), position.value);
      addTearDown(tracker.dispose);
      addTearDown(position.dispose);
      addTearDown(backend.dispose);

      final seek = PlayerSeekController(
        backend: backend,
        watchTracker: tracker,
        positionListenable: position,
        canSeek: () => true,
        onChanged: () {},
        onSeekInteractionChanged: (_) {},
      );
      addTearDown(seek.dispose);

      final fut = seek.seekToPosition(const Duration(seconds: 40));
      expect(seek.isSeeking, isTrue);
      seekGate.complete();
      await fut;
      expect(seek.isSeeking, isFalse);
    });
  });
}
