import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Background resume cover', () {
    const video = RecommendedVideo(
      id: 'vid_resume',
      title: 'Resume Video',
      channel: 'Test Channel',
      thumbnailUrl: 'https://i.ytimg.com/vi/vid_resume/hqdefault.jpg',
      durationSeconds: 120,
      durationText: '2:00',
    );

    const resolved = ResolvedStreamData(
      youtubeId: 'vid_resume',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 720,
          formatId: '136',
          url: 'http://proxy/stream/vid_resume?itag=136',
        ),
      ],
      audioUrl: 'http://proxy/stream/vid_resume?itag=140',
    );

    test(
      'MediaKitPlayerBackend.shouldResetFirstFrameNotification resets on vid=auto and vo=gpu only',
      () {
        expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'auto'), isTrue);
        expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'gpu'), isTrue);
        expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'null'), isFalse);
        expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'no'), isFalse);
        expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('wid', '42'), isFalse);
        expect(
          MediaKitPlayerBackend.shouldResetFirstFrameNotification('vid', 'auto', voDetached: true),
          isFalse,
        );
        expect(
          MediaKitPlayerBackend.shouldResetFirstFrameNotification(
            'vo',
            'gpu',
            configuringOpen: true,
          ),
          isFalse,
        );
      },
    );

    testWidgets(
      'quick phone resume on directSurface disables video immediately and holds cover until firstFrame',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              timing: const PlayerTiming(backgroundVideoDisableDelay: Duration(seconds: 60)),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(42);
        await tester.pump();
        backend.emitFirstFrame(true);
        backend.emitPosition(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        backend.props.clear();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await backend.onSurfaceDestroyedCb?.call();
        await tester.pump();

        expect(backend.props, ['vid=no', 'vo=null', 'wid=0']);
        backend.props.clear();

        // Return via hidden -> inactive -> onSurfaceCreated -> resumed
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        backend.onSurfaceCreatedCb?.call(99);
        await tester.pump();

        expect(backend.props, [
          'android-surface-size=1920x1080',
          'wid=99',
          'vo=mediacodec_embed',
          'vid=auto',
        ]);
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      },
    );

    testWidgets(
      'long background resume holds cover across audio position ticks until firstFrame emits during inactive',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              timing: const PlayerTiming(
                backgroundVideoDisableDelay: Duration(milliseconds: 20),
                resumeCoverTimeout: Duration(seconds: 5),
              ),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(42);
        await tester.pump();
        backend.emitFirstFrame(true);
        backend.emitPosition(const Duration(seconds: 15));
        await tester.pumpAndSettle();
        backend.props.clear();

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await backend.onSurfaceDestroyedCb?.call();
        await tester.pump(const Duration(milliseconds: 40));
        await tester.pump();

        expect(backend.props, contains('vid=no'));
        backend.props.clear();

        // Return via hidden -> inactive -> onSurfaceCreated
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        backend.onSurfaceCreatedCb?.call(99);
        await tester.pump();

        expect(backend.props, [
          'android-surface-size=1920x1080',
          'wid=99',
          'vo=mediacodec_embed',
          'vid=auto',
        ]);
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        // Audio continues ticking while video decoder restarts; cover must NOT lift early
        backend.emitPosition(const Duration(seconds: 40));
        backend.emitPosition(const Duration(seconds: 41));
        await tester.pump();
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        // First decoded frame during inactive lifts the cover cleanly
        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      },
    );

    testWidgets(
      'long background resume cover clears via safety timeout if firstFrame never emits',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              timing: const PlayerTiming(
                backgroundVideoDisableDelay: Duration(milliseconds: 20),
                resumeCoverTimeout: Duration(milliseconds: 50),
              ),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(42);
        await tester.pump();
        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();

        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await backend.onSurfaceDestroyedCb?.call();
        await tester.pump(const Duration(milliseconds: 40));
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        backend.onSurfaceCreatedCb?.call(99);
        await tester.pump();
        expect(find.byKey(const Key('player_loading_cover')), findsOneWidget);

        await tester.pump(const Duration(milliseconds: 60));
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      },
    );

    testWidgets(
      'paused phone long background resume does not hide play button behind loading cover',
      (tester) async {
        final proxy = FakeProxyClient.resolving(resolved);
        addTearDown(proxy.dispose);
        final backend = FakeFirstFramePlayerBackend();
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              isAndroid: true,
              timing: const PlayerTiming(
                backgroundVideoDisableDelay: Duration(milliseconds: 20),
                resumeCoverTimeout: Duration(seconds: 5),
              ),
              child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pump();
        backend.onSurfaceCreatedCb?.call(42);
        await tester.pump();
        backend.emitFirstFrame(true);
        await tester.pumpAndSettle();

        await backend.pause();
        await tester.pump();

        addTearDown(() => tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed));
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await backend.onSurfaceDestroyedCb?.call();
        await tester.pump(const Duration(milliseconds: 40));
        await tester.pump();

        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        backend.onSurfaceCreatedCb?.call(99);
        await tester.pump();

        expect(find.byKey(const Key('player_loading_cover')), findsNothing);
        expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
      },
    );

    testWidgets('TV mode background and resume does not hide play button behind loading cover', (
      tester,
    ) async {
      final proxy = FakeProxyClient.resolving(resolved);
      addTearDown(proxy.dispose);
      final backend = FakeFirstFramePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            isAndroid: true,
            timing: const PlayerTiming(resumeCoverTimeout: Duration(seconds: 5)),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(42);
      await tester.pump();
      backend.emitFirstFrame(true);
      await tester.pumpAndSettle();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await backend.onSurfaceDestroyedCb?.call();
      await tester.pump();
      expect(backend.isPlaying, isFalse);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      backend.onSurfaceCreatedCb?.call(99);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();

      expect(find.byKey(const Key('player_loading_cover')), findsNothing);
      expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
    });
  });
}
