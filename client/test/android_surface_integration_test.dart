import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const video = RecommendedVideo(
    id: 'vid_zc',
    title: 'Zero Copy Test Video',
    channel: 'Test Channel',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_zc',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/vid_zc?itag=137'),
    ],
    audioUrl: 'http://proxy/stream/vid_zc?itag=140',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PlayerScreen zero-copy integration', () {
    testWidgets('attaches directSurface and updates aspect ratio dynamically', (tester) async {
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = FakeDiagnosticsPlayerBackend()
        ..mockVideoHeight = 1080
        ..propValues.addAll({
          'hwdec-current': 'mediacodec',
          'current-vo': 'mediacodec_embed',
          'video-codec': 'vp9',
          'vo-drop-frame-count': '0',
        });
      addTearDown(backend.dispose);
      final settings = AppSettingsService(initialShowPlayerDiagnostics: false);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            child: PlayerScreen(
              video: video,
              proxyClient: proxy,
              settingsService: settings,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(501);
      await tester.pump();

      expect(backend.hwdecCalls.first, 'mediacodec');
      expect(backend.props, contains('hwdec=mediacodec'));
      expect(backend.props, contains('vo=mediacodec_embed'));
      expect(backend.openCalls, 1);

      backend.emitAspectRatio(4 / 3);
      await tester.pump();
      final ratioWidget = tester.widget<AspectRatio>(
        find.byKey(const Key('android_video_aspect_ratio')),
      );
      expect(ratioWidget.aspectRatio, closeTo(4 / 3, 0.001));
    });

    testWidgets(
      'falls back to gpu/mediacodec-copy once on direct-surface failure log and ignores repeat',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeDiagnosticsPlayerBackend()
          ..mockVideoHeight = 1080
          ..propValues.addAll({
            'hwdec-current': 'mediacodec',
            'current-vo': 'mediacodec_embed',
            'video-codec': 'vp9',
            'vo-drop-frame-count': '0',
          });
        addTearDown(backend.dispose);
        final settings = AppSettingsService(initialShowPlayerDiagnostics: false);
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              child: PlayerScreen(
                video: video,
                proxyClient: proxy,
                settingsService: settings,
                isTv: false,
              ),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(501);
        await tester.pump();
        expect(backend.openCalls, 1);

        backend.props.clear();
        backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(backend.hwdecCalls.last, 'mediacodec-copy');
        expect(backend.props, contains('vo=null'));
        expect(backend.props, contains('hwdec=mediacodec-copy'));
        expect(backend.props, contains('vo=gpu'));
        expect(backend.openCalls, 2);

        backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed again');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(backend.openCalls, 2);
      },
    );

    testWidgets(
      'diagnostics pill is hidden when setting is off and shown live without overflow at 360x800 when on',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeDiagnosticsPlayerBackend()
          ..mockVideoHeight = 1080
          ..propValues.addAll({
            'hwdec-current': 'mediacodec',
            'current-vo': 'mediacodec_embed',
            'video-codec': 'vp9 (Profile 0)',
            'vo-drop-frame-count': '2',
          });
        addTearDown(backend.dispose);
        final settings = AppSettingsService(initialShowPlayerDiagnostics: false);
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              child: PlayerScreen(
                video: video,
                proxyClient: proxy,
                settingsService: settings,
                isTv: false,
              ),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(601);
        await tester.pump();
        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_diagnostics_pill')), findsNothing);

        await settings.setShowPlayerDiagnostics(true);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('player_diagnostics_pill')), findsOneWidget);
        expect(find.textContaining('1080p'), findsOneWidget);
        expect(find.textContaining('VP9'), findsOneWidget);
        expect(find.textContaining('HW: mediacodec'), findsOneWidget);
        expect(find.textContaining('vo: mediacodec_embed'), findsOneWidget);
        expect(find.textContaining('2 drops'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('mid-playback fallback switches pipeline without reopening stream', (tester) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend()
        ..mockVideoHeight = 0
        ..propValues.addAll({
          'hwdec-current': 'mediacodec',
          'current-vo': 'mediacodec_embed',
          'video-codec': 'h264',
          'vo-drop-frame-count': '0',
        });
      final settings = AppSettingsService(initialShowPlayerDiagnostics: true);
      addTearDown(settings.dispose);
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            child: PlayerScreen(
              video: video,
              proxyClient: proxy,
              settingsService: settings,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(701);
      await tester.pump();
      backend.emitFirstFrame(true);
      await tester.pumpAndSettle();

      // videoHeight == 0 falls back to selected stream height (1080p), not 0p
      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('0p'), findsNothing);
      expect(backend.openCalls, 1);

      backend.props.clear();
      backend.propValues['hwdec-current'] = 'mediacodec-copy';
      backend.propValues['current-vo'] = 'gpu';
      backend.emitLog('vo/mediacodec_embed', 'Surface failed mid-playback');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 1);
      expect(backend.hwdecCalls.last, 'mediacodec-copy');
      expect(backend.props, contains('vo=null'));
      expect(backend.props, contains('hwdec=mediacodec-copy'));
      expect(backend.props, contains('vo=gpu'));
      expect(find.textContaining('vo: gpu'), findsOneWidget);
      expect(find.textContaining('HW: mediacodec-copy'), findsOneWidget);
    });

    testWidgets('non-Android PlayerScreen suppresses setAndroidHwdec and fallback', (tester) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend();
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: false,
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pump();

      expect(backend.hwdecCalls, isEmpty);
      backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.hwdecCalls, isEmpty);
      expect(backend.openCalls, 1);
    });

    testWidgets('fallback reopen aborts if player exits while awaiting reapplyPipeline', (
      tester,
    ) async {
      final voNullStarted = Completer<void>();
      final voNullGate = Completer<void>();
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend();
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);
      var gateVoNull = false;
      backend.onSetProperty = (k, v) async {
        if (gateVoNull && k == 'vo' && v == 'null') {
          gateVoNull = false;
          voNullStarted.complete();
          await voNullGate.future;
        }
      };

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(801);
      await tester.pump();
      expect(backend.openCalls, 1);

      gateVoNull = true;
      backend.emitLog('vo/mediacodec_embed', 'Surface error during load');
      await voNullStarted.future;

      // User exits while vo=null is in flight -> fallback must NOT reopen
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pump();
      voNullGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 1);
    });

    testWidgets('cached resolve waits for Android surface attach before calling backend.open()', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend();
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      // resolveVideo finished immediately, but surface hasn't been created yet -> open() must wait!
      expect(backend.openCalls, 0);

      backend.onSurfaceCreatedCb?.call(901);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(backend.props, contains('vo=mediacodec_embed'));
      expect(backend.props, contains('vid=auto'));
      expect(backend.openCalls, 1);
    });

    testWidgets('recovers via auto-retry when cplayer logs No video or audio streams selected.', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend();
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 20)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(902);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.openCalls, 1);

      backend.emitLog('cplayer', 'No video or audio streams selected.');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 2);
    });

    testWidgets('recovers via auto-retry when cplayer logs no audio or video data played', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final backend = FakeDiagnosticsPlayerBackend();
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 20)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(903);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.openCalls, 1);

      backend.emitLog('cplayer', 'finished playback, no audio or video data played (reason 4)');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 2);
    });

    testWidgets('fatal cplayer error during fallback reapplyPipeline does not abort fallback reopen', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      final voNullGate = Completer<void>();
      var gateHit = false;
      final backend = FakeDiagnosticsPlayerBackend()
        ..onSetProperty = (key, value) async {
          if (key == 'vo' && value == 'null' && !gateHit) {
            gateHit = true;
            await voNullGate.future;
          }
        };
      addTearDown(backend.dispose);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            timing: const PlayerTiming(errorRetryDelay: Duration(milliseconds: 10)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(902);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.openCalls, 1);

      // Exhaust the single auto-retry first so a racing fatal error would normally show error overlay
      backend.emitLog('cplayer', 'Failed to open http://proxy/stream/vid_zc');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.openCalls, 2);

      // Trigger direct-surface fallback and hold reapplyPipeline() at vo=null
      backend.emitLog('vo/mediacodec_embed', 'Surface ERROR during reconfig');
      await tester.pump();
      expect(gateHit, isTrue);

      // Fatal error arrives while vo=null is still in flight
      backend.emitLog('cplayer', 'No video or audio streams selected.');
      await tester.pump();

      // Release vo=null gate; fallback must still reopen on gpu/mediacodec-copy with no error overlay
      voNullGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.openCalls, 3);
      expect(backend.hwdecCalls, contains('mediacodec-copy'));
      expect(find.text('No video or audio streams selected.'), findsNothing);
    });

    testWidgets(
      'diagnostics pill shows -- for missing codec and omits resolution when height is unknown',
      (tester) async {
        final settings = AppSettingsService();
        addTearDown(settings.dispose);
        await settings.load();
        await settings.setShowPlayerDiagnostics(true);

        final resolveCompleter = Completer<ResolvedStreamData>();
        addTearDown(() {
          if (!resolveCompleter.isCompleted) resolveCompleter.complete(resolved);
        });
        final proxy = FakeProxyClient(
          onCheckHealth: (_) async => true,
          onResolve: (_, _) => resolveCompleter.future,
        );
        final backend = FakeDiagnosticsPlayerBackend();
        addTearDown(backend.dispose);
        addTearDown(proxy.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              child: PlayerScreen(
                video: video,
                proxyClient: proxy,
                isTv: true,
                settingsService: settings,
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.byKey(const Key('player_diagnostics_pill')), findsOneWidget);
        expect(find.text('--'), findsOneWidget);
        expect(find.text('1080p'), findsNothing);
        expect(find.text('H264'), findsNothing);

        resolveCompleter.complete(resolved);
        await tester.pump();
      },
    );
  });
}
