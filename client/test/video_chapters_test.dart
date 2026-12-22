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
import 'package:myou_client/ui/video_chapters_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ChaptersProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;
  final List<Map<String, dynamic>> progressReports = [];

  _ChaptersProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async =>
      const [];

  @override
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    progressReports.add({'videoId': videoId, ...payload});
  }
}

class _NoopMediaBridge extends MediaServiceBridge {
  _NoopMediaBridge() : super(enabledOverride: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> stop() async {}
}

class _RecordingChaptersBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  final List<Duration> seeks = [];
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration;

  _RecordingChaptersBackend({this.initialDuration = const Duration(seconds: 600)})
      : _duration = initialDuration;

  final Duration initialDuration;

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
    _position = start ?? Duration.zero;
    _durCtrl.add(_duration);
    _posCtrl.add(_position);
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
    seeks.add(position);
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
    return const SizedBox.expand(key: Key('chapters_test_surface'));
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
    id: 'chapVid0001',
    title: 'Chaptered Demo',
    channel: 'Demo Channel',
    thumbnailUrl: 'https://i.ytimg.com/vi/chapVid0001/hqdefault.jpg',
    durationSeconds: 600,
    durationText: '10:00',
  );

  final manyChapters = List<VideoChapter>.generate(
    8,
    (i) => VideoChapter(
      title: 'Chapter ${i + 1}',
      startSeconds: i * 60,
      endSeconds: (i + 1) * 60,
    ),
  );

  ResolvedStreamData buildResolved({List<VideoChapter> chapters = const []}) {
    return ResolvedStreamData(
      youtubeId: 'chapVid0001',
      isLive: false,
      durationSeconds: 600,
      title: 'Chaptered Demo',
      channel: 'Demo Channel',
      description: 'Video description text',
      uploadDate: '20261201',
      videoStreams: const [
        VideoStreamOption(
          height: 720,
          formatId: '22',
          url: 'http://proxy/stream/chapVid0001?itag=22',
          hasAudio: true,
        ),
      ],
      audioUrl: '',
      chapters: chapters,
    );
  }

  Future<void> setViewport(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  group('VideoChapter model & helpers', () {
    test('ResolvedStreamData.fromJson filters invalid chapters, sorts, and dedupes', () {
      final parsed = ResolvedStreamData.fromJson({
        'youtubeId': 'abc',
        'isLive': false,
        'durationSeconds': 300,
        'videoStreams': const [],
        'audioUrl': '',
        'chapters': [
          {'title': 'Second', 'startSeconds': 120, 'endSeconds': 240},
          {'title': '   ', 'startSeconds': 30, 'endSeconds': 60},
          {'title': 'Negative', 'startSeconds': -10, 'endSeconds': 10},
          {'title': 'First', 'startSeconds': 0, 'endSeconds': 120},
          {'title': 'Dup Second', 'startSeconds': 120, 'endSeconds': 180},
        ],
      });

      expect(parsed.chapters.map((c) => c.title).toList(), ['First', 'Second']);
      expect(parsed.chapters.map((c) => c.startSeconds).toList(), [0, 120]);
    });

    test('ResolvedStreamData.fromJson defaults chapters to empty when missing', () {
      final parsed = ResolvedStreamData.fromJson({
        'youtubeId': 'abc',
        'isLive': false,
        'durationSeconds': 120,
        'videoStreams': const [],
        'audioUrl': '',
      });
      expect(parsed.chapters, isEmpty);
    });

    test('VideoChapter.activeIndexAt resolves current chapter index safely', () {
      const chapters = [
        VideoChapter(title: 'Intro', startSeconds: 30, endSeconds: 90),
        VideoChapter(title: 'Main', startSeconds: 90, endSeconds: 200),
      ];
      expect(VideoChapter.activeIndexAt(const [], const Duration(seconds: 10)), -1);
      expect(VideoChapter.activeIndexAt(chapters, const Duration(seconds: 10)), -1);
      expect(VideoChapter.activeIndexAt(chapters, const Duration(seconds: 30)), 0);
      expect(VideoChapter.activeIndexAt(chapters, const Duration(seconds: 89)), 0);
      expect(VideoChapter.activeIndexAt(chapters, const Duration(seconds: 90)), 1);
      expect(VideoChapter.activeIndexAt(chapters, const Duration(seconds: 500)), 1);
    });

    test('computeChapterMarkerFractions excludes 0 and out-of-range markers', () {
      const chapters = [
        VideoChapter(title: 'Start', startSeconds: 0),
        VideoChapter(title: 'Middle', startSeconds: 150),
        VideoChapter(title: 'Late', startSeconds: 450),
        VideoChapter(title: 'At End', startSeconds: 600),
        VideoChapter(title: 'Past End', startSeconds: 700),
      ];
      expect(
        computeChapterMarkerFractions(chapters, const Duration(seconds: 600)),
        [0.25, 0.75],
      );
      expect(computeChapterMarkerFractions(chapters, Duration.zero), isEmpty);
    });

    test('formatChapterTimestamp formats MM:SS and HH:MM:SS', () {
      expect(formatChapterTimestamp(0), '0:00');
      expect(formatChapterTimestamp(-5), '0:00');
      expect(formatChapterTimestamp(83), '1:23');
      expect(formatChapterTimestamp(3910), '1:05:10');
    });
  });

  group('PlayerScreen chapters integration', () {
    testWidgets('phone portrait shows slider markers, chip, expandable list, and seeks on tap', (tester) async {
      await setViewport(tester, const Size(412, 915));
      final proxy = _ChaptersProxyClient(buildResolved(chapters: manyChapters));
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Slider uses ChapterSliderTrackShape excluding 0:00 marker (7 remaining of 8 chapters).
      final sliderTheme = tester.widget<SliderTheme>(find.byType(SliderTheme));
      expect(sliderTheme.data.trackShape, isA<ChapterSliderTrackShape>());
      final trackShape = sliderTheme.data.trackShape! as ChapterSliderTrackShape;
      expect(trackShape.markerFractions.length, 7);
      expect(trackShape.markerFractions.first, closeTo(60 / 600, 0.001));

      // Active chapter chip shows Chapter 1 at 0:00.
      expect(find.byKey(const Key('player_chapter_chip')), findsOneWidget);
      expect(find.textContaining('Chapter 1'), findsWidgets);

      // Portrait list is above description card and initially collapsed to 6 rows.
      expect(find.byKey(const Key('portrait_chapters_section')), findsOneWidget);
      expect(find.byKey(const Key('portrait_chapter_item_0')), findsOneWidget);
      expect(find.byKey(const Key('portrait_chapter_item_5')), findsOneWidget);
      expect(find.byKey(const Key('portrait_chapter_item_6')), findsNothing);
      final chaptersY = tester.getTopLeft(find.byKey(const Key('portrait_chapters_section'))).dy;
      final descY = tester.getTopLeft(find.byKey(const Key('portrait_description_card'))).dy;
      expect(chaptersY, lessThan(descY));

      // Expand to see chapter 7 & 8.
      await tester.ensureVisible(find.byKey(const Key('portrait_chapters_toggle')));
      await tester.tap(find.byKey(const Key('portrait_chapters_toggle')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('portrait_chapter_item_7')), findsOneWidget);

      // Drive playback past start threshold so watch-progress seek reporting is asserted.
      backend.emitPosition(const Duration(seconds: 2));
      backend.emitPosition(const Duration(seconds: 4));
      backend.emitPosition(const Duration(seconds: 6));
      await tester.pump();

      // Tap chapter 7 (360s) -> seeks backend, reports watch progress, and updates active chip.
      await tester.ensureVisible(find.byKey(const Key('portrait_chapter_item_6')));
      await tester.tap(find.byKey(const Key('portrait_chapter_item_6')));
      await tester.pumpAndSettle();

      expect(backend.seeks, [const Duration(seconds: 360)]);
      expect(
        proxy.progressReports.any((r) => r['event'] == 'seek' && r['positionSec'] == 360.0),
        isTrue,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('player_chapter_chip')),
          matching: find.textContaining('Chapter 7'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('phone landscape chapter chip opens bottom sheet and seeks on selection', (tester) async {
      await setViewport(tester, const Size(844, 390));
      final chapters = const [
        VideoChapter(title: 'Intro', startSeconds: 0, endSeconds: 90),
        VideoChapter(title: 'Demo', startSeconds: 90, endSeconds: 300),
        VideoChapter(title: 'Summary', startSeconds: 300, endSeconds: 600),
      ];
      final proxy = _ChaptersProxyClient(buildResolved(chapters: chapters));
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('player_chapter_chip')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chapters_bottom_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sheet_chapter_item_2')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('chapters_bottom_sheet')), findsNothing);
      expect(backend.seeks, [const Duration(seconds: 300)]);
    });

    testWidgets('Google TV shows chapter markers, active label, and top-bar Chapters dialog', (tester) async {
      await setViewport(tester, const Size(1280, 720));
      final chapters = const [
        VideoChapter(title: 'Opening', startSeconds: 0, endSeconds: 120),
        VideoChapter(title: 'Deep Dive', startSeconds: 120, endSeconds: 420),
        VideoChapter(title: 'Wrap Up', startSeconds: 420, endSeconds: 600),
      ];
      final proxy = _ChaptersProxyClient(buildResolved(chapters: chapters));
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tv_chapter_markers')), findsOneWidget);
      expect(find.byKey(const Key('tv_active_chapter_label')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('tv_active_chapter_label'))).data,
        contains('Opening'),
      );
      expect(find.byKey(const Key('player_chapters_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('player_chapters_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_chapters_dialog')), findsOneWidget);

      await tester.tap(find.byKey(const Key('tv_chapter_item_1')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_chapters_dialog')), findsNothing);
      expect(backend.seeks, [const Duration(seconds: 120)]);
      expect(
        tester.widget<Text>(find.byKey(const Key('tv_active_chapter_label'))).data,
        contains('Deep Dive'),
      );
    });

    testWidgets('videos without chapters omit markers, chip, portrait section, and TV button', (tester) async {
      await setViewport(tester, const Size(412, 915));
      final phoneProxy = _ChaptersProxyClient(buildResolved(chapters: const []));
      final phoneBackend = _RecordingChaptersBackend();
      addTearDown(phoneProxy.dispose);
      addTearDown(phoneBackend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: phoneProxy,
            isTv: false,
            playerBackend: phoneBackend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('player_chapter_chip')), findsNothing);
      expect(find.byKey(const Key('portrait_chapters_section')), findsNothing);
      final sliderTheme = tester.widget<SliderTheme>(find.byType(SliderTheme));
      final trackShape = sliderTheme.data.trackShape! as ChapterSliderTrackShape;
      expect(trackShape.markerFractions, isEmpty);

      await setViewport(tester, const Size(1280, 720));
      final tvProxy = _ChaptersProxyClient(buildResolved(chapters: const []));
      final tvBackend = _RecordingChaptersBackend();
      addTearDown(tvProxy.dispose);
      addTearDown(tvBackend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const Key('tv_no_chapters_player'),
            video: video,
            proxyClient: tvProxy,
            isTv: true,
            playerBackend: tvBackend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('tv_chapter_markers')), findsNothing);
      expect(find.byKey(const Key('tv_active_chapter_label')), findsNothing);
      expect(find.byKey(const Key('player_chapters_button')), findsNothing);
    });

    testWidgets('portrait <= 6 chapters hides expand toggle and zero-duration seek does not clamp to 1ms', (tester) async {
      await setViewport(tester, const Size(412, 915));
      const noDurVideo = RecommendedVideo(
        id: 'chapNoDur01',
        title: 'No Duration Demo',
        channel: 'Demo Channel',
        thumbnailUrl: 'https://i.ytimg.com/vi/chapNoDur01/hqdefault.jpg',
        durationSeconds: null,
        durationText: '',
      );
      const twoChapters = [
        VideoChapter(title: 'First', startSeconds: 0),
        VideoChapter(title: 'Second', startSeconds: 95),
      ];
      final noDurResolved = ResolvedStreamData(
        youtubeId: 'chapNoDur01',
        isLive: false,
        durationSeconds: null,
        title: 'No Duration Demo',
        channel: 'Demo Channel',
        videoStreams: const [
          VideoStreamOption(
            height: 720,
            formatId: '22',
            url: 'http://proxy/stream/chapNoDur01?itag=22',
            hasAudio: true,
          ),
        ],
        audioUrl: '',
        chapters: twoChapters,
      );
      final proxy = _ChaptersProxyClient(noDurResolved);
      final backend = _RecordingChaptersBackend(initialDuration: Duration.zero);
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: noDurVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('portrait_chapters_toggle')), findsNothing);
      await tester.ensureVisible(find.byKey(const Key('portrait_chapter_item_1')));
      await tester.tap(find.byKey(const Key('portrait_chapter_item_1')));
      await tester.pumpAndSettle();

      expect(backend.seeks, [const Duration(seconds: 95)]);
    });

    testWidgets('landscape phone shows fallback Chapters chip when first chapter starts after 0:00', (tester) async {
      await setViewport(tester, const Size(844, 390));
      const delayedChapters = [
        VideoChapter(title: 'Intro', startSeconds: 30, endSeconds: 90),
        VideoChapter(title: 'Topic', startSeconds: 90, endSeconds: 300),
      ];
      final proxy = _ChaptersProxyClient(buildResolved(chapters: delayedChapters));
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chip = find.byKey(const Key('player_chapter_chip'));
      expect(chip, findsOneWidget);
      expect(
        find.descendant(of: chip, matching: find.text('Chapters (2)')),
        findsOneWidget,
      );

      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('chapters_bottom_sheet')), findsOneWidget);
      await tester.tap(find.byKey(const Key('sheet_chapter_item_0')));
      await tester.pumpAndSettle();
      expect(backend.seeks, [const Duration(seconds: 30)]);
    });

    testWidgets('Google TV D-pad navigates logs <-> chapters -> play/pause', (tester) async {
      await setViewport(tester, const Size(1280, 720));
      const chapters = [
        VideoChapter(title: 'Start', startSeconds: 0, endSeconds: 120),
        VideoChapter(title: 'Next', startSeconds: 120, endSeconds: 300),
      ];
      final proxy = _ChaptersProxyClient(buildResolved(chapters: chapters));
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Focus the center play button explicitly (matches player_screen_test.dart TV pattern).
      final playFocus = tester.widget<Focus>(
        find
            .descendant(
              of: find.byKey(const Key('player_play_pause_button')),
              matching: find.byType(Focus),
            )
            .first,
      ).focusNode!;
      playFocus.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_logs_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_chapters_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_logs_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_play_pause');
    });

    testWidgets('Google TV D-pad navigates chapters <-> audio track button when both exist', (tester) async {
      await setViewport(tester, const Size(1280, 720));
      final resolvedWithAudio = ResolvedStreamData(
        youtubeId: 'chapVid0001',
        isLive: false,
        durationSeconds: 600,
        title: 'Chaptered Multi-Audio',
        channel: 'Demo Channel',
        videoStreams: const [
          VideoStreamOption(
            height: 720,
            formatId: '136',
            url: 'http://proxy/stream/chapVid0001?itag=136',
            hasAudio: false,
          ),
        ],
        audioUrl: 'http://proxy/stream/chapVid0001?itag=140-en',
        audioTracks: const [
          AudioTrackOption(
            formatId: '140-en',
            language: 'en',
            label: 'English',
            url: 'http://proxy/stream/chapVid0001?itag=140-en',
            isOriginal: true,
          ),
          AudioTrackOption(
            formatId: '140-es',
            language: 'es',
            label: 'Spanish',
            url: 'http://proxy/stream/chapVid0001?itag=140-es',
          ),
        ],
        chapters: const [
          VideoChapter(title: 'Start', startSeconds: 0, endSeconds: 120),
          VideoChapter(title: 'Next', startSeconds: 120, endSeconds: 300),
        ],
      );
      final proxy = _ChaptersProxyClient(resolvedWithAudio);
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final chaptersFocus = tester.widget<Focus>(
        find
            .descendant(
              of: find.byKey(const Key('player_chapters_button')),
              matching: find.byType(Focus),
            )
            .first,
      ).focusNode!;
      chaptersFocus.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_audio_track_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_chapters_button');
    });

    testWidgets('live stream suppresses chapters on the client even if payload includes them', (tester) async {
      await setViewport(tester, const Size(412, 915));
      const liveResolved = ResolvedStreamData(
        youtubeId: 'chapVid0001',
        isLive: true,
        durationSeconds: 600,
        title: 'Live Stream',
        channel: 'Demo Channel',
        videoStreams: [
          VideoStreamOption(
            height: 720,
            formatId: '95',
            url: 'http://proxy/hls/chapVid0001/95.m3u8',
            hasAudio: true,
          ),
        ],
        audioUrl: '',
        chapters: [
          VideoChapter(title: 'Should Hide', startSeconds: 0, endSeconds: 120),
          VideoChapter(title: 'Also Hidden', startSeconds: 120, endSeconds: 300),
        ],
      );
      final proxy = _ChaptersProxyClient(liveResolved);
      final backend = _RecordingChaptersBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('player_chapter_chip')), findsNothing);
      expect(find.byKey(const Key('portrait_chapters_section')), findsNothing);
    });
  });
}
