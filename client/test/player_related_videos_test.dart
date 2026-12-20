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

class _RelatedFakeProxyClient extends ProxyClient {
  ResolvedStreamData resolved;
  List<RecommendedVideo> relatedVideos;
  Object? relatedError;
  final List<({String videoId, Map<String, dynamic> payload})> watchReports = [];

  _RelatedFakeProxyClient({
    required this.resolved,
    required this.relatedVideos,
    this.relatedError,
  }) : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolved;
  }

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async {
    if (relatedError != null) {
      throw relatedError!;
    }
    return relatedVideos;
  }

  @override
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    watchReports.add((videoId: videoId, payload: Map<String, dynamic>.from(payload)));
  }
}

class _FakeMediaBridge extends MediaServiceBridge {
  _FakeMediaBridge() : super(enabledOverride: false);
}

class _FakeBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 180);

  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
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
    _durCtrl.add(_duration);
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

  const mainVideo = RecommendedVideo(
    id: 'main_vid',
    title: 'Main Video',
    channel: 'Main Channel',
    channelId: 'UC_MAIN',
    thumbnailUrl: '',
    durationSeconds: 180,
    durationText: '3:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'main_vid',
    isLive: false,
    durationSeconds: 180,
    description: 'Main description',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/main_vid?itag=137'),
    ],
    audioUrl: 'http://proxy/stream/main_vid?itag=140',
  );

  const related = [
    RecommendedVideo(
      id: 'rel_1',
      title: 'Related One',
      channel: 'Channel One',
      thumbnailUrl: '',
      durationSeconds: 245,
      durationText: '4:05',
      uploadDate: '1d ago',
    ),
    RecommendedVideo(
      id: 'rel_2',
      title: 'Related Two',
      channel: 'Channel Two',
      thumbnailUrl: '',
      durationSeconds: 600,
      durationText: '10:00',
      uploadDate: '3d ago',
    ),
  ];

  testWidgets('Portrait phone shows related videos below description and tapping flushes progress and selects video', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = _RelatedFakeProxyClient(resolved: resolved, relatedVideos: related);
    final backend = _FakeBackend();
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: mainVideo,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _FakeMediaBridge(),
          onSelectRelatedVideo: (v) => selected = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('portrait_related_videos')), findsOneWidget);
    expect(find.text('Related One'), findsOneWidget);
    expect(find.text('Related Two'), findsOneWidget);

    backend.emitPosition(const Duration(seconds: 8));
    await tester.pump();
    backend.emitPosition(const Duration(seconds: 15));
    await tester.pump();

    await tester.tap(find.byKey(const Key('related_video_card_rel_1')));
    await tester.pumpAndSettle();

    expect(selected?.id, 'rel_1');
    expect(proxy.watchReports.any((r) => r.payload['event'] == 'exit'), isTrue);
  });

  testWidgets('Landscape phone swipe-up opens related carousel, swipe-down closes, tap selects', (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = _RelatedFakeProxyClient(resolved: resolved, relatedVideos: related);
    final backend = _FakeBackend();
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: mainVideo,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _FakeMediaBridge(),
          onSelectRelatedVideo: (v) => selected = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    // Swipe up opens carousel
    await tester.fling(find.byKey(const Key('fake_video_surface')), const Offset(0, -160), 600);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);
    expect(find.text('Related One'), findsOneWidget);

    // Swipe down dismisses carousel
    await tester.fling(find.byKey(const Key('fullscreen_related_carousel')), const Offset(0, 160), 600);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    // Tap Up next pill to open and select second card
    await tester.tap(find.byKey(const Key('fullscreen_up_next_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);

    await tester.tap(find.byKey(const Key('related_video_card_rel_2')));
    await tester.pumpAndSettle();
    expect(selected?.id, 'rel_2');
  });

  testWidgets('Google TV D-pad Down opens carousel, Back/Up closes without exiting player, tap selects', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = _RelatedFakeProxyClient(resolved: resolved, relatedVideos: related);
    final backend = _FakeBackend();
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerScreen(
                      video: mainVideo,
                      proxyClient: proxy,
                      isTv: true,
                      playerBackend: backend,
                      mediaServiceBridge: _FakeMediaBridge(),
                      onSelectRelatedVideo: (v) => selected = v,
                    ),
                  ),
                );
              },
              child: const Text('Launch'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Launch'));
    await tester.pumpAndSettle();

    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    final progressFocus = tester
        .widget<Focus>(
          find.descendant(of: progressFinder, matching: find.byType(Focus)).first,
        )
        .focusNode!;
    progressFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);

    // System Back (PopScope) closes carousel without popping PlayerScreen
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);
    expect(find.byKey(const Key('fake_video_surface')), findsOneWidget);

    // Close button also closes carousel cleanly
    progressFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);
    await tester.tap(find.byKey(const Key('close_related_carousel_button')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);
    expect(find.byKey(const Key('fake_video_surface')), findsOneWidget);

    // Re-open with D-pad Down and dismiss with D-pad Up
    progressFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('fullscreen_related_carousel')), findsNothing);

    // Re-open and select first card
    progressFocus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('related_video_card_rel_1')));
    await tester.pumpAndSettle();
    expect(selected?.id, 'rel_1');
  });

  testWidgets('Related fetch failure does not break playback', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final proxy = _RelatedFakeProxyClient(
      resolved: resolved,
      relatedVideos: const [],
      relatedError: const ProxyHttpException(502, 'related unavailable'),
    );
    final backend = _FakeBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: mainVideo,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _FakeMediaBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.isPlaying, isTrue);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.byKey(const Key('portrait_related_videos')), findsOneWidget);
  });
}
