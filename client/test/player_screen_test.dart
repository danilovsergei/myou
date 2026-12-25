import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/player/player_top_bar.dart';
import 'package:myou_client/ui/diagnostics_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

class _ThrowingStopBackend extends FakePlayerBackend {
  _ThrowingStopBackend({super.currentPosition});

  @override
  Future<void> stop() async {
    stopCalls++;
    ops.add('stop');
    throw StateError('stop failed');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid123',
    title: 'Test Match Highlights',
    channel: 'Table Tennis TV',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid123',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/vid123?itag=137'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid123?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/vid123?itag=140',
  );

  testWidgets(
    'Phone player resolves stream, attaches audio, toggles play/pause, seeks, and stops on back',
    (tester) async {
      final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
      addTearDown(backend.dispose);
      final mediaBridge = RecordingMediaServiceBridge();
      addTearDown(mediaBridge.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => PlayerEnvironment(
                          backendFactory: () => backend,
                          mediaServiceBridge: mediaBridge,
                          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
                        ),
                      ),
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(backend.ops, contains('open:http://proxy/stream/vid123?itag=137'));
      expect(backend.ops, contains('audio:http://proxy/stream/vid123?itag=140'));
      expect(backend.isPlaying, isTrue);
      expect(
        mediaBridge.events,
        contains('startOrUpdate:Test Match Highlights:Table Tennis TV:true'),
      );

      // Progress bar & time text present
      expect(find.byType(Slider), findsOneWidget);
      expect(find.text('0:30'), findsOneWidget);
      expect(find.text('2:00'), findsOneWidget);

      // Toggle play/pause via center button
      await tester.tap(find.byKey(const Key('player_play_pause_button')));
      await tester.pump();
      expect(backend.isPlaying, isFalse);

      // Incoming notification command resumes playback
      mediaBridge.emitCommandForTest('play');
      await tester.pump();
      expect(backend.isPlaying, isTrue);

      // Back button stops player & foreground service and returns to list
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pumpAndSettle();

      expect(backend.ops, contains('stop'));
      expect(mediaBridge.events, contains('stop'));
      expect(find.text('Open'), findsOneWidget);
    },
  );

  testWidgets('TV player supports D-pad Left/Right progressive seek on progress bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: mediaBridge,
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // TV should NOT start phone background media foreground service
    expect(mediaBridge.events, isEmpty);

    // Focus progress bar and press ArrowRight
    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    expect(progressFinder, findsOneWidget);
    await tester.tap(progressFinder);
    await tester.pump();
    // Focus directly and send ArrowRight
    FocusManager.instance.primaryFocus?.unfocus();
    final focusNode = tester
        .widget<Focus>(find.descendant(of: progressFinder, matching: find.byType(Focus)).first)
        .focusNode!;
    focusNode.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));

    expect(backend.ops.any((c) => c.startsWith('seek:')), isTrue);
  });

  testWidgets('TV controls auto-hide after 4s and wake back up on D-pad key', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: mediaBridge,
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);

    // Wait past the 4-second auto-hide timeout
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const Key('player_play_pause_button')), findsNothing);

    // Press D-pad Select/Enter -> controls reappear
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_play_pause_button')), findsOneWidget);
  });

  testWidgets('Muxed stream skips setExternalAudio', (tester) async {
    const muxedResolved = ResolvedStreamData(
      youtubeId: 'vid123',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 1080,
          formatId: '96',
          url: 'http://proxy/hls/vid123/96.m3u8',
          hasAudio: true,
        ),
      ],
      audioUrl: 'http://proxy/stream/vid123?itag=140',
    );
    final proxy = FakeProxyClient(onResolve: (_, _) async => muxedResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.ops.any((c) => c.startsWith('audio:')), isFalse);
  });

  testWidgets('Exit still pops and stops mediaBridge when backend.stop throws', (tester) async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
    addTearDown(proxy.dispose);
    final backend = _ThrowingStopBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerEnvironment(
                      backendFactory: () => backend,
                      mediaServiceBridge: mediaBridge,
                      child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('player_back_button')));
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    expect(mediaBridge.events, contains('stop'));
  });

  testWidgets('TV mode defers play when app backgrounds during resolveVideo', (tester) async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = FakeProxyClient(onResolve: (_, _) => pending.future);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: mediaBridge,
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pump();

    // App enters background while resolveVideo() is still pending
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    pending.complete(resolved);
    await tester.pumpAndSettle();

    expect(backend.ops, contains('open:http://proxy/stream/vid123?itag=137'));
    expect(backend.isPlaying, isFalse);

    // Resuming starts deferred playback
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(backend.isPlaying, isTrue);
  });

  testWidgets('PlayerScreen Logs button opens DiagnosticsScreen while loading/spinning', (
    tester,
  ) async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = FakeProxyClient(onResolve: (_, _) => pending.future);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
    addTearDown(backend.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: mediaBridge,
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('player_logs_button')));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsScreen), findsOneWidget);
  });

  testWidgets(
    'TV mode D-pad Up from progress bar while loading focuses Logs button instead of trapping',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final pending = Completer<ResolvedStreamData>();
      final proxy = FakeProxyClient(onResolve: (_, _) => pending.future);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend(currentPosition: const Duration(seconds: 30));
      addTearDown(backend.dispose);
      final mediaBridge = RecordingMediaServiceBridge();
      addTearDown(mediaBridge.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: mediaBridge,
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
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

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(find.byType(DiagnosticsScreen), findsOneWidget);
    },
  );

  testWidgets('position ticks update progress bar timestamp without rebuilding PlayerTopBar', (
    tester,
  ) async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 120));
    addTearDown(backend.dispose);
    addTearDown(proxy.dispose);
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: mediaBridge,
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(PlayerTopBar), findsOneWidget);

    var topBarRebuilds = 0;
    final prevCallback = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (Element e, bool builtOnce) {
      if (e.widget is PlayerTopBar || e.widget is Scaffold) {
        topBarRebuilds++;
      }
      prevCallback?.call(e, builtOnce);
    };
    addTearDown(() => debugOnRebuildDirtyWidget = prevCallback);

    backend.emitPosition(const Duration(seconds: 42));
    await tester.pump();
    backend.emitPosition(const Duration(seconds: 43));
    await tester.pump();

    expect(find.text('0:43'), findsOneWidget);
    expect(topBarRebuilds, 0);
  });

  testWidgets('disposes backend created via PlayerEnvironment when PlayerScreen disposes', (
    tester,
  ) async {
    final proxy = FakeProxyClient(onResolve: (_, _) async => resolved);
    addTearDown(proxy.dispose);
    late FakePlayerBackend createdBackend;
    final mediaBridge = RecordingMediaServiceBridge();
    addTearDown(mediaBridge.dispose);

    await tester.pumpWidget(
      PlayerEnvironment(
        backendFactory: () {
          createdBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 120));
          return createdBackend;
        },
        mediaServiceBridge: mediaBridge,
        child: MaterialApp(
          home: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(createdBackend.disposed, isFalse);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(createdBackend.disposed, isTrue);
  });
}
