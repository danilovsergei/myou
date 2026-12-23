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
import 'package:myou_client/services/watch_progress_store.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProxyClient extends ProxyClient {
  List<RecommendedVideo> homeVideos = const [];
  List<RecommendedVideo> historyVideos = const [];
  List<RecommendedVideo> searchResults = const [];
  ChannelVideosData? channelData;
  PlaylistVideosData? playlistData;
  Completer<ResolvedStreamData>? pendingResolve;

  _FakeProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async =>
      homeVideos;

  @override
  Future<List<RecommendedVideo>> fetchHistory({
    int limit = 30,
    bool refresh = false,
  }) async =>
      historyVideos;

  @override
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      searchResults;

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      channelData!;

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
    bool refresh = false,
  }) async =>
      playlistData!;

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
    Duration timeout = const Duration(seconds: 5),
  }) async {}

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (pendingResolve != null) {
      return pendingResolve!.future;
    }
    return ResolvedStreamData(
      youtubeId: videoId,
      title: 'Title $videoId',
      channel: 'Chan',
      channelId: 'UC_1',
      durationSeconds: 600,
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

class _RecordingBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration;
  final List<Duration?> openStarts;

  _RecordingBackend({
    this.openStarts = const [],
    Duration duration = const Duration(seconds: 600),
  }) : _duration = duration;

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
    openStarts.add(start);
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

double? _progressWidthFactor(WidgetTester tester, String videoId) {
  final barFinder = find.byKey(Key('video_progress_bar_$videoId'));
  if (barFinder.evaluate().isEmpty) return null;
  final frac = tester.widget<FractionallySizedBox>(
    find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
  );
  return frac.widthFactor;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('WatchProgressStore', () {
    test('records mid-video progress, completion, rewind to zero, ignores live, and clears/disposes safely', () {
      final store = WatchProgressStore();
      var notifications = 0;
      store.addListener(() => notifications++);

      const base = RecommendedVideo(
        id: 'v1',
        title: 'Video 1',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 1000,
        durationText: '16:40',
        watchedPercent: 10,
        resumePositionSeconds: 100,
      );

      // Mid-video update
      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 245),
        duration: const Duration(seconds: 1000),
      );
      final mid = store.applyTo(base);
      expect(mid.resumePositionSeconds, 245);
      expect(mid.watchedPercent, 25);
      expect(mid.effectiveResumePosition, const Duration(seconds: 245));
      expect(notifications, 1);

      // Near-end / >= 95% completion
      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 996),
        duration: const Duration(seconds: 1000),
      );
      final completed = store.applyTo(base);
      expect(completed.watchedPercent, 100);
      expect(completed.effectiveResumePosition, isNull);
      expect(notifications, 2);

      // Rewind to zero overrides stale server progress
      const staleServer = RecommendedVideo(
        id: 'v1',
        title: 'Video 1',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 600,
        durationText: '10:00',
        watchedPercent: 50,
        resumePositionSeconds: 300,
      );
      store.record(
        videoId: 'v1',
        position: Duration.zero,
        duration: const Duration(seconds: 600),
      );
      final rewound = store.applyTo(staleServer);
      expect(rewound.resumePositionSeconds, isNull);
      expect(rewound.watchedPercent, isNull);
      expect(rewound.effectiveResumePosition, isNull);
      expect(notifications, 3);

      // Live stream is ignored
      const liveVideo = RecommendedVideo(
        id: 'live1',
        title: 'Live',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: 'LIVE',
        isLive: true,
      );
      store.record(
        videoId: 'live1',
        position: const Duration(seconds: 120),
        duration: const Duration(seconds: 600),
        isLive: true,
      );
      expect(store.progressFor('live1'), isNull);
      expect(identical(store.applyTo(liveVideo), liveVideo), isTrue);
      expect(notifications, 3);

      // Duplicate record does not emit extra notification
      store.record(
        videoId: 'v1',
        position: Duration.zero,
        duration: const Duration(seconds: 600),
      );
      expect(notifications, 3);

      // Short video (<= 5s) at 0:00 must NOT be marked 100% watched
      const shortVideo = RecommendedVideo(
        id: 'short1',
        title: 'Short',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 4,
        durationText: '0:04',
      );
      store.record(
        videoId: 'short1',
        position: Duration.zero,
        duration: const Duration(seconds: 4),
      );
      final shortApplied = store.applyTo(shortVideo);
      expect(shortApplied.watchedPercent, isNull);
      expect(shortApplied.resumePositionSeconds, isNull);

      // Unknown duration with position > 0 preserves existing server watchedPercent
      store.record(
        videoId: 'v_unknown_dur',
        position: const Duration(seconds: 120),
        duration: Duration.zero,
      );
      const serverWithPct = RecommendedVideo(
        id: 'v_unknown_dur',
        title: 'Unknown dur',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: '',
        watchedPercent: 40,
        resumePositionSeconds: 60,
      );
      final keptPct = store.applyTo(serverWithPct);
      expect(keptPct.resumePositionSeconds, 120);
      expect(keptPct.watchedPercent, 40);

      // clear() resets and notifies
      final beforeClear = notifications;
      store.clear();
      expect(store.progressFor('v1'), isNull);
      expect(store.applyTo(base).resumePositionSeconds, 100);
      expect(notifications, beforeClear + 1);

      // dispose() prevents post-dispose notifications
      store.dispose();
      store.record(
        videoId: 'v1',
        position: const Duration(seconds: 50),
        duration: const Duration(seconds: 600),
      );
      store.clear();
      expect(notifications, beforeClear + 1);
    });

    test('reconcileWithServer drops expired local overrides while keeping recent ones', () {
      var now = DateTime.utc(2026, 12, 22, 12, 0, 0);
      final store = WatchProgressStore(clock: () => now);
      addTearDown(store.dispose);

      store.record(
        videoId: 'old_vid',
        position: const Duration(seconds: 120),
        duration: const Duration(seconds: 600),
      );
      now = now.add(const Duration(minutes: 2));
      store.record(
        videoId: 'new_vid',
        position: const Duration(seconds: 240),
        duration: const Duration(seconds: 600),
      );

      // At t+3m: old_vid is 3m old (>= 2m cutoff -> dropped), new_vid is 1m old (kept)
      now = now.add(const Duration(minutes: 1));
      store.reconcileWithServer(const [
        RecommendedVideo(
          id: 'old_vid',
          title: 'Old',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 600,
          durationText: '10:00',
          watchedPercent: 90,
          resumePositionSeconds: 540,
        ),
        RecommendedVideo(
          id: 'new_vid',
          title: 'New',
          channel: 'Chan',
          thumbnailUrl: '',
          durationSeconds: 600,
          durationText: '10:00',
          watchedPercent: 10,
          resumePositionSeconds: 60,
        ),
      ]);

      expect(store.progressFor('old_vid'), isNull);
      expect(store.progressFor('new_vid')?.resumePositionSeconds, 240);
    });

    test('ProxyClient.setBaseUrl to a new server clears watchProgress', () async {
      final proxy = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(proxy.dispose);

      proxy.watchProgress.record(
        videoId: 'vid_a',
        position: const Duration(seconds: 120),
        duration: const Duration(seconds: 600),
      );
      expect(proxy.watchProgress.progressFor('vid_a'), isNotNull);

      // Same URL preserves progress
      await proxy.setBaseUrl('http://192.168.31.49:8090/');
      expect(proxy.watchProgress.progressFor('vid_a'), isNotNull);

      // Different server clears progress
      await proxy.setBaseUrl('http://10.0.0.2:8090');
      expect(proxy.watchProgress.progressFor('vid_a'), isNull);
    });
  });

  group('FeedScreen + PlayerScreen local watch progress sync', () {
    const staleVideo = RecommendedVideo(
      id: 'sync_vid',
      title: 'Sync Test Video',
      channel: 'Table Tennis TV',
      channelId: 'UC_1',
      thumbnailUrl: '',
      durationSeconds: 600,
      durationText: '10:00',
      watchedPercent: 10,
      resumePositionSeconds: 60,
    );

    testWidgets('Home and History tabs update progress bar on back and resume from updated position', (tester) async {
      final proxy = _FakeProxyClient()
        ..homeVideos = const [staleVideo]
        ..historyVideos = const [staleVideo];
      addTearDown(proxy.dispose);

      final openStarts = <Duration?>[];
      late _RecordingBackend activeBackend;
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: FeedScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (video) {
              activeBackend = _RecordingBackend(openStarts: openStarts);
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => PlayerScreen(
                    video: video,
                    proxyClient: proxy,
                    isTv: false,
                    playerBackend: activeBackend,
                    mediaServiceBridge: _NoopMediaBridge(),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Initially 10% (60s / 600s)
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

      // Switch to History first so it is also loaded with the stale 60s entry
      await tester.tap(find.byKey(const Key('feed_tab_history')));
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

      // Switch back to Home and open video
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync Test Video'));
      await tester.pumpAndSettle();

      expect(openStarts, [const Duration(seconds: 60)]);

      // Play to 300s (50%) and press Back
      activeBackend.emitPosition(const Duration(seconds: 300));
      await tester.pump();
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pumpAndSettle();

      // Home tab immediately displays 50%
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.50, 0.001));

      // History tab (already loaded with stale entry) also displays 50%
      await tester.tap(find.byKey(const Key('feed_tab_history')));
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.50, 0.001));

      // Re-opening from History resumes at 300s
      await tester.tap(find.text('Sync Test Video'));
      await tester.pumpAndSettle();
      expect(openStarts.last, const Duration(seconds: 300));
    });

    testWidgets('Backing out while loading does not overwrite existing watch progress', (tester) async {
      final pending = Completer<ResolvedStreamData>();
      final proxy = _FakeProxyClient()
        ..homeVideos = const [staleVideo]
        ..pendingResolve = pending;
      addTearDown(proxy.dispose);

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: FeedScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (video) {
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => PlayerScreen(
                    video: video,
                    proxyClient: proxy,
                    isTv: false,
                    playerBackend: _RecordingBackend(openStarts: []),
                    mediaServiceBridge: _NoopMediaBridge(),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

      await tester.tap(find.text('Sync Test Video'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Press back while resolveVideo is still pending
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pumpAndSettle();

      // Progress remains untouched at 10%
      expect(proxy.watchProgress.progressFor('sync_vid'), isNull);
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));
    });

    testWidgets('Programmatic Navigator.pop disposes PlayerScreen safely without locked-tree exception and updates feed', (tester) async {
      final proxy = _FakeProxyClient()..homeVideos = const [staleVideo];
      addTearDown(proxy.dispose);

      final openStarts = <Duration?>[];
      late _RecordingBackend activeBackend;
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: FeedScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (video) {
              activeBackend = _RecordingBackend(openStarts: openStarts);
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => PlayerScreen(
                    video: video,
                    proxyClient: proxy,
                    isTv: false,
                    playerBackend: activeBackend,
                    mediaServiceBridge: _NoopMediaBridge(),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sync Test Video'));
      await tester.pumpAndSettle();
      activeBackend.emitPosition(const Duration(seconds: 480));
      await tester.pump();

      // Pop directly (bypasses _handleExit so dispose() fallback runs while tree is locked)
      navKey.currentState!.pop();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.80, 0.001));
    });

    testWidgets('PlaylistVideosScreen, SearchScreen, and ChannelScreen react to watchProgress updates and forward updated video', (tester) async {
      final proxy = _FakeProxyClient()
        ..playlistData = const PlaylistVideosData(
          playlistId: 'PL1',
          title: 'My Playlist',
          videos: [staleVideo],
        )
        ..searchResults = const [staleVideo]
        ..channelData = const ChannelVideosData(
          channelId: 'UC_1',
          channelName: 'Table Tennis TV',
          avatarUrl: '',
          videos: [staleVideo],
        );
      addTearDown(proxy.dispose);

      RecommendedVideo? selected;

      // 1. PlaylistVideosScreen
      await tester.pumpWidget(
        MaterialApp(
          home: PlaylistVideosScreen(
            playlist: const PlaylistSummary(id: 'PL1', title: 'My Playlist'),
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 420),
        duration: const Duration(seconds: 600),
      );
      await tester.pump();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.resumePositionSeconds, 420);

      // 2. SearchScreen
      selected = null;
      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.enterText(find.byKey(const Key('search_query_field')), 'sync');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.resumePositionSeconds, 420);

      // 3. ChannelScreen
      selected = null;
      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: 'UC_1',
            initialChannelName: 'Table Tennis TV',
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 598),
        duration: const Duration(seconds: 600),
      );
      await tester.pump();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(1.0, 0.001));
      await tester.ensureVisible(find.text('Sync Test Video'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.watchedPercent, 100);
      expect(selected?.effectiveResumePosition, isNull);
    });
  });
}
