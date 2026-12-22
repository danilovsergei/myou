import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/main.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/external_link_service.dart';
import 'package:myou_client/services/incoming_link_service.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/youtube_link_parser.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/linkified_text.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LinksProxyClient extends ProxyClient {
  final Map<String, ResolvedStreamData> resolvedById;

  _LinksProxyClient(this.resolvedById)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolvedById[videoId] ?? resolvedById.values.first;
  }

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 2)}) async => true;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int offset = 0,
    int limit = 16,
    bool refresh = false,
  }) async =>
      const [];

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 20,
    bool refresh = false,
  }) async =>
      const [];

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      ChannelVideosData(
        channelId: channelId,
        channelName: 'Resolved $channelId',
        avatarUrl: '',
        videos: const [],
      );

  @override
  Future<PlaylistVideosData> fetchPlaylistVideos(
    String playlistId, {
    int limit = 30,
    bool refresh = false,
  }) async =>
      PlaylistVideosData(
        playlistId: playlistId,
        title: 'Resolved Playlist $playlistId',
        subtitle: '',
        videos: const [],
      );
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

class _RecordingLinksBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  final List<Duration> seeks = [];
  final List<({String url, Duration? start})> opens = [];
  int stopCalls = 0;
  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 300);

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
    opens.add((url: url, start: start));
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
    return const SizedBox.expand(key: Key('links_test_surface'));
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

void _tapLinkSpanByUrl(WidgetTester tester, String targetUrl, {Finder? within}) {
  final finder = within != null
      ? find.descendant(of: within, matching: find.byType(SelectableText))
      : find.byType(SelectableText);
  final selectable = tester.widget<SelectableText>(finder);
  final span = selectable.textSpan;
  expect(span, isNotNull, reason: 'Expected SelectableText.rich with textSpan');
  TapGestureRecognizer? matched;
  span!.visitChildren((child) {
    if (child is TextSpan && child.text == targetUrl && child.recognizer is TapGestureRecognizer) {
      matched = child.recognizer! as TapGestureRecognizer;
      return false;
    }
    return true;
  });
  expect(matched, isNotNull, reason: 'Expected link span for $targetUrl');
  matched!.onTap?.call();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ExternalLinkService.debugOpenUrlOverride = null;
    PlayerScreen.debugBackendFactory = null;
  });

  tearDown(() {
    ExternalLinkService.debugOpenUrlOverride = null;
    PlayerScreen.debugBackendFactory = null;
  });

  group('parseHttpLinkSegments', () {
    test('returns single non-link segment for plain text', () {
      final segments = parseHttpLinkSegments('Just plain text without links.');
      expect(segments.length, 1);
      expect(segments.single.isLink, isFalse);
      expect(segments.single.text, 'Just plain text without links.');
    });

    test('parses single and multiple http/https links across lines', () {
      final segments = parseHttpLinkSegments(
        'Docs: https://example.com/docs\nLegacy http://example.org/page ok',
      );
      expect(
        segments.map((s) => (s.text, s.url)).toList(),
        [
          ('Docs: ', null),
          ('https://example.com/docs', 'https://example.com/docs'),
          ('\nLegacy ', null),
          ('http://example.org/page', 'http://example.org/page'),
          (' ok', null),
        ],
      );
    });

    test('strips trailing punctuation into following plain text segment', () {
      final segments = parseHttpLinkSegments(
        "Check https://example.com/a, https://example.com/b. Also 'https://example.com/c'!",
      );
      expect(
        segments.where((s) => s.isLink).map((s) => s.url).toList(),
        [
          'https://example.com/a',
          'https://example.com/b',
          'https://example.com/c',
        ],
      );
      expect(segments.map((s) => s.text).join(),
          "Check https://example.com/a, https://example.com/b. Also 'https://example.com/c'!");
    });

    test('preserves balanced parentheses and strips unbalanced outer closing delimiters', () {
      final segments = parseHttpLinkSegments(
        'See https://en.wikipedia.org/wiki/Dart_(programming_language) and (https://en.wikipedia.org/wiki/Dart_(programming_language)).',
      );
      expect(
        segments.where((s) => s.isLink).map((s) => s.url).toList(),
        [
          'https://en.wikipedia.org/wiki/Dart_(programming_language)',
          'https://en.wikipedia.org/wiki/Dart_(programming_language)',
        ],
      );
      expect(segments.last.text, ').');
    });

    test('ignores malformed and non-http schemes', () {
      final segments = parseHttpLinkSegments(
        'Bad https:// http://. ftp://example.com javascript:alert(1)',
      );
      expect(segments.where((s) => s.isLink), isEmpty);
      expect(
        segments.map((s) => s.text).join(),
        'Bad https:// http://. ftp://example.com javascript:alert(1)',
      );
    });
  });

  group('ExternalLinkService', () {
    test('isAllowedHttpUrl validates http/https with non-empty non-dot host', () {
      expect(ExternalLinkService.isAllowedHttpUrl('https://example.com/path'), isTrue);
      expect(ExternalLinkService.isAllowedHttpUrl('http://sub.example.org:8080'), isTrue);
      expect(ExternalLinkService.isAllowedHttpUrl(''), isFalse);
      expect(ExternalLinkService.isAllowedHttpUrl('https://'), isFalse);
      expect(ExternalLinkService.isAllowedHttpUrl('http://.'), isFalse);
      expect(ExternalLinkService.isAllowedHttpUrl('ftp://example.com'), isFalse);
      expect(ExternalLinkService.isAllowedHttpUrl('javascript:alert(1)'), isFalse);
    });

    test('openUrl invokes MethodChannel myou/device openUrl and rejects invalid URLs', () async {
      const channel = MethodChannel('myou/device');
      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await ExternalLinkService.openUrl('  https://example.com/docs  ');
      expect(calls.length, 1);
      expect(calls.single.method, 'openUrl');
      expect(calls.single.arguments, {'url': 'https://example.com/docs'});

      await expectLater(
        () => ExternalLinkService.openUrl('ftp://example.com'),
        throwsArgumentError,
      );

      await ExternalLinkService.openUrl('HTTPS://Example.COM/Docs');
      expect(calls.last.arguments, {'url': 'https://example.com/Docs'});
    });

    testWidgets('openUrlWithFeedback shows SnackBar when opening fails', (tester) async {
      ExternalLinkService.debugOpenUrlOverride = (_) async {
        throw PlatformException(code: 'NO_BROWSER', message: 'No external browser available');
      };

      late BuildContext savedContext;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) {
                savedContext = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      await ExternalLinkService.openUrlWithFeedback(savedContext, 'https://example.com');
      await tester.pump();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.textContaining('Failed to open link'), findsOneWidget);
    });
  });

  group('LinkifiedSelectableText', () {
    testWidgets('renders plain SelectableText when no links exist', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkifiedSelectableText(
              text: 'No links here',
              onTapLink: (_) {},
            ),
          ),
        ),
      );

      final widget = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(widget.data, 'No links here');
      expect(widget.textSpan, isNull);
    });

    testWidgets('renders SelectableText.rich with underlined links and handles updates/dispose', (tester) async {
      final tapped = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkifiedSelectableText(
              text: 'Visit https://example.com/one.',
              onTapLink: tapped.add,
            ),
          ),
        ),
      );

      _tapLinkSpanByUrl(tester, 'https://example.com/one');
      expect(tapped, ['https://example.com/one']);

      final selectable = tester.widget<SelectableText>(find.byType(SelectableText));
      TextSpan? linkSpan;
      selectable.textSpan!.visitChildren((child) {
        if (child is TextSpan && child.text == 'https://example.com/one') {
          linkSpan = child;
          return false;
        }
        return true;
      });
      expect(linkSpan?.style?.decoration, TextDecoration.underline);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkifiedSelectableText(
              text: 'Now https://example.com/two',
              onTapLink: tapped.add,
            ),
          ),
        ),
      );
      _tapLinkSpanByUrl(tester, 'https://example.com/two');
      expect(tapped, ['https://example.com/one', 'https://example.com/two']);

      // Rebuilding with unchanged text must reuse the exact same TapGestureRecognizer.
      GestureRecognizer? firstRecognizer;
      tester.widget<SelectableText>(find.byType(SelectableText)).textSpan!.visitChildren((child) {
        if (child is TextSpan && child.recognizer is TapGestureRecognizer) {
          firstRecognizer = child.recognizer;
          return false;
        }
        return true;
      });
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LinkifiedSelectableText(
              text: 'Now https://example.com/two',
              onTapLink: tapped.add,
            ),
          ),
        ),
      );
      GestureRecognizer? secondRecognizer;
      tester.widget<SelectableText>(find.byType(SelectableText)).textSpan!.visitChildren((child) {
        if (child is TextSpan && child.recognizer is TapGestureRecognizer) {
          secondRecognizer = child.recognizer;
          return false;
        }
        return true;
      });
      expect(secondRecognizer, same(firstRecognizer));

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  group('PlayerScreen description links integration', () {
    const mainVideo = RecommendedVideo(
      id: 'mainVid0001',
      title: 'Main Video',
      channel: 'Main Channel',
      thumbnailUrl: '',
      durationSeconds: 300,
      durationText: '5:00',
    );

    ResolvedStreamData buildResolved({
      required String id,
      required String description,
    }) {
      return ResolvedStreamData(
        youtubeId: id,
        isLive: false,
        durationSeconds: 300,
        title: 'Title $id',
        channel: 'Channel $id',
        description: description,
        uploadDate: '20261201',
        videoStreams: [
          VideoStreamOption(
            height: 720,
            formatId: '22',
            url: 'http://proxy/stream/$id?itag=22',
            hasAudio: true,
          ),
        ],
        audioUrl: '',
      );
    }

    Future<void> setPortraitViewport(WidgetTester tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
    }

    testWidgets('tapping external link opens browser via ExternalLinkService', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Docs: https://example.com/docs and feed https://www.youtube.com/feed/subscriptions',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://example.com/docs',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pump();
      expect(opened, ['https://example.com/docs']);

      _tapLinkSpanByUrl(
        tester,
        'https://www.youtube.com/feed/subscriptions',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pump();
      expect(opened, ['https://example.com/docs', 'https://www.youtube.com/feed/subscriptions']);
    });

    testWidgets('tapping same-video YouTube timestamp link seeks in place without opening browser', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Jump ahead https://youtu.be/mainVid0001?t=90',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://youtu.be/mainVid0001?t=90',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 0);
      expect(backend.seeks, [const Duration(seconds: 90)]);
    });

    testWidgets('tapping same-video YouTube link without timestamp is a no-op', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Self link https://youtu.be/mainVid0001',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://youtu.be/mainVid0001',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 0);
      expect(backend.seeks, isEmpty);
    });

    testWidgets('tapping another YouTube video link replaces PlayerScreen with initialPosition', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Watch next https://youtu.be/dQw4w9WgXcQ?t=42',
        ),
        'dQw4w9WgXcQ': buildResolved(
          id: 'dQw4w9WgXcQ',
          description: 'Target video',
        ),
      });
      final backend = _RecordingLinksBackend();
      _RecordingLinksBackend? replacementBackend;
      PlayerScreen.debugBackendFactory = () {
        replacementBackend = _RecordingLinksBackend();
        return replacementBackend!;
      };
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://youtu.be/dQw4w9WgXcQ?t=42',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 1);
      final nextPlayer = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
      expect(nextPlayer.video.id, 'dQw4w9WgXcQ');
      expect(nextPlayer.initialPosition, const Duration(seconds: 42));
      expect(replacementBackend, isNotNull);
      expect(replacementBackend!.opens.single.start, const Duration(seconds: 42));
    });

    testWidgets('tapping @handle channel link opens ChannelScreen directly', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Subscribe: https://www.youtube.com/@petrelfimovofficial',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://www.youtube.com/@petrelfimovofficial',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 1);
      final channelScreen = tester.widget<ChannelScreen>(find.byType(ChannelScreen));
      expect(channelScreen.channelId, '@petrelfimovofficial');
      expect(channelScreen.initialChannelName, '@petrelfimovofficial');
    });

    testWidgets('tapping /channel/UC... link opens ChannelScreen directly', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description:
              'Subscribe To Darius M Unleashed: https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 1);
      final channelScreen = tester.widget<ChannelScreen>(find.byType(ChannelScreen));
      expect(channelScreen.channelId, 'UCSsp9ecTXWgmwQD0Ij62ffg');
      expect(channelScreen.initialChannelName, '');
    });

    testWidgets('tapping /playlist?list=... link opens PlaylistVideosScreen directly', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      ExternalLinkService.debugOpenUrlOverride = (url) async => opened.add(url);

      final proxy = _LinksProxyClient({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Full series: https://www.youtube.com/playlist?list=PLdemo123',
        ),
      });
      final backend = _RecordingLinksBackend();
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: mainVideo,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      _tapLinkSpanByUrl(
        tester,
        'https://www.youtube.com/playlist?list=PLdemo123',
        within: find.byKey(const Key('portrait_video_description')),
      );
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(backend.stopCalls, 1);
      final playlistScreen = tester.widget<PlaylistVideosScreen>(find.byType(PlaylistVideosScreen));
      expect(playlistScreen.playlist.id, 'PLdemo123');

      // Verify selecting a video from the opened playlist pushes PlayerScreen safely.
      PlayerScreen.debugBackendFactory = _RecordingLinksBackend.new;
      playlistScreen.onSelectVideo(
        const RecommendedVideo(
          id: 'plVid000001',
          title: 'Playlist Item',
          channel: 'Demo Channel',
          thumbnailUrl: '',
          durationSeconds: 120,
          durationText: '2:00',
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<PlayerScreen>(find.byType(PlayerScreen)).video.id, 'plVid000001');
    });
  });

  group('YouTubeLinkParser channel, playlist, and /e/ variants', () {
    test('parseChannel accepts @handle, /channel/, /c/, and /user/ with valid tabs and query params', () {
      final cases = <(String url, String id, String display)>[
        ('https://www.youtube.com/@petrelfimovofficial', '@petrelfimovofficial', '@petrelfimovofficial'),
        ('https://youtube.com/@petrelfimovofficial/videos', '@petrelfimovofficial', '@petrelfimovofficial'),
        ('https://m.youtube.com/@petrelfimovofficial?sub_confirmation=1', '@petrelfimovofficial', '@petrelfimovofficial'),
        ('https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg', 'UCSsp9ecTXWgmwQD0Ij62ffg', ''),
        ('https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg/videos?sub_confirmation=1', 'UCSsp9ecTXWgmwQD0Ij62ffg', ''),
        ('https://music.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg', 'UCSsp9ecTXWgmwQD0Ij62ffg', ''),
        ('https://www.youtube.com/c/LinusTechTips', 'c:LinusTechTips', 'LinusTechTips'),
        ('https://www.youtube.com/c/LinusTechTips/featured', 'c:LinusTechTips', 'LinusTechTips'),
        ('https://www.youtube.com/user/LinusTechTips', 'user:LinusTechTips', 'LinusTechTips'),
        ('https://www.youtube.com/user/LinusTechTips/videos', 'user:LinusTechTips', 'LinusTechTips'),
      ];

      for (final (url, expectedId, expectedDisplay) in cases) {
        final parsed = YouTubeLinkParser.parseChannel(url);
        expect(parsed, isNotNull, reason: 'Expected channel link for $url');
        expect(parsed!.channelId, expectedId, reason: 'channelId for $url');
        expect(parsed.displayName, expectedDisplay, reason: 'displayName for $url');
      }
    });

    test('parseChannel rejects non-channel, invalid, and non-YouTube URLs', () {
      const invalid = [
        'https://youtu.be/abc123def45',
        'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
        'https://www.youtube.com/playlist?list=PL123456',
        'https://www.youtube.com/feed/subscriptions',
        'https://www.youtube.com/@petrelfimovofficial/unknown_tab',
        'https://www.youtube.com/channel/..',
        'https://example.com/@petrelfimovofficial',
      ];
      for (final url in invalid) {
        expect(YouTubeLinkParser.parseChannel(url), isNull, reason: 'Should reject $url');
      }
    });

    test('parsePlaylist parses /playlist?list=... and rejects watch/invalid lists', () {
      final parsed = YouTubeLinkParser.parsePlaylist(
        'https://www.youtube.com/playlist?list=PL123456',
      );
      expect(parsed?.playlistId, 'PL123456');
      expect(
        YouTubeLinkParser.parsePlaylist('https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123456'),
        isNull,
      );
      expect(
        YouTubeLinkParser.parsePlaylist('https://www.youtube.com/playlist?list=VL'),
        isNull,
      );
      expect(
        YouTubeLinkParser.parsePlaylist('https://example.com/playlist?list=PL123456'),
        isNull,
      );
    });

    test('parse recognizes legacy /e/<videoId> alias', () {
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/e/dQw4w9WgXcQ')?.videoId,
        'dQw4w9WgXcQ',
      );
    });

    testWidgets('MyouApp opens incoming YouTube channel link directly in ChannelScreen', (tester) async {
      final proxy = _LinksProxyClient(const {});
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        initialLinkOverride: null,
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(proxy.dispose);
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: _RecordingLinksBackend.new,
          mediaServiceBridgeOverride: _NoopMediaBridge(),
        ),
      );
      await tester.pump();

      linkCtrl.add('https://www.youtube.com/@petrelfimovofficial');
      await tester.pumpAndSettle();

      final channelScreen = tester.widget<ChannelScreen>(find.byType(ChannelScreen));
      expect(channelScreen.channelId, '@petrelfimovofficial');
      expect(channelScreen.initialChannelName, '@petrelfimovofficial');
    });

    testWidgets('MyouApp opens incoming YouTube playlist link directly in PlaylistVideosScreen', (tester) async {
      final proxy = _LinksProxyClient(const {});
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        initialLinkOverride: null,
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(proxy.dispose);
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: _RecordingLinksBackend.new,
          mediaServiceBridgeOverride: _NoopMediaBridge(),
        ),
      );
      await tester.pump();

      linkCtrl.add('https://www.youtube.com/playlist?list=PLincoming99');
      await tester.pumpAndSettle();

      final playlistScreen = tester.widget<PlaylistVideosScreen>(find.byType(PlaylistVideosScreen));
      expect(playlistScreen.playlist.id, 'PLincoming99');
    });
  });
}
