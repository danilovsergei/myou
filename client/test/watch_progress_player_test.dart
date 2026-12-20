import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _RecordingProxyClient extends ProxyClient {
  ResolvedStreamData resolved;
  final List<({String videoId, Map<String, dynamic> payload})> reports = [];

  _RecordingProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 202)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolved;
  }

  @override
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    reports.add((videoId: videoId, payload: Map<String, dynamic>.from(payload)));
  }
}

class _FakeMediaBridge extends MediaServiceBridge {
  _FakeMediaBridge() : super(enabledOverride: false);
}

class _ControllablePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 300);
  Completer<void>? openGate;

  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
  }

  void emitError(String message) {
    _errCtrl.add(message);
  }

  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
  @override
  Stream<bool> get playingStream => _playingCtrl.stream;
  @override
  Stream<Duration> get positionStream => _posCtrl.stream;
  @override
  Stream<Duration> get durationStream => _durCtrl.stream;
  @override
  Stream<bool> get bufferingStream => _bufCtrl.stream;
  @override
  Stream<String> get errorStream => _errCtrl.stream;

  @override
  Future<void> setProperty(String key, String value) async {}

  @override
  Future<void> open(String url, {Duration? start}) async {
    final gate = openGate;
    if (gate != null && !gate.isCompleted) {
      await gate.future;
    }
    _durCtrl.add(_duration);
    if (start != null) {
      _position = start;
      _posCtrl.add(start);
    }
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {}

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Future<void> playOrPause() async {
    if (_playing) {
      await pause();
    } else {
      await play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    _position = position;
    _posCtrl.add(position);
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    return const SizedBox.expand(key: Key('fake_video_surface'));
  }

  @override
  Future<void> dispose() async {
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
  }
}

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

  testWidgets('Phone PlayerScreen reports start, pause, slider seek, quality switch (same session), and exit', (tester) async {
    final proxy = _RecordingProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        video: video,
                        proxyClient: proxy,
                        isTv: false,
                        playerBackend: backend,
                        mediaServiceBridge: _FakeMediaBridge(),
                        watchStartThreshold: const Duration(seconds: 5),
                        watchHeartbeatInterval: const Duration(seconds: 60),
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

    // Advance past 5s start threshold
    backend.emitPosition(const Duration(seconds: 6));
    await tester.pump();
    expect(proxy.reports.length, 1);
    expect(proxy.reports.first.videoId, 'vid_wp');
    expect(proxy.reports.first.payload['event'], 'start');
    final sessionId = proxy.reports.first.payload['sessionId'];

    // Advance further so pause has new watched progress to flush, then pause
    backend.emitPosition(const Duration(seconds: 12));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.pause));
    await tester.pump();
    expect(proxy.reports.last.payload['event'], 'pause');
    expect(proxy.reports.last.payload['st'], 6.0);
    expect(proxy.reports.last.payload['et'], 12.0);

    // Resume and advance
    await tester.tap(find.byIcon(Icons.play_arrow));
    await tester.pump();
    backend.emitPosition(const Duration(seconds: 30));
    await tester.pump();

    // Slider seek commit
    final slider = tester.widget<Slider>(find.byType(Slider));
    slider.onChangeStart?.call(30000);
    slider.onChanged?.call(120000);
    slider.onChangeEnd?.call(120000);
    await tester.pump();
    final seekReport = proxy.reports.firstWhere((r) => r.payload['event'] == 'seek');
    expect(seekReport.payload['et'], 30.0);
    expect(seekReport.payload['positionSec'], 120.0);
    expect(seekReport.payload['sessionId'], sessionId);

    // Quality switch keeps same sessionId and emits no exit event
    final countBeforeSwitch = proxy.reports.length;
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pumpAndSettle();
    expect(proxy.reports.skip(countBeforeSwitch).any((r) => r.payload['event'] == 'exit'), isFalse);

    // Back exits and emits final exit event with same sessionId
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();
    expect(proxy.reports.last.payload['event'], 'exit');
    expect(proxy.reports.last.payload['sessionId'], sessionId);
  });

  testWidgets('TV PlayerScreen reports seek commit on D-pad seek', (tester) async {
    final proxy = _RecordingProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        video: video,
                        proxyClient: proxy,
                        isTv: true,
                        playerBackend: backend,
                        mediaServiceBridge: _FakeMediaBridge(),
                        watchStartThreshold: const Duration(seconds: 5),
                        watchHeartbeatInterval: const Duration(seconds: 60),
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

    backend.emitPosition(const Duration(seconds: 10));
    await tester.pump();
    expect(proxy.reports.any((r) => r.payload['event'] == 'start'), isTrue);

    // Focus TV progress bar and press right (+10s), then wait past 250ms commit debounce
    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    expect(progressFinder, findsOneWidget);
    final focusNode = tester.widget<Focus>(
      find.descendant(of: progressFinder, matching: find.byType(Focus)).first,
    ).focusNode!;
    focusNode.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));

    final seekReport = proxy.reports.firstWhere((r) => r.payload['event'] == 'seek');
    expect(seekReport.payload['et'], 10.0);
    expect(seekReport.payload['positionSec'], 20.0);
  });

  testWidgets('Failed auto-retry followed by manual Retry resumes watch-progress tracking', (tester) async {
    final proxy = _RecordingProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        video: video,
                        proxyClient: proxy,
                        isTv: false,
                        playerBackend: backend,
                        mediaServiceBridge: _FakeMediaBridge(),
                        errorRetryDelay: const Duration(milliseconds: 20),
                        watchStartThreshold: const Duration(seconds: 5),
                        watchHeartbeatInterval: const Duration(seconds: 60),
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

    // Start playback past threshold, then advance so an unreported delta exists before error
    backend.emitPosition(const Duration(seconds: 6));
    await tester.pump();
    expect(proxy.reports.any((r) => r.payload['event'] == 'start'), isTrue);
    backend.emitPosition(const Duration(seconds: 12));
    await tester.pump();

    // First fatal error triggers auto-retry; hold second open so error hits mid-open
    backend.emitError('Failed to open stream');
    await tester.pump();
    final retryOpenGate = Completer<void>();
    backend.openGate = retryOpenGate;
    await tester.pump(const Duration(milliseconds: 40));

    // Second fatal error during auto-retry aborts _loadAndPlay and shows error overlay
    backend.emitError('HTTP error 503');
    await tester.pump();
    retryOpenGate.complete();
    backend.openGate = null;
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);
    final reportsOnError = proxy.reports.length;
    await tester.pump(const Duration(seconds: 65));
    expect(proxy.reports.length, reportsOnError);

    // Tap manual Retry, watch more, and exit -> must emit exit progress (not stuck reloading)
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    backend.emitPosition(const Duration(seconds: 25));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(proxy.reports.last.payload['event'], 'exit');
    expect(proxy.reports.last.payload['positionSec'], 25.0);
  });

  testWidgets('TV backgrounded during quality switch reload resumes watch-progress tracking', (tester) async {
    final proxy = _RecordingProxyClient(resolved);
    final backend = _ControllablePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PlayerScreen(
                        video: video,
                        proxyClient: proxy,
                        isTv: true,
                        playerBackend: backend,
                        mediaServiceBridge: _FakeMediaBridge(),
                        watchStartThreshold: const Duration(seconds: 5),
                        watchHeartbeatInterval: const Duration(seconds: 60),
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

    backend.emitPosition(const Duration(seconds: 8));
    await tester.pump();
    expect(proxy.reports.any((r) => r.payload['event'] == 'start'), isTrue);

    // Start quality switch with gated open(), then background TV before open finishes
    final switchGate = Completer<void>();
    backend.openGate = switchGate;
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p').last);
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    switchGate.complete();
    backend.openGate = null;
    await tester.pumpAndSettle();

    // Resume TV app, advance position, and exit -> must emit exit progress
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    backend.emitPosition(const Duration(seconds: 40));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pumpAndSettle();

    expect(proxy.reports.last.payload['event'], 'exit');
    expect(proxy.reports.last.payload['positionSec'], 40.0);
  });
}
