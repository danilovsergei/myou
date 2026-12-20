import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/related_videos_widgets.dart';
import 'package:myou_client/ui/video_thumbnail_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProxyClient extends ProxyClient {
  final List<({String videoId, Map<String, dynamic> payload})> watchReports = [];

  _FakeProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 16,
    bool refresh = false,
  }) async =>
      const [];

  @override
  Future<void> reportWatchProgress({
    required String videoId,
    required Map<String, dynamic> payload,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    watchReports.add((videoId: videoId, payload: payload));
  }

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return ResolvedStreamData(
      youtubeId: videoId,
      title: 'Title $videoId',
      channel: 'Chan',
      channelId: 'UC_1',
      durationSeconds: 1718,
      isLive: false,
      videoStreams: [
        VideoStreamOption(
          height: 720,
          formatId: '22',
          url: 'https://example.com/$videoId.mp4',
          hasAudio: true,
        ),
      ],
      audioUrl: '',
    );
  }
}

class _FakeMediaBridge extends MediaServiceBridge {
  _FakeMediaBridge() : super(enabledOverride: false);

  @override
  Future<void> startOrUpdate({
    required String title,
    required String channel,
    required bool isPlaying,
  }) async {}

  @override
  Future<void> stop() async {}
}

class _RecordingPlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 1718);
  final List<({String url, Duration? start})> opens = [];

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

  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
  }

  @override
  Future<void> setProperty(String key, String value) async {}

  @override
  Future<void> open(String url, {Duration? start}) async {
    opens.add((url: url, start: start));
    if (start != null) _position = start;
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
  Future<void> playOrPause() async => _playing ? pause() : play();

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
  }) =>
      const SizedBox.expand();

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

  group('RecommendedVideo watch progress & formatRelativeUploadTime', () {
    test('parses watchedPercent and resumePositionSeconds and computes effectiveResumePosition', () {
      final partial = RecommendedVideo.fromJson({
        'id': 'v_partial',
        'title': 'Partial',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 1718,
        'durationText': '28:38',
        'watchedPercent': 36,
        'resumePositionSeconds': 624,
      });
      expect(partial.watchedPercent, 36);
      expect(partial.resumePositionSeconds, 624);
      expect(partial.effectiveResumePosition, const Duration(seconds: 624));

      final finished = RecommendedVideo.fromJson({
        'id': 'v_done',
        'title': 'Done',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 600,
        'durationText': '10:00',
        'watchedPercent': 98,
        'resumePositionSeconds': 590,
      });
      expect(finished.watchedPercent, 98);
      expect(finished.effectiveResumePosition, isNull);

      final nearEnd = RecommendedVideo.fromJson({
        'id': 'v_near',
        'title': 'Near End',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 600,
        'durationText': '10:00',
        'watchedPercent': 80,
        'resumePositionSeconds': 596,
      });
      expect(nearEnd.effectiveResumePosition, isNull);

      final live = RecommendedVideo.fromJson({
        'id': 'v_live',
        'title': 'Live',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': null,
        'durationText': 'LIVE',
        'isLive': true,
        'watchedPercent': 50,
        'resumePositionSeconds': 120,
      });
      expect(live.effectiveResumePosition, isNull);

      final unwatched = RecommendedVideo.fromJson({
        'id': 'v_new',
        'title': 'New',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 600,
        'durationText': '10:00',
      });
      expect(unwatched.watchedPercent, isNull);
      expect(unwatched.resumePositionSeconds, isNull);
      expect(unwatched.effectiveResumePosition, isNull);

      final clamped = RecommendedVideo.fromJson({
        'id': 'v_clamp',
        'title': 'Clamped',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 600,
        'durationText': '10:00',
        'watchedPercent': 120,
        'resumePositionSeconds': -5,
      });
      expect(clamped.watchedPercent, 100);
      expect(clamped.resumePositionSeconds, isNull);

      final zeroOrNeg = RecommendedVideo.fromJson({
        'id': 'v_zero',
        'title': 'Zero',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 100,
        'durationText': '1:40',
        'watchedPercent': 0,
        'resumePositionSeconds': 0,
      });
      expect(zeroOrNeg.watchedPercent, isNull);
      expect(zeroOrNeg.resumePositionSeconds, isNull);

      const boundary95 = RecommendedVideo(
        id: 'b95',
        title: 'B95',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 100,
        durationText: '1:40',
        watchedPercent: 95,
        resumePositionSeconds: 80,
      );
      expect(boundary95.effectiveResumePosition, isNull);

      const boundaryDurMinus5 = RecommendedVideo(
        id: 'b5',
        title: 'B5',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 100,
        durationText: '1:40',
        watchedPercent: 90,
        resumePositionSeconds: 95,
      );
      expect(boundaryDurMinus5.effectiveResumePosition, isNull);

      const noDuration = RecommendedVideo(
        id: 'bnodur',
        title: 'NoDur',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: '',
        resumePositionSeconds: 75,
      );
      expect(noDuration.effectiveResumePosition, const Duration(seconds: 75));
    });

    test('formatRelativeUploadTime passes through Innertube relative dates', () {
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: '11 hours ago'),
        '11 hours ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: 'Streamed 2 days ago'),
        'Streamed 2 days ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: 'not-a-date'),
        '',
      );
      final now = DateTime.utc(2026, 12, 20, 12, 0, 0);
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: '20261218', now: now),
        '2 days ago',
      );
      final oneHourAgo =
          now.subtract(const Duration(hours: 1)).millisecondsSinceEpoch ~/ 1000;
      expect(
        formatRelativeUploadTime(
          uploadTimestamp: oneHourAgo,
          uploadDate: '11 hours ago',
          now: now,
        ),
        '1 hour ago',
      );
    });
  });

  group('Thumbnail red watch progress bar', () {
    testWidgets('VideoThumbnailCard renders red bar for partial/full VOD and hides for unwatched/live',
        (tester) async {
      const partial = RecommendedVideo(
        id: 'p1',
        title: 'Partial',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 36,
        resumePositionSeconds: 360,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: partial, compact: true),
          ),
        ),
      );

      final barFinder = find.byKey(const Key('video_progress_bar_p1'));
      expect(barFinder, findsOneWidget);
      final frac = tester.widget<FractionallySizedBox>(
        find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
      );
      expect(frac.widthFactor, closeTo(0.36, 0.001));

      const done = RecommendedVideo(
        id: 'p_done',
        title: 'Done',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 100,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: done, compact: true),
          ),
        ),
      );
      final doneBar = find.byKey(const Key('video_progress_bar_p_done'));
      expect(doneBar, findsOneWidget);
      final doneFrac = tester.widget<FractionallySizedBox>(
        find.descendant(of: doneBar, matching: find.byType(FractionallySizedBox)),
      );
      expect(doneFrac.widthFactor, closeTo(1.0, 0.001));

      const unwatched = RecommendedVideo(
        id: 'p_new',
        title: 'New',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: unwatched, compact: true),
          ),
        ),
      );
      expect(find.byKey(const Key('video_progress_bar_p_new')), findsNothing);

      const live = RecommendedVideo(
        id: 'p_live',
        title: 'Live',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: 'LIVE',
        isLive: true,
        watchedPercent: 40,
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: live, compact: true),
          ),
        ),
      );
      expect(find.byKey(const Key('video_progress_bar_p_live')), findsNothing);
    });

    testWidgets('PortraitRelatedVideosSection renders red progress bar on related thumbnails',
        (tester) async {
      const related = RecommendedVideo(
        id: 'rel_1',
        title: 'Related Partial',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 55,
        resumePositionSeconds: 330,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PortraitRelatedVideosSection(
                videos: const [related],
                loading: false,
                error: null,
                onRetry: () {},
                onSelectVideo: (_) {},
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('video_progress_bar_rel_1')), findsOneWidget);
    });
  });

  group('PlayerScreen auto-resume from YouTube watch progress', () {
    testWidgets('resumes partial VOD and starts WatchProgressTracker at resumePositionSeconds',
        (tester) async {
      final proxy = _FakeProxyClient();
      final backend = _RecordingPlayerBackend();
      addTearDown(backend.dispose);

      const video = RecommendedVideo(
        id: 'sZ657Uon6jc',
        title: 'Partial VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1718,
        durationText: '28:38',
        watchedPercent: 36,
        resumePositionSeconds: 624,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _FakeMediaBridge(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.opens, hasLength(1));
      expect(backend.opens.first.start, const Duration(seconds: 624));

      backend.emitPosition(const Duration(seconds: 627));
      backend.emitPosition(const Duration(seconds: 630));
      await tester.pump();

      final startReport = proxy.watchReports.firstWhere(
        (r) => r.videoId == 'sZ657Uon6jc' && r.payload['event'] == 'start',
      );
      expect(startReport.payload['st'], 624.0);
    });

    testWidgets('starts finished video from beginning and honors explicit initialPosition override',
        (tester) async {
      final proxy = _FakeProxyClient();
      final finishedBackend = _RecordingPlayerBackend();
      addTearDown(finishedBackend.dispose);

      const finished = RecommendedVideo(
        id: 'done_1',
        title: 'Finished VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 100,
        resumePositionSeconds: 595,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('done'),
            video: finished,
            proxyClient: proxy,
            isTv: false,
            playerBackend: finishedBackend,
            mediaServiceBridge: _FakeMediaBridge(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(finishedBackend.opens.first.start, isNull);

      final overrideBackend = _RecordingPlayerBackend();
      addTearDown(overrideBackend.dispose);

      const partial = RecommendedVideo(
        id: 'override_1',
        title: 'Override VOD',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 30,
        resumePositionSeconds: 300,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('override'),
            video: partial,
            initialPosition: const Duration(seconds: 45),
            proxyClient: proxy,
            isTv: false,
            playerBackend: overrideBackend,
            mediaServiceBridge: _FakeMediaBridge(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(overrideBackend.opens.first.start, const Duration(seconds: 45));

      final zeroOverrideBackend = _RecordingPlayerBackend();
      addTearDown(zeroOverrideBackend.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('zero_override'),
            video: partial,
            initialPosition: Duration.zero,
            proxyClient: proxy,
            isTv: false,
            playerBackend: zeroOverrideBackend,
            mediaServiceBridge: _FakeMediaBridge(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(zeroOverrideBackend.opens.first.start, isNull);
    });
  });
}
