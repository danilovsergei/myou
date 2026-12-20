import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/video_share_service.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakePlaylistShareProxyClient extends ProxyClient {
  List<RecommendedVideo> homeVideos = const [];
  List<PlaylistSummary> playlists = const [];
  Map<String, PlaylistVideosData> playlistVideosById = {};

  _FakePlaylistShareProxyClient()
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async => true;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async =>
      homeVideos;

  @override
  Future<List<PlaylistSummary>> fetchPlaylists({int limit = 50, bool refresh = false}) async =>
      playlists;

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 50,
    bool refresh = false,
  }) async =>
      playlistVideosById[playlistId] ??
      PlaylistVideosData(
        playlistId: playlistId,
        title: 'Playlist',
        subtitle: '',
        videos: const [],
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const sampleVideo = RecommendedVideo(
    id: 'vid1',
    title: 'Home Feed Video',
    channel: 'Home Channel',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const samplePlaylist = PlaylistSummary(
    id: 'PLabc123',
    title: 'Roadtrip Mix',
    subtitle: '12 videos • Public',
    videoCountText: '12 videos',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    VideoShareService.debugShareOverride = null;
  });

  tearDown(() {
    VideoShareService.debugShareOverride = null;
  });

  group('VideoShareService.buildYouTubePlaylistUrl', () {
    test('builds URL for standard playlist ID', () {
      expect(
        VideoShareService.buildYouTubePlaylistUrl('PLabc_123-XYZ'),
        'https://www.youtube.com/playlist?list=PLabc_123-XYZ',
      );
    });

    test('builds URL for built-in short IDs', () {
      expect(
        VideoShareService.buildYouTubePlaylistUrl('WL'),
        'https://www.youtube.com/playlist?list=WL',
      );
      expect(
        VideoShareService.buildYouTubePlaylistUrl('LL'),
        'https://www.youtube.com/playlist?list=LL',
      );
    });

    test('trims surrounding whitespace', () {
      expect(
        VideoShareService.buildYouTubePlaylistUrl('  PL123  '),
        'https://www.youtube.com/playlist?list=PL123',
      );
    });

    test('strips accidental VL browseId prefix only when length > 2', () {
      expect(
        VideoShareService.buildYouTubePlaylistUrl('VLPL123'),
        'https://www.youtube.com/playlist?list=PL123',
      );
      expect(
        VideoShareService.buildYouTubePlaylistUrl('VLWL'),
        'https://www.youtube.com/playlist?list=WL',
      );
      expect(
        VideoShareService.buildYouTubePlaylistUrl('VL'),
        'https://www.youtube.com/playlist?list=VL',
      );
    });

    test('encodes special characters with Uri.encodeComponent', () {
      expect(
        VideoShareService.buildYouTubePlaylistUrl('PL a&b=c'),
        'https://www.youtube.com/playlist?list=PL%20a%26b%3Dc',
      );
    });

    test('returns empty string for empty or whitespace-only ID', () {
      expect(VideoShareService.buildYouTubePlaylistUrl(''), '');
      expect(VideoShareService.buildYouTubePlaylistUrl('   '), '');
    });
  });

  group('VideoShareService.sharePlaylist & sharePlaylistWithFeedback', () {
    test('passes playlist URL and trimmed title to debugShareOverride', () async {
      String? sharedText;
      String? sharedSubject;
      VideoShareService.debugShareOverride = (text, {subject}) async {
        sharedText = text;
        sharedSubject = subject;
      };

      await VideoShareService.sharePlaylist(
        playlistId: 'PLabc123',
        title: '  Roadtrip Mix  ',
      );

      expect(sharedText, 'https://www.youtube.com/playlist?list=PLabc123');
      expect(sharedSubject, 'Roadtrip Mix');
    });

    test('omits subject when title is empty or whitespace', () async {
      String? sharedText;
      String? sharedSubject = 'sentinel';
      VideoShareService.debugShareOverride = (text, {subject}) async {
        sharedText = text;
        sharedSubject = subject;
      };

      await VideoShareService.sharePlaylist(playlistId: 'PLabc123', title: '   ');

      expect(sharedText, 'https://www.youtube.com/playlist?list=PLabc123');
      expect(sharedSubject, isNull);
    });

    test('throws ArgumentError when playlistId is empty or whitespace', () async {
      await expectLater(
        VideoShareService.sharePlaylist(playlistId: ''),
        throwsA(isA<ArgumentError>()),
      );
      await expectLater(
        VideoShareService.sharePlaylist(playlistId: '   '),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('invokes MethodChannel myou/device shareText when no override is set', () async {
      const channel = MethodChannel('myou/device');
      MethodCall? recordedCall;
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        recordedCall = call;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await VideoShareService.sharePlaylist(
        playlistId: 'PLabc123',
        title: 'Roadtrip Mix',
      );

      expect(recordedCall?.method, 'shareText');
      expect(recordedCall?.arguments, {
        'text': 'https://www.youtube.com/playlist?list=PLabc123',
        'subject': 'Roadtrip Mix',
      });
    });

    testWidgets('sharePlaylistWithFeedback shows SnackBar on share failure', (tester) async {
      VideoShareService.debugShareOverride = (text, {subject}) async {
        throw PlatformException(code: 'UNAVAILABLE', message: 'Share sheet failed');
      };

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => VideoShareService.sharePlaylistWithFeedback(
                  context,
                  playlistId: 'PLabc123',
                  title: 'Roadtrip Mix',
                ),
                child: const Text('Trigger'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Trigger'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('Failed to share link:'), findsOneWidget);
      expect(find.textContaining('Share sheet failed'), findsOneWidget);
    });
  });

  group('FeedScreen playlists tab share button', () {
    testWidgets('phone shows compact share button and tapping it shares without opening playlist',
        (tester) async {
      String? sharedText;
      String? sharedSubject;
      VideoShareService.debugShareOverride = (text, {subject}) async {
        sharedText = text;
        sharedSubject = subject;
      };

      final client = _FakePlaylistShareProxyClient()
        ..homeVideos = const [sampleVideo]
        ..playlists = const [samplePlaylist];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();

      final shareBtn = find.byKey(const Key('playlist_share_button_PLabc123'));
      expect(shareBtn, findsOneWidget);
      expect(find.byTooltip('Share playlist'), findsOneWidget);
      expect(
        find.descendant(of: shareBtn, matching: find.byIcon(Icons.share_outlined)),
        findsOneWidget,
      );

      await tester.tap(shareBtn);
      await tester.pumpAndSettle();

      expect(sharedText, 'https://www.youtube.com/playlist?list=PLabc123');
      expect(sharedSubject, 'Roadtrip Mix');
      expect(find.byType(PlaylistVideosScreen), findsNothing);
    });

    testWidgets('phone playlists row with share button renders without overflow at 360x800',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakePlaylistShareProxyClient()
        ..homeVideos = const [sampleVideo]
        ..playlists = const [
          PlaylistSummary(
            id: 'PLlong',
            title: 'An Extraordinarily Long Playlist Title That Wraps Cleanly Across Multiple Lines',
            subtitle: 'Private • Updated yesterday • 1,234 videos in collection',
            videoCountText: '1,234 videos',
          ),
        ];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('playlist_share_button_PLlong')), findsOneWidget);
    });

    testWidgets('TV playlists grid hides share button', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final client = _FakePlaylistShareProxyClient()
        ..homeVideos = const [sampleVideo]
        ..playlists = const [samplePlaylist];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_playlists')));
      await tester.pumpAndSettle();

      expect(find.text('Roadtrip Mix'), findsOneWidget);
      expect(find.byKey(const Key('playlist_share_button_PLabc123')), findsNothing);
    });
  });
}
