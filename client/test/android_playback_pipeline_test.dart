import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:myou_client/player/android_playback_pipeline.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';

PlayerLifecycleCoordinator _makeLifecycleCoord({
  required List<String> ops,
  required bool allowBackgroundAudio,
  AndroidPlaybackPipeline? initialPipeline,
  Duration backgroundVideoDisableDelay = const Duration(seconds: 60),
  Future<void> Function(String k, String v)? onSetProp,
}) {
  final backend = FakePlayerBackend();
  backend.onSetProperty = (key, value) async {
    ops.add('$key=$value');
    if (onSetProp != null) await onSetProp(key, value);
  };
  addTearDown(backend.dispose);
  return PlayerLifecycleCoordinator(
    isAndroid: true,
    backend: backend,
    allowBackgroundAudio: allowBackgroundAudio,
    initialPipeline: initialPipeline,
    onSetScreenWakelock: (_) {},
    backgroundVideoDisableDelay: backgroundVideoDisableDelay,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AndroidPlaybackPipeline & helpers', () {
    test('isDirectSurfaceFailureLog detects VO, chain, and SW fallback failures', () {
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vo',
          'Error opening/initializing the selected video_out (--vo) device.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'cplayer',
          'Could not initialize video chain.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog('vd', 'Using software decoding.'),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'VO/MEDIACODEC_EMBED',
          'Surface ERROR during reconfig',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog('cplayer', 'Playing normally'),
        isFalse,
      );
      expect(AndroidPlaybackPipeline.isDirectSurfaceFailureLog('   ', '   '), isFalse);
    });

    test('formatDiagnosticsBadge formats live values and defaults cleanly', () {
      final live = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: 'mediacodec',
        currentVo: 'mediacodec_embed',
        videoCodec: 'vp9 (Profile 0)',
        droppedFrames: 3,
      );
      expect(live.codecLabel, 'VP9');
      expect(live.decoderLabel, 'HW: mediacodec');
      expect(live.voLabel, 'vo: mediacodec_embed');
      expect(live.dropsLabel, '3 drops');

      final sw = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.gpuCopy,
        hwdecCurrent: 'no',
        currentVo: 'gpu',
        videoCodec: 'av01',
        droppedFrames: -2,
      );
      expect(sw.codecLabel, 'AV1');
      expect(sw.decoderLabel, 'SW');
      expect(sw.voLabel, 'vo: gpu');
      expect(sw.dropsLabel, '0 drops');

      final fallbackAndroid = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        isAndroid: true,
      );
      expect(fallbackAndroid.codecLabel, '--');
      expect(fallbackAndroid.decoderLabel, 'HW: mediacodec');
      expect(fallbackAndroid.voLabel, 'vo: mediacodec_embed');

      final fallbackDesktop = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        isAndroid: false,
      );
      expect(fallbackDesktop.decoderLabel, 'HW: auto');
      expect(fallbackDesktop.voLabel, 'vo: gpu');
    });

    test(
      'computeVideoAspectRatio handles aspect, display size, rotation, clamping, and fallback',
      () {
        expect(
          computeVideoAspectRatio(aspect: 2.39, width: 1920, height: 1080),
          closeTo(2.39, 0.001),
        );
        expect(
          computeVideoAspectRatio(displayWidth: 1440, displayHeight: 1080),
          closeTo(4 / 3, 0.001),
        );
        expect(
          computeVideoAspectRatio(width: 1920, height: 1080, rotate: 90),
          closeTo(9 / 16, 0.001),
        );
        expect(
          computeVideoAspectRatio(width: 1920, height: 1080, rotate: -90),
          closeTo(9 / 16, 0.001),
        );
        expect(
          computeVideoAspectRatio(width: 1920, height: 1080, rotate: 180),
          closeTo(16 / 9, 0.001),
        );
        expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 90), closeTo(9 / 16, 0.001));
        expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 270), closeTo(9 / 16, 0.001));
        expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 180), closeTo(16 / 9, 0.001));
        expect(
          computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: 90),
          closeTo(9 / 16, 0.001),
        );
        expect(
          computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: -90),
          closeTo(9 / 16, 0.001),
        );
        expect(
          computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: 180),
          closeTo(16 / 9, 0.001),
        );
        expect(computeVideoAspectRatio(aspect: 10.0), 4.0);
        expect(computeVideoAspectRatio(aspect: 0.1), 0.25);
        expect(computeVideoAspectRatio(width: 0, height: 0), closeTo(16 / 9, 0.001));
        expect(computeVideoAspectRatio(aspect: double.nan), closeTo(16 / 9, 0.001));
      },
    );
  });

  group('PlayerLifecycleCoordinator with pipelineProvider', () {
    testWidgets(
      'attaches directSurface, fast re-attaches on quick resume, and re-enables vid after long pause',
      (tester) async {
        final ops = <String>[];
        final coord = _makeLifecycleCoord(
          ops: ops,
          allowBackgroundAudio: true,
          initialPipeline: AndroidPlaybackPipeline.directSurface,
          backgroundVideoDisableDelay: const Duration(milliseconds: 20),
        );
        addTearDown(coord.dispose);

        await coord.onSurfaceCreated(101);
        expect(ops, [
          'android-surface-size=1920x1080',
          'wid=101',
          'hwdec=mediacodec',
          'hwdec-codecs=all',
          'vo=mediacodec_embed',
          'vid=auto',
        ]);
        ops.clear();

        // directSurface disables video immediately on background (vid=no, vo=null, wid=0)
        // to avoid CPU software decode stalls; resume re-enables vo=mediacodec_embed before vid=auto.
        await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
        await coord.onSurfaceDestroyed();
        expect(ops, ['vid=no', 'vo=null', 'wid=0']);
        ops.clear();

        await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
        await coord.onSurfaceCreated(102);
        expect(ops, [
          'android-surface-size=1920x1080',
          'wid=102',
          'vo=mediacodec_embed',
          'vid=auto',
        ]);
        ops.clear();

        // Live pipeline switch disconnects previous VO before attaching gpu/mediacodec-copy
        coord.setPipeline(AndroidPlaybackPipeline.gpuCopy);
        await coord.reapplyPipeline();
        expect(ops, [
          'vo=null',
          'android-surface-size=1920x1080',
          'wid=102',
          'hwdec=mediacodec-copy',
          'hwdec-codecs=all',
          'vo=gpu',
          'vid=auto',
        ]);
        ops.clear();

        // gpuCopy still uses the 60s warm-video grace timer on quick resume.
        await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
        await coord.onSurfaceDestroyed();
        expect(ops, ['vo=null', 'wid=0']);
        ops.clear();

        await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
        await coord.onSurfaceCreated(103);
        expect(ops, ['android-surface-size=1920x1080', 'wid=103', 'vo=gpu']);
        ops.clear();

        // Long background grace timer on gpuCopy -> vid=no -> resume re-enables vo=gpu before vid=auto
        await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
        await coord.onSurfaceDestroyed();
        await tester.pump(const Duration(milliseconds: 45));
        expect(ops, ['vo=null', 'wid=0', 'vid=no']);
        ops.clear();

        await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
        await coord.onSurfaceCreated(104);
        expect(ops, ['android-surface-size=1920x1080', 'wid=104', 'vo=gpu', 'vid=auto']);
      },
    );

    test(
      'aborts re-attach when backgrounded, destroyed, or disposed while awaiting vo=null',
      () async {
        final ops = <String>[];
        var voNullStarted = Completer<void>();
        var voNullGate = Completer<void>();
        var gateVoNull = false;
        final coord = _makeLifecycleCoord(
          ops: ops,
          allowBackgroundAudio: true,
          initialPipeline: AndroidPlaybackPipeline.directSurface,
          onSetProp: (k, v) async {
            if (gateVoNull && k == 'vo' && v == 'null') {
              gateVoNull = false;
              voNullStarted.complete();
              await voNullGate.future;
            }
          },
        );

        // Background while vo=null is in flight -> still detaches wid=0 cleanly
        await coord.onSurfaceCreated(201);
        ops.clear();
        gateVoNull = true;
        coord.setPipeline(AndroidPlaybackPipeline.gpuCopy);
        final r1 = coord.reapplyPipeline();
        await voNullStarted.future;
        final p1 = coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
        voNullGate.complete();
        await Future.wait([r1, p1]);
        expect(ops, ['vo=null', 'wid=0']);

        // Surface destroyed while vo=null is in flight -> must NOT reattach destroyed wid, clears wid=0
        voNullStarted = Completer<void>();
        voNullGate = Completer<void>();
        coord.setPipeline(AndroidPlaybackPipeline.directSurface);
        await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
        await coord.onSurfaceCreated(202);
        ops.clear();
        gateVoNull = true;
        coord.setPipeline(AndroidPlaybackPipeline.gpuCopy);
        final r2 = coord.reapplyPipeline();
        await voNullStarted.future;
        final d2 = coord.onSurfaceDestroyed();
        voNullGate.complete();
        await Future.wait([r2, d2]);
        expect(ops, ['vo=null', 'wid=0']);

        // Dispose while vo=null is in flight -> must NOT reattach after dispose
        voNullStarted = Completer<void>();
        voNullGate = Completer<void>();
        coord.setPipeline(AndroidPlaybackPipeline.directSurface);
        await coord.onSurfaceCreated(203);
        ops.clear();
        gateVoNull = true;
        coord.setPipeline(AndroidPlaybackPipeline.gpuCopy);
        addTearDown(coord.dispose);
        final r3 = coord.reapplyPipeline();
        await voNullStarted.future;
        coord.dispose();
        voNullGate.complete();
        await r3;
        expect(ops, ['vo=null']);
      },
    );

    test(
      'TV mode with pipelineProvider sends vid=no and wid=0 on interrupted switch destroy',
      () async {
        final ops = <String>[];
        final voNullStarted = Completer<void>();
        final voNullGate = Completer<void>();
        var gateVoNull = false;
        final coord = _makeLifecycleCoord(
          ops: ops,
          allowBackgroundAudio: false,
          initialPipeline: AndroidPlaybackPipeline.directSurface,
          onSetProp: (k, v) async {
            if (gateVoNull && k == 'vo' && v == 'null') {
              gateVoNull = false;
              voNullStarted.complete();
              await voNullGate.future;
            }
          },
        );
        addTearDown(coord.dispose);

        await coord.onSurfaceCreated(301);
        expect(ops, [
          'android-surface-size=1920x1080',
          'wid=301',
          'hwdec=mediacodec',
          'hwdec-codecs=all',
          'vo=mediacodec_embed',
          'vid=auto',
        ]);
        ops.clear();

        gateVoNull = true;
        coord.setPipeline(AndroidPlaybackPipeline.gpuCopy);
        final r = coord.reapplyPipeline();
        await voNullStarted.future;
        final d = coord.onSurfaceDestroyed();
        voNullGate.complete();
        await Future.wait([r, d]);
        expect(ops, ['vo=null', 'vid=no', 'wid=0']);
      },
    );
  });

  group('waitForLoadedVideoTrack', () {
    test('returns ready immediately when initialTracks has a real video track', () async {
      final result = await MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: Tracks(video: [VideoTrack('1', null, null)]),
        tracksStream: const Stream.empty(),
        errorStream: const Stream.empty(),
        abortSignal: Completer<void>().future,
      );
      expect(result, VideoTrackWaitResult.ready);
    });

    test('ignores auto/no tracks and completes ready when a real track arrives', () async {
      final tracksCtrl = StreamController<Tracks>.broadcast();
      final errCtrl = StreamController<String>.broadcast();
      addTearDown(tracksCtrl.close);
      addTearDown(errCtrl.close);
      final waitReady = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: Tracks(video: [VideoTrack.auto(), VideoTrack.no()]),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      tracksCtrl.add(Tracks(video: [VideoTrack.auto(), VideoTrack.no()]));
      await pumpEventQueue();
      tracksCtrl.add(
        Tracks(video: [VideoTrack.auto(), VideoTrack.no(), VideoTrack('1', null, null)]),
      );
      expect(await waitReady, VideoTrackWaitResult.ready);
    });

    test('returns error, aborted, or timedOut on fatal error, abort, close, or timeout', () async {
      final tracksCtrl = StreamController<Tracks>.broadcast();
      final errCtrl = StreamController<String>.broadcast();
      addTearDown(tracksCtrl.close);
      addTearDown(errCtrl.close);

      final waitErr = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      errCtrl.add('Failed to open stream');
      expect(await waitErr, VideoTrackWaitResult.error);

      final abortCtrl = Completer<void>();
      final waitAbort = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: abortCtrl.future,
        timeout: const Duration(seconds: 5),
      );
      abortCtrl.complete();
      expect(
        await waitAbort.timeout(const Duration(milliseconds: 200)),
        VideoTrackWaitResult.aborted,
      );

      final closingTracks = StreamController<Tracks>();
      final waitDone = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: closingTracks.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      await closingTracks.close();
      expect(await waitDone, VideoTrackWaitResult.aborted);

      final waitTimeout = await MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
        timeout: const Duration(milliseconds: 20),
      );
      expect(waitTimeout, VideoTrackWaitResult.timedOut);
    });

    test(
      'MediaKitPlayerBackend.waitForLoadedVideoTrack ignores non-fatal errorStream messages',
      () async {
        final tracksCtrl = StreamController<Tracks>.broadcast();
        final errCtrl = StreamController<String>.broadcast();
        addTearDown(tracksCtrl.close);
        addTearDown(errCtrl.close);

        final wait = MediaKitPlayerBackend.waitForLoadedVideoTrack(
          initialTracks: const Tracks(),
          tracksStream: tracksCtrl.stream,
          errorStream: errCtrl.stream,
          abortSignal: Completer<void>().future,
        );

        errCtrl.add('Invalid NAL unit size, decoding error');
        await pumpEventQueue();
        tracksCtrl.add(Tracks(video: [VideoTrack('1', null, null)]));
        expect(await wait, VideoTrackWaitResult.ready);

        // Fatal open errors still abort immediately and expose the error string
        String? capturedError;
        final fatalWait = MediaKitPlayerBackend.waitForLoadedVideoTrack(
          initialTracks: const Tracks(),
          tracksStream: tracksCtrl.stream,
          errorStream: errCtrl.stream,
          abortSignal: Completer<void>().future,
          onFatalError: (err) => capturedError = err,
        );
        errCtrl.add('  HTTP error 403 Forbidden  ');
        expect(await fatalWait, VideoTrackWaitResult.error);
        expect(capturedError, 'HTTP error 403 Forbidden');
      },
    );
  });
}
