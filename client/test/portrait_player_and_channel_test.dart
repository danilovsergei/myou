import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PortraitTestProxyClient extends ProxyClient {
  ResolvedStreamData resolved;
  ChannelVideosData channelVideos;
  Object? channelError;
  int channelCalls = 0;

  _PortraitTestProxyClient({
    required this.resolved,
    required this.channelVideos,
  }) : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolved;
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    channelCalls++;
    if (channelError != null) throw channelError!;
    return channelVideos;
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

class _StatefulSurfaceView extends StatefulWidget {
  const _StatefulSurfaceView();

  @override
  State<_StatefulSurfaceView> createState() => _StatefulSurfaceViewState();
}

class _StatefulSurfaceViewState extends State<_StatefulSurfaceView> {
  static int initCount = 0;

  @override
  void initState() {
    super.initState();
    initCount++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand(key: Key('fake_video_surface'));
}

class _SimplePlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  bool _playing = false;
  final List<String> openedUrls = [];
  int stopCalls = 0;

  @override
  bool get isPlaying => _playing;
  @override
  Duration get position => Duration.zero;
  @override
  Duration get duration => const Duration(seconds: 213);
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
    openedUrls.add(url);
    _durCtrl.add(duration);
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
  Future<void> seek(Duration position) async {}

  @override
  Future<void> stop() async {
    stopCalls++;
    _playing = false;
    _playingCtrl.add(false);
  }

  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) {
    return const _StatefulSurfaceView();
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
    id: 'dQw4w9WgXcQ',
    title: 'Never Gonna Give You Up',
    channel: 'Rick Astley',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    thumbnailUrl: '',
    durationSeconds: 213,
    durationText: '3:33',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'dQw4w9WgXcQ',
    isLive: false,
    durationSeconds: 213,
    title: 'Never Gonna Give You Up (4K Remaster)',
    channel: 'Rick Astley',
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    description: 'Official remastered music video.\nEnjoy the classics.',
    uploadDate: '20091025',
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/dQw4w9WgXcQ?itag=137'),
    ],
    audioUrl: 'http://proxy/stream/dQw4w9WgXcQ?itag=140',
  );

  const channelData = ChannelVideosData(
    channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
    channelName: 'Rick Astley',
    avatarUrl: '',
    videos: [
      RecommendedVideo(
        id: 'newest1',
        title: 'Hold Me In Your Arms (2026)',
        channel: 'Rick Astley',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        thumbnailUrl: '',
        durationSeconds: 277,
        durationText: '4:37',
      ),
      RecommendedVideo(
        id: 'older2',
        title: 'Together Forever',
        channel: 'Rick Astley',
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        thumbnailUrl: '',
        durationSeconds: 205,
        durationText: '3:25',
      ),
    ],
  );

  test('formatUploadDate formats YYYYMMDD and handles empty or malformed values', () {
    expect(formatUploadDate('20091025'), 'Oct 25, 2009');
    expect(formatUploadDate('20260105'), 'Jan 5, 2026');
    expect(formatUploadDate(''), '');
    expect(formatUploadDate('invalid'), '');
  });

  test('ProxyClient.fetchChannelVideos parses response JSON and throws on non-200 status', () async {
    final okClient = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((req) async {
        expect(req.url.path, '/api/channel/UCuAXFkgsw1L7xaCfnd5JJOw/videos');
        return http.Response(
          jsonEncode({
            'channelId': 'UCuAXFkgsw1L7xaCfnd5JJOw',
            'channelName': 'Rick Astley',
            'avatarUrl': 'https://yt3.googleusercontent.com/avatar',
            'videos': [
              {
                'id': 'vNew',
                'title': 'Newest Song',
                'channel': 'Rick Astley',
                'channelId': 'UCuAXFkgsw1L7xaCfnd5JJOw',
                'thumbnailUrl': 'https://i.ytimg.com/vi/vNew/hq720.jpg',
                'durationSeconds': 180,
                'durationText': '3:00',
                'isLive': false,
              },
            ],
          }),
          200,
        );
      }),
    );

    final parsed = await okClient.fetchChannelVideos('UCuAXFkgsw1L7xaCfnd5JJOw');
    expect(parsed.channelName, 'Rick Astley');
    expect(parsed.avatarUrl, 'https://yt3.googleusercontent.com/avatar');
    expect(parsed.videos.single.id, 'vNew');

    final errClient = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((_) async => http.Response(jsonEncode({'error': 'channel unavailable'}), 502)),
    );
    await expectLater(
      () => errClient.fetchChannelVideos('UCuAXFkgsw1L7xaCfnd5JJOw'),
      throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
    );

    final handleClient = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((req) async {
        expect(req.url.path, '/api/channel/%40RickAstleyYT/videos');
        expect(req.url.queryParameters['refresh'], '1');
        return http.Response(
          jsonEncode({
            'channelId': '@RickAstleyYT',
            'channelName': 'Rick Astley',
            'avatarUrl': '',
            'videos': const [],
          }),
          200,
        );
      }),
    );
    final handleParsed = await handleClient.fetchChannelVideos('@RickAstleyYT', refresh: true);
    expect(handleParsed.channelId, '@RickAstleyYT');
  });

  testWidgets('ChannelScreen shows header, newest-to-oldest videos, error Retry, and TV focusable grid', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _PortraitTestProxyClient(resolved: resolved, channelVideos: channelData);
    RecommendedVideo? picked;

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
          initialChannelName: 'Rick Astley',
          proxyClient: proxy,
          isTv: false,
          onSelectVideo: (v) => picked = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('channel_header')), findsOneWidget);
    expect(find.text('Rick Astley'), findsAtLeastNWidgets(1));

    final firstTop = tester.getTopLeft(find.text('Hold Me In Your Arms (2026)')).dy;
    final secondTop = tester.getTopLeft(find.text('Together Forever')).dy;
    expect(firstTop, lessThan(secondTop));

    await tester.tap(find.text('Hold Me In Your Arms (2026)'));
    await tester.pump();
    expect(picked?.id, 'newest1');

    // Refresh error with populated list surfaces SnackBar without wiping items
    proxy.channelError = Exception('Channel fetch failed');
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();
    expect(find.textContaining('Channel fetch failed'), findsOneWidget);
    expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);

    // Initial error state shows full Retry screen and recovers when cleared
    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UC_EMPTY_ERR',
          initialChannelName: 'Err Channel',
          proxyClient: proxy,
          isTv: false,
          onSelectVideo: (v) => picked = v,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Retry'), findsOneWidget);

    proxy.channelError = null;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);

    // TV grid mode
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    proxy.channelError = null;

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
          initialChannelName: 'Rick Astley',
          proxyClient: proxy,
          isTv: true,
          onSelectVideo: (v) => picked = v,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TvFocusable), findsAtLeastNWidgets(2));
  });

  testWidgets('Portrait phone player pins video at top, shows title, channel button, upload date, description, and opens ChannelScreen', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _PortraitTestProxyClient(resolved: resolved, channelVideos: channelData);
    final backend = _SimplePlayerBackend();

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

    final viewportFinder = find.byKey(const Key('portrait_video_viewport'));
    final detailsFinder = find.byKey(const Key('portrait_video_details'));
    expect(viewportFinder, findsOneWidget);
    expect(detailsFinder, findsOneWidget);

    final viewportRect = tester.getRect(viewportFinder);
    expect(viewportRect.top, lessThanOrEqualTo(60));
    expect(viewportRect.height, closeTo(412 * 9 / 16, 2.0));

    final titleRect = tester.getRect(find.byKey(const Key('portrait_video_title')));
    expect(titleRect.top, greaterThanOrEqualTo(viewportRect.bottom));
    expect(find.text('Never Gonna Give You Up (4K Remaster)'), findsAtLeastNWidgets(1));

    expect(find.byKey(const Key('portrait_channel_button')), findsOneWidget);
    expect(find.textContaining('Oct 25, 2009'), findsOneWidget);
    expect(find.textContaining('Official remastered music video.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('portrait_channel_button')));
    await tester.pumpAndSettle();

    expect(backend.stopCalls, 1);
    expect(find.byType(ChannelScreen), findsOneWidget);
    expect(find.text('Hold Me In Your Arms (2026)'), findsOneWidget);
  });

  testWidgets('Landscape phone player uses fullscreen layout without portrait details panel', (tester) async {
    tester.view.physicalSize = const Size(915, 412);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _PortraitTestProxyClient(resolved: resolved, channelVideos: channelData);
    final backend = _SimplePlayerBackend();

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

    expect(find.byKey(const Key('portrait_video_viewport')), findsNothing);
    expect(find.byKey(const Key('portrait_video_details')), findsNothing);
  });

  testWidgets('Portrait to landscape rotation preserves video view state without stopping playback', (tester) async {
    _StatefulSurfaceViewState.initCount = 0;
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _PortraitTestProxyClient(resolved: resolved, channelVideos: channelData);
    final backend = _SimplePlayerBackend();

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

    expect(_StatefulSurfaceViewState.initCount, 1);
    expect(find.byKey(const Key('portrait_video_details')), findsOneWidget);

    tester.view.physicalSize = const Size(915, 412);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('portrait_video_details')), findsNothing);
    expect(_StatefulSurfaceViewState.initCount, 1);
    expect(backend.stopCalls, 0);

    tester.view.physicalSize = const Size(412, 915);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('portrait_video_details')), findsOneWidget);
    expect(_StatefulSurfaceViewState.initCount, 1);
    expect(backend.stopCalls, 0);
  });

  testWidgets('Default ChannelScreen pushes PlayerScreen when a channel video is tapped and returns on back', (tester) async {
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final proxy = _PortraitTestProxyClient(resolved: resolved, channelVideos: channelData);
    final backend = _SimplePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
          initialChannelName: 'Rick Astley',
          proxyClient: proxy,
          isTv: false,
          playerBackendFactory: () => backend,
          mediaServiceBridgeOverride: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Hold Me In Your Arms (2026)'));
    await tester.pumpAndSettle();

    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(backend.openedUrls, ['http://proxy/stream/dQw4w9WgXcQ?itag=137']);

    await tester.tap(find.byKey(const Key('player_back_button')));
    await tester.pumpAndSettle();

    expect(find.byType(ChannelScreen), findsOneWidget);
    expect(backend.stopCalls, 1);
  });
}
