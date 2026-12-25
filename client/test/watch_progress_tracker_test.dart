import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';

void main() {
  group('WatchProgressTracker', () {
    test('accidental tap (< 5s playback then exit) sends 0 reports', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid1',
        duration: const Duration(seconds: 120),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 2));
      tracker.onPositionTick(const Duration(seconds: 4));
      tracker.onExit();

      expect(reports, isEmpty);
    });

    test('starts after 5s of active playback and scales down to 40% for short videos', () {
      final reports = <Map<String, dynamic>>[];
      final normal = WatchProgressTracker(
        videoId: 'vid_normal',
        duration: const Duration(seconds: 120),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(normal.dispose);

      normal.onPlayingChanged(true);
      normal.onPositionTick(const Duration(seconds: 3));
      expect(reports, isEmpty);
      normal.onPositionTick(const Duration(seconds: 5));
      expect(reports.length, 1);
      expect(reports.single['event'], 'start');
      expect(reports.single['st'], 0.0);
      expect(reports.single['et'], 5.0);
      expect(reports.single['positionSec'], 5.0);
      expect(reports.single['durationSec'], 120.0);

      final shortReports = <Map<String, dynamic>>[];
      final shortTracker = WatchProgressTracker(
        videoId: 'vid_short',
        duration: const Duration(seconds: 6),
        onReport: ({required videoId, required payload}) async {
          shortReports.add(payload);
        },
      );
      addTearDown(shortTracker.dispose);

      shortTracker.onPlayingChanged(true);
      shortTracker.onPositionTick(const Duration(milliseconds: 2000));
      expect(shortReports, isEmpty);
      shortTracker.onPositionTick(const Duration(milliseconds: 2400));
      expect(shortReports.length, 1);
      expect(shortReports.single['event'], 'start');
      expect(shortReports.single['et'], 2.4);
    });

    testWidgets(
      'heartbeat fires contiguous progress segments while playing and pauses when paused/buffering',
      (tester) async {
        final reports = <Map<String, dynamic>>[];
        final tracker = WatchProgressTracker(
          videoId: 'vid_hb',
          duration: const Duration(seconds: 300),
          startThreshold: const Duration(milliseconds: 500),
          heartbeatInterval: const Duration(milliseconds: 80),
          onReport: ({required videoId, required payload}) async {
            reports.add(payload);
          },
        );
        addTearDown(tracker.dispose);

        tracker.onPlayingChanged(true);
        tracker.onPositionTick(const Duration(seconds: 1));
        expect(reports.length, 1);
        expect(reports.first['event'], 'start');
        expect(reports.first['st'], 0.0);
        expect(reports.first['et'], 1.0);

        tracker.onPositionTick(const Duration(seconds: 61));
        await tester.pump(const Duration(milliseconds: 110));
        expect(reports.length, 2);
        expect(reports[1]['event'], 'progress');
        expect(reports[1]['st'], 1.0);
        expect(reports[1]['et'], 61.0);

        // Buffering suppresses heartbeat
        tracker.onBufferingChanged(true);
        tracker.onPositionTick(const Duration(seconds: 80));
        await tester.pump(const Duration(milliseconds: 110));
        expect(reports.length, 2);

        // Pause flushes segment
        tracker.onBufferingChanged(false);
        tracker.onPlayingChanged(false);
        expect(reports.length, 3);
        expect(reports[2]['event'], 'pause');
        expect(reports[2]['st'], 61.0);
        expect(reports[2]['et'], 80.0);

        // No heartbeat while paused
        await tester.pump(const Duration(milliseconds: 110));
        expect(reports.length, 3);

        // Exit immediately after pause emits st == et so server evicts without duplicate watchtime
        tracker.onExit();
        expect(reports.length, 4);
        expect(reports[3]['event'], 'exit');
        expect(reports[3]['st'], 80.0);
        expect(reports[3]['et'], 80.0);
      },
    );

    testWidgets(
      'manual seek flushes prior segment without claiming skipped gap and ignores pre-start seek',
      (tester) async {
        final reports = <Map<String, dynamic>>[];
        final tracker = WatchProgressTracker(
          videoId: 'vid_seek',
          duration: const Duration(seconds: 600),
          heartbeatInterval: const Duration(milliseconds: 80),
          onReport: ({required videoId, required payload}) async {
            reports.add(payload);
          },
        );
        addTearDown(tracker.dispose);

        // Pre-start seek does not trigger start
        tracker.onPlayingChanged(true);
        tracker.onPositionTick(const Duration(seconds: 1));
        tracker.onSeekStart();
        tracker.onSeekCommit(const Duration(seconds: 1), const Duration(seconds: 100));
        expect(reports, isEmpty);

        // Play 100 -> 105 (start), then 105 -> 140, then seek 140 -> 300
        tracker.onPositionTick(const Duration(seconds: 104));
        expect(reports.length, 1);
        expect(reports[0]['event'], 'start');
        expect(reports[0]['st'], 100.0);
        expect(reports[0]['et'], 104.0);

        tracker.onPositionTick(const Duration(seconds: 140));
        tracker.onSeekStart();
        tracker.onSeekCommit(const Duration(seconds: 140), const Duration(seconds: 300));
        expect(reports.length, 2);
        expect(reports[1]['event'], 'seek');
        expect(reports[1]['st'], 104.0);
        expect(reports[1]['et'], 140.0);
        expect(reports[1]['positionSec'], 300.0);

        // Next heartbeat reports 300 -> 360
        tracker.onPositionTick(const Duration(seconds: 360));
        await tester.pump(const Duration(milliseconds: 110));
        expect(reports.length, 3);
        expect(reports[2]['event'], 'progress');
        expect(reports[2]['st'], 300.0);
        expect(reports[2]['et'], 360.0);
      },
    );

    test('completion (>= 95% or <= 2s remaining) sends ended once and exit does not duplicate', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_end',
        duration: const Duration(seconds: 100),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      tracker.onPositionTick(const Duration(seconds: 95));

      expect(reports.length, 2);
      expect(reports[1]['event'], 'ended');
      expect(reports[1]['et'], 100.0);
      expect(reports[1]['positionSec'], 100.0);

      // Subsequent ticks and exit do not duplicate ended
      tracker.onPositionTick(const Duration(seconds: 99));
      tracker.onExit();
      expect(reports.length, 2);
    });

    test('quality switch / retry preserves sessionId and suppresses spurious pause/seek/exit', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_reload',
        duration: const Duration(seconds: 300),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      final firstSessionId = reports.single['sessionId'];

      tracker.onStreamReloadStart();
      tracker.onPlayingChanged(false);
      tracker.onPositionTick(const Duration(seconds: 0));
      tracker.onStreamReloadEnd(const Duration(seconds: 5));
      tracker.onPlayingChanged(true);
      expect(reports.length, 1);

      tracker.onPositionTick(const Duration(seconds: 25));
      tracker.onExit();
      expect(reports.length, 2);
      expect(reports[1]['event'], 'exit');
      expect(reports[1]['sessionId'], firstSessionId);
      expect(reports[1]['et'], 25.0);
    });

    test('app backgrounding pauses only when willPause is true', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_bg',
        duration: const Duration(seconds: 300),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      tracker.onPositionTick(const Duration(seconds: 20));

      tracker.onAppBackgrounded(willPause: false);
      expect(reports.length, 1);

      tracker.onAppBackgrounded(willPause: true);
      expect(reports.length, 2);
      expect(reports[1]['event'], 'pause');
      expect(reports[1]['et'], 20.0);
    });

    test('live stream starts after threshold and never triggers ended', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_live',
        duration: Duration.zero,
        isLive: true,
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      tracker.onPositionTick(const Duration(seconds: 1000));
      expect(reports.length, 1);
      expect(reports.single['event'], 'start');
      expect(reports.single['isLive'], isTrue);
      expect(reports.single['durationSec'], 0.0);
    });

    test('duplicate onPlayingChanged(false) does not emit duplicate pause pings', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_dup_pause',
        duration: const Duration(seconds: 300),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      tracker.onPositionTick(const Duration(seconds: 25));

      tracker.onPlayingChanged(false);
      tracker.onPlayingChanged(false);
      tracker.onAppBackgrounded(willPause: true);

      expect(reports.where((r) => r['event'] == 'pause').length, 1);
    });

    test('onStreamReloadEnd forward jump > 10s resets segment start', () {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_reload_jump',
        duration: const Duration(seconds: 600),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 5));
      tracker.onPositionTick(const Duration(seconds: 20));

      tracker.onStreamReloadStart();
      tracker.onStreamReloadEnd(const Duration(seconds: 120));
      tracker.onPositionTick(const Duration(seconds: 135));
      tracker.onExit();

      expect(reports.length, 2);
      expect(reports[1]['event'], 'exit');
      expect(reports[1]['st'], 120.0);
      expect(reports[1]['et'], 135.0);
    });

    testWidgets('onSeekCancel resumes progress heartbeats after aborted seek', (tester) async {
      final events = <String>[];
      final tracker = WatchProgressTracker(
        videoId: 'vid_seek_cancel',
        duration: const Duration(seconds: 300),
        startThreshold: const Duration(seconds: 1),
        heartbeatInterval: const Duration(milliseconds: 40),
        onReport: ({required videoId, required payload}) async {
          events.add(payload['event'] as String);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(Duration.zero);
      tracker.onPositionTick(const Duration(seconds: 2));
      expect(events, ['start']);

      tracker.onSeekStart();
      tracker.onPositionTick(const Duration(seconds: 10));
      await tester.pump(const Duration(milliseconds: 70));
      expect(events, ['start']);

      tracker.onSeekCancel();
      tracker.onPositionTick(const Duration(seconds: 12));
      await tester.pump(const Duration(milliseconds: 80));
      expect(events, contains('progress'));
    });

    test('starts segment at initialPosition instead of 0', () async {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: '_qiwIU7-lR4',
        duration: const Duration(seconds: 900),
        initialPosition: const Duration(seconds: 500),
        startThreshold: const Duration(seconds: 5),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 503));
      tracker.onPositionTick(const Duration(seconds: 506));
      await pumpEventQueue();

      expect(reports, hasLength(1));
      expect(reports.first['event'], 'start');
      expect(reports.first['st'], 500.0);
      expect(reports.first['et'], 506.0);
    });
  });
}
