import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

FakeProxyClient _createStreamStallProxy({
  ResolvedStreamData? resolved,
  Completer<ResolvedStreamData>? pendingResolve,
}) => FakeProxyClient(
  onResolve: (_, _) => pendingResolve != null ? pendingResolve.future : Future.value(resolved!),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid_stall',
    title: 'Stall Test Video',
    channel: 'Test Channel',
    thumbnailUrl: '',
    durationSeconds: 240,
    durationText: '4:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_stall',
    isLive: false,
    durationSeconds: 240,
    videoStreams: [
      VideoStreamOption(
        height: 720,
        formatId: '136',
        url: 'http://proxy/stream/vid_stall?itag=136',
      ),
    ],
    audioUrl: 'http://proxy/stream/vid_stall?itag=140',
  );

  test(
    'MediaKitPlayerBackend.buildMpvDefaultProperties sets network-timeout=12 alongside stream-lavf-o',
    () {
      final androidProps = MediaKitPlayerBackend.buildMpvDefaultProperties(
        isAndroid: true,
        androidHwdec: 'mediacodec',
      );
      expect(androidProps, contains(('network-timeout', '12')));
      expect(androidProps, contains(('stream-lavf-o', 'reconnect=1,reconnect_delay_max=5')));
      expect(androidProps, contains(('hwdec', 'mediacodec')));
      expect(androidProps.any((e) => e.$1 == 'tls-verify'), isFalse);

      final desktopProps = MediaKitPlayerBackend.buildMpvDefaultProperties(
        isAndroid: false,
        androidHwdec: 'mediacodec',
      );
      expect(desktopProps, contains(('network-timeout', '12')));
      expect(desktopProps.any((e) => e.$1 == 'hwdec'), isFalse);
    },
  );

  testWidgets(
    'PlayerScreen ignores software-decoding fallback log while backgrounded and keeps mediacodec_embed',
    (tester) async {
      final proxy = _createStreamStallProxy(resolved: resolved);
      addTearDown(proxy.dispose);
      final backend = FakeDiagnosticsPlayerBackend(
        currentDuration: const Duration(seconds: 240),
        mockVideoHeight: 720,
      );
      addTearDown(backend.dispose);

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
      backend.onSurfaceCreatedCb?.call(101);
      await tester.pump();
      backend.emitFirstFrame(true);
      await tester.pumpAndSettle();

      expect(backend.hwdecCalls, ['mediacodec']);

      addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await backend.onSurfaceDestroyedCb?.call();
      await tester.pump();

      // Transient SW decode log emitted while backgrounded/surface hidden must NOT trigger fallback.
      backend.emitLog('vd', 'Using software decoding.');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(backend.hwdecCalls, ['mediacodec']);
      expect(backend.openCalls, 1);

      // Also suppress fallback during inactive (isSurfaceHidden == false, isBackgrounded == true).
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      backend.emitLog('vd', 'Using software decoding.');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));

      expect(backend.hwdecCalls, ['mediacodec']);
      expect(backend.openCalls, 1);

      // Resume re-attaches zero-copy mediacodec_embed cleanly.
      backend.props.clear();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      backend.onSurfaceCreatedCb?.call(102);
      await tester.pump();

      expect(backend.props, contains('vo=mediacodec_embed'));
      expect(backend.props, isNot(contains('vo=gpu')));
      expect(backend.props, isNot(contains('hwdec=mediacodec-copy')));
    },
  );

  testWidgets(
    'PlayerScreen disables phone slider and ignores TV seek while loading before open()',
    (tester) async {
      // 1. Phone portrait slider is disabled while _loading == true
      final phonePending = Completer<ResolvedStreamData>();
      final phoneProxy = _createStreamStallProxy(pendingResolve: phonePending);
      addTearDown(phoneProxy.dispose);
      final phoneBackend = FakeDiagnosticsPlayerBackend(
        currentDuration: const Duration(seconds: 240),
        mockVideoHeight: 720,
      );
      addTearDown(phoneBackend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => phoneBackend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: phoneProxy, isTv: false),
          ),
        ),
      );
      await tester.pump();

      final slider = tester.widget<Slider>(find.byType(Slider));
      expect(slider.onChanged, isNull);
      expect(slider.onChangeStart, isNull);
      expect(slider.onChangeEnd, isNull);
      expect(phoneBackend.seeks, isEmpty);
    },
  );

  testWidgets('TV D-pad Left/Right does not call backend.seek while loading', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final tvPending = Completer<ResolvedStreamData>();
    final tvProxy = _createStreamStallProxy(pendingResolve: tvPending);
    addTearDown(tvProxy.dispose);
    final tvBackend = FakeDiagnosticsPlayerBackend(
      currentDuration: const Duration(seconds: 240),
      mockVideoHeight: 720,
    );
    addTearDown(tvBackend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => tvBackend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(
            key: const ValueKey('tv_player_loading'),
            video: video,
            proxyClient: tvProxy,
            isTv: true,
          ),
        ),
      ),
    );
    await tester.pump();

    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    final progressFocus = tester
        .widget<Focus>(find.descendant(of: progressFinder, matching: find.byType(Focus)).first)
        .focusNode!;
    progressFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tvBackend.seeks, isEmpty);
  });
}
