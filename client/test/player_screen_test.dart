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
import 'package:myou_client/ui/diagnostics_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProxyClient extends ProxyClient {
  ResolvedStreamData? resolved;
  Completer<ResolvedStreamData>? pendingResolve;

  _FakeProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (pendingResolve != null) {
      return pendingResolve!.future;
    }
    return resolved!;
  }
}

class _RecordingMediaBridge extends MediaServiceBridge {
  final List<String> events = [];

  _RecordingMediaBridge() : super(enabledOverride: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {
    events.add('startOrUpdate:$title:$channel:$isPlaying');
  }

  @override
  Future<void> stop() async {
    events.add('stop');
  }
}

class _FakePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = const Duration(seconds: 30);
  final Duration _duration = const Duration(seconds: 120);
  bool throwOnStop = false;
  final List<String> calls = [];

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
  Future<void> setProperty(String key, String value) async {
    calls.add('prop:$key=$value');
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    calls.add('open:$url');
    _durCtrl.add(_duration);
    _posCtrl.add(_position);
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    calls.add('audio:$audioUrl');
  }

  @override
  Future<void> play() async {
    _playing = true;
    _playingCtrl.add(true);
    calls.add('play');
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _playingCtrl.add(false);
    calls.add('pause');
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
    calls.add('seek:${position.inSeconds}');
  }

  @override
  Future<void> stop() async {
    _playing = false;
    _playingCtrl.add(false);
    calls.add('stop');
    if (throwOnStop) {
      throw StateError('native stop failed');
    }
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

  testWidgets('Phone player resolves stream, attaches audio, toggles play/pause, seeks, and stops on back', (tester) async {
    final proxy = _FakeProxyClient()..resolved = resolved;
    final backend = _FakePlayerBackend();
    final mediaBridge = _RecordingMediaBridge();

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
                        mediaServiceBridge: mediaBridge,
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

    expect(backend.calls, contains('open:http://proxy/stream/vid123?itag=137'));
    expect(backend.calls, contains('audio:http://proxy/stream/vid123?itag=140'));
    expect(backend.isPlaying, isTrue);
    expect(mediaBridge.events, contains('startOrUpdate:Test Match Highlights:Table Tennis TV:true'));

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

    expect(backend.calls, contains('stop'));
    expect(mediaBridge.events, contains('stop'));
    expect(find.text('Open'), findsOneWidget);
  });

  testWidgets('TV player supports D-pad Left/Right progressive seek on progress bar', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _FakeProxyClient()..resolved = resolved;
    final backend = _FakePlayerBackend();
    final mediaBridge = _RecordingMediaBridge();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: mediaBridge,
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
    final focusNode = tester.widget<Focus>(
      find.descendant(of: progressFinder, matching: find.byType(Focus)).first,
    ).focusNode!;
    focusNode.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));

    expect(backend.calls.any((c) => c.startsWith('seek:')), isTrue);
  });

  testWidgets('TV controls auto-hide after 4s and wake back up on D-pad key', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _FakeProxyClient()..resolved = resolved;
    final backend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: _RecordingMediaBridge(),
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

  testWidgets('Muxed stream skips setExternalAudio and exit still pops when backend.stop throws', (tester) async {
    final muxedResolved = const ResolvedStreamData(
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
    final proxy = _FakeProxyClient()..resolved = muxedResolved;
    final backend = _FakePlayerBackend()..throwOnStop = true;
    final mediaBridge = _RecordingMediaBridge();

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerScreen(
                      video: video,
                      proxyClient: proxy,
                      isTv: false,
                      playerBackend: backend,
                      mediaServiceBridge: mediaBridge,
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

    expect(backend.calls.any((c) => c.startsWith('audio:')), isFalse);

    await tester.tap(find.byKey(const Key('player_back_button')));
    await tester.pumpAndSettle();

    expect(find.text('Open'), findsOneWidget);
    expect(mediaBridge.events, contains('stop'));
  });

  testWidgets('TV mode defers play when app backgrounds during resolveVideo', (tester) async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = _FakeProxyClient()..pendingResolve = pending;
    final backend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: _RecordingMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    // App enters background while resolveVideo() is still pending
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();

    pending.complete(resolved);
    await tester.pumpAndSettle();

    expect(backend.calls, contains('open:http://proxy/stream/vid123?itag=137'));
    expect(backend.isPlaying, isFalse);

    // Resuming starts deferred playback
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(backend.isPlaying, isTrue);
  });

  testWidgets('PlayerScreen Logs button opens DiagnosticsScreen while loading/spinning', (tester) async {
    final pending = Completer<ResolvedStreamData>();
    final proxy = _FakeProxyClient()..pendingResolve = pending;
    final backend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _RecordingMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byKey(const Key('player_logs_button')));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsScreen), findsOneWidget);
  });

  testWidgets('TV mode D-pad Up from progress bar while loading focuses Logs button instead of trapping', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final pending = Completer<ResolvedStreamData>();
    final proxy = _FakeProxyClient()..pendingResolve = pending;
    final backend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: _RecordingMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    final progressFocus = tester.widget<Focus>(
      find.descendant(of: progressFinder, matching: find.byType(Focus)).first,
    ).focusNode!;
    progressFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.byType(DiagnosticsScreen), findsOneWidget);
  });
}
