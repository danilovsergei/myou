import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

FakeProxyClient _recordingProxy(
  ResolvedStreamData resolved,
  List<({String videoId, Map<String, dynamic> payload})> reports,
) => FakeProxyClient(
  httpClient: MockClient((_) async => http.Response('{}', 202)),
  onResolve: (_, _) async => resolved,
  onReportWatchProgress: (videoId, payload) async {
    reports.add((videoId: videoId, payload: Map<String, dynamic>.from(payload)));
  },
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid_wp',
    title: 'Watch Progress Video',
    channel: 'Channel',
    thumbnailUrl: '',
    durationSeconds: 300,
    durationText: '5:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_wp',
    isLive: false,
    durationSeconds: 300,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/vid_wp?itag=137'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid_wp?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/vid_wp?itag=140',
  );

  Future<void> pumpPhonePlayer(
    WidgetTester tester,
    FakeProxyClient proxy,
    FakePlayerBackend backend, {
    bool isTv = false,
    PlayerTiming timing = const PlayerTiming(
      watchStartThreshold: Duration(seconds: 5),
      watchHeartbeatInterval: Duration(seconds: 60),
    ),
  }) async {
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
                        mediaServiceBridge: NoopMediaServiceBridge(),
                        timing: timing,
                        child: PlayerScreen(video: video, proxyClient: proxy, isTv: isTv),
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
  }

  testWidgets('Phone PlayerScreen reports start, pause, and slider seek', (tester) async {
    final reports = <({String videoId, Map<String, dynamic> payload})>[];
    final proxy = _recordingProxy(resolved, reports);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
    addTearDown(backend.dispose);

    await pumpPhonePlayer(tester, proxy, backend);

    backend.emitPosition(const Duration(seconds: 6));
    await tester.pump();
    expect(reports.length, 1);
    expect(reports.first.videoId, 'vid_wp');
    expect(reports.first.payload['event'], 'start');
    final sessionId = reports.first.payload['sessionId'];

    backend.emitPosition(const Duration(seconds: 12));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.pause));
    await tester.pump();
    expect(reports.last.payload['event'], 'pause');
    expect(reports.last.payload['st'], 6.0);
    expect(reports.last.payload['et'], 12.0);

    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump();
    backend.emitPosition(const Duration(seconds: 30));
    await tester.pump();

    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeStart?.call(30000);
    slider.onChanged?.call(120000);
    slider.onChangeEnd?.call(120000);
    await tester.pump();
    final seekReport = reports.firstWhere((r) => r.payload['event'] == 'seek');
    expect(seekReport.payload['et'], 30.0);
    expect(seekReport.payload['positionSec'], 120.0);
    expect(seekReport.payload['sessionId'], sessionId);
  });

  testWidgets('Phone PlayerScreen keeps same session on quality switch and emits exit on back', (
    tester,
  ) async {
    final reports = <({String videoId, Map<String, dynamic> payload})>[];
    final proxy = _recordingProxy(resolved, reports);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
    addTearDown(backend.dispose);

    await pumpPhonePlayer(tester, proxy, backend);

    backend.emitPosition(const Duration(seconds: 6));
    await tester.pump();
    final sessionId = reports.first.payload['sessionId'];

    final countBeforeSwitch = reports.length;
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pumpAndSettle();
    expect(reports.skip(countBeforeSwitch).any((r) => r.payload['event'] == 'exit'), isFalse);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(reports.last.payload['event'], 'exit');
    expect(reports.last.payload['sessionId'], sessionId);
  });

  testWidgets('TV PlayerScreen reports seek commit on D-pad seek', (tester) async {
    final reports = <({String videoId, Map<String, dynamic> payload})>[];
    final proxy = _recordingProxy(resolved, reports);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
    addTearDown(backend.dispose);

    await pumpPhonePlayer(tester, proxy, backend, isTv: true);

    backend.emitPosition(const Duration(seconds: 10));
    await tester.pump();
    expect(reports.any((r) => r.payload['event'] == 'start'), isTrue);

    // Focus TV progress bar and press right (+10s), then wait past 250ms commit debounce
    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    expect(progressFinder, findsOneWidget);
    final focusNode = tester
        .widget<Focus>(find.descendant(of: progressFinder, matching: find.byType(Focus)).first)
        .focusNode!;
    focusNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));

    final seekReport = reports.firstWhere((r) => r.payload['event'] == 'seek');
    expect(seekReport.payload['et'], 10.0);
    expect(seekReport.payload['positionSec'], 20.0);
  });

  testWidgets('Failed auto-retry followed by manual Retry resumes watch-progress tracking', (
    tester,
  ) async {
    final reports = <({String videoId, Map<String, dynamic> payload})>[];
    final proxy = _recordingProxy(resolved, reports);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
    addTearDown(backend.dispose);

    await pumpPhonePlayer(
      tester,
      proxy,
      backend,
      timing: const PlayerTiming(
        errorRetryDelay: Duration(milliseconds: 20),
        watchStartThreshold: Duration(seconds: 5),
        watchHeartbeatInterval: Duration(seconds: 60),
      ),
    );

    // Start playback past threshold, then advance so an unreported delta exists before error
    backend.emitPosition(const Duration(seconds: 6));
    await tester.pump();
    expect(reports.any((r) => r.payload['event'] == 'start'), isTrue);
    backend.emitPosition(const Duration(seconds: 12));
    await tester.pump();

    // First fatal error triggers auto-retry; hold second open so error hits mid-open
    backend.emitError('Failed to open stream');
    await tester.pump();
    final retryOpenGate = Completer<void>();
    backend.onOpen = (_, _) => retryOpenGate.future;
    await tester.pump(const Duration(milliseconds: 40));

    // Second fatal error during auto-retry aborts _loadAndPlay and shows error overlay
    backend.emitError('HTTP error 503');
    await tester.pump();
    retryOpenGate.complete();
    backend.onOpen = null;
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    final reportsOnError = reports.length;
    await tester.pump(const Duration(seconds: 65));
    expect(reports.length, reportsOnError);

    // Tap manual Retry, watch more, and exit -> must emit exit progress (not stuck reloading)
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    backend.emitPosition(const Duration(seconds: 25));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(reports.last.payload['event'], 'exit');
    expect(reports.last.payload['positionSec'], 25.0);
  });

  testWidgets('TV backgrounded during quality switch reload resumes watch-progress tracking', (
    tester,
  ) async {
    final reports = <({String videoId, Map<String, dynamic> payload})>[];
    final proxy = _recordingProxy(resolved, reports);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
    addTearDown(backend.dispose);

    await pumpPhonePlayer(tester, proxy, backend, isTv: true);

    backend.emitPosition(const Duration(seconds: 8));
    await tester.pump();
    expect(reports.any((r) => r.payload['event'] == 'start'), isTrue);

    // Start quality switch with gated open(), then background TV before open finishes
    final switchGate = Completer<void>();
    backend.onOpen = (_, _) => switchGate.future;
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    switchGate.complete();
    backend.onOpen = null;
    await tester.pumpAndSettle();

    // Resume TV app, advance position, and exit -> must emit exit progress
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    backend.emitPosition(const Duration(seconds: 40));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(reports.last.payload['event'], 'exit');
    expect(reports.last.payload['positionSec'], 40.0);
  });
}
