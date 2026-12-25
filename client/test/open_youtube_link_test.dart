import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/main.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/incoming_link_service.dart';
import 'package:myou_client/services/youtube_link_parser.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

FakeProxyClient _linkProxy({
  List<({String videoId, Map<String, dynamic> payload})>? watchReports,
}) => FakeProxyClient(
  onCheckHealth: (_) async => true,
  onReportWatchProgress: (videoId, payload) async {
    watchReports?.add((videoId: videoId, payload: payload));
  },
  onChannelVideos: (channelId, _, _) async => ChannelVideosData(
    channelId: channelId,
    channelName: 'Resolved $channelId',
    avatarUrl: '',
    videos: const [],
  ),
  onPlaylistVideos: (playlistId, _, _) async => PlaylistVideosData(
    playlistId: playlistId,
    title: 'Resolved Playlist $playlistId',
    subtitle: '',
    videos: const [],
  ),
  onResolve: (videoId, _) async => ResolvedStreamData(
    youtubeId: videoId,
    title: 'Title for $videoId',
    channel: 'Channel $videoId',
    channelId: 'UC_$videoId',
    durationSeconds: 300,
    isLive: false,
    videoStreams: [
      VideoStreamOption(
        height: 720,
        formatId: '22',
        url: 'https://example.com/$videoId.mp4',
        hasAudio: true,
      ),
    ],
    audioTracks: const [],
    audioUrl: '',
  ),
);

class _FakeIncomingLinkService implements IncomingLinkService {
  final String? initialLink;
  final Stream<String> _stream;

  _FakeIncomingLinkService({this.initialLink, required Stream<String> linkStream})
    : _stream = linkStream;

  @override
  Stream<String> get links => _stream;

  @override
  Future<String?> consumeInitialLink() async => initialLink;

  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('YouTubeLinkParser.parse', () {
    test('parses supported YouTube hosts and path formats', () {
      final cases = <String, String>{
        'https://www.youtube.com/watch?v=_qiwIU7-lR4': '_qiwIU7-lR4',
        'http://youtube.com/watch?v=_qiwIU7-lR4': '_qiwIU7-lR4',
        'https://m.youtube.com/watch?v=dQw4w9WgXcQ&feature=share': 'dQw4w9WgXcQ',
        'https://music.youtube.com/watch?v=dQw4w9WgXcQ&list=RD123': 'dQw4w9WgXcQ',
        'https://youtu.be/_qiwIU7-lR4': '_qiwIU7-lR4',
        'https://www.youtube.com/shorts/dQw4w9WgXcQ': 'dQw4w9WgXcQ',
        'https://www.youtube.com/live/dQw4w9WgXcQ': 'dQw4w9WgXcQ',
        'https://www.youtube.com/embed/dQw4w9WgXcQ': 'dQw4w9WgXcQ',
        'https://www.youtube.com/v/dQw4w9WgXcQ': 'dQw4w9WgXcQ',
      };

      for (final entry in cases.entries) {
        final parsed = YouTubeLinkParser.parse(entry.key);
        expect(parsed, isNotNull, reason: 'Expected match for ${entry.key}');
        expect(parsed!.videoId, entry.value, reason: 'Wrong ID for ${entry.key}');
        expect(parsed.startAt, isNull);
      }
    });

    test('parses query and fragment timestamps', () {
      expect(
        YouTubeLinkParser.parse('https://youtu.be/_qiwIU7-lR4?t=125')?.startAt,
        const Duration(seconds: 125),
      );
      expect(
        YouTubeLinkParser.parse('https://youtu.be/_qiwIU7-lR4?t=125s')?.startAt,
        const Duration(seconds: 125),
      );
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/watch?v=_qiwIU7-lR4&t=2m5s')?.startAt,
        const Duration(seconds: 125),
      );
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/watch?v=_qiwIU7-lR4&t=1h2m3s')?.startAt,
        const Duration(hours: 1, minutes: 2, seconds: 3),
      );
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/watch?v=_qiwIU7-lR4&t=1h5s')?.startAt,
        const Duration(hours: 1, seconds: 5),
      );
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/embed/_qiwIU7-lR4?start=45')?.startAt,
        const Duration(seconds: 45),
      );
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/watch?v=_qiwIU7-lR4#t=90')?.startAt,
        const Duration(seconds: 90),
      );
    });

    test('returns null startAt for zero, negative, or invalid timestamps', () {
      for (final raw in [
        'https://youtu.be/_qiwIU7-lR4?t=0',
        'https://youtu.be/_qiwIU7-lR4?t=-5',
        'https://youtu.be/_qiwIU7-lR4?t=abc',
        'https://youtu.be/_qiwIU7-lR4?start=0s',
      ]) {
        final parsed = YouTubeLinkParser.parse(raw);
        expect(parsed, isNotNull, reason: raw);
        expect(parsed!.startAt, isNull, reason: raw);
      }
    });

    test('extracts YouTube URL from surrounding text and trims trailing punctuation', () {
      final parsed = YouTubeLinkParser.parse(
        'Check this out: https://youtu.be/_qiwIU7-lR4?t=125). Awesome!',
      );
      expect(parsed, isNotNull);
      expect(parsed!.videoId, '_qiwIU7-lR4');
      expect(parsed.startAt, const Duration(seconds: 125));
      expect(parsed.originalUrl, 'https://youtu.be/_qiwIU7-lR4?t=125');
    });

    test('returns null for non-YouTube or non-video inputs', () {
      for (final raw in [
        '',
        '   ',
        'hello world',
        'https://example.com/watch?v=dQw4w9WgXcQ',
        'https://notyoutube.com/watch?v=dQw4w9WgXcQ',
        'https://www.youtube.com/@channel',
        'https://www.youtube.com/watch?v=short',
        'https://youtu.be/too_long_video_id_12345',
      ]) {
        expect(YouTubeLinkParser.parse(raw), isNull, reason: raw);
      }
    });

    test('toPlaceholderVideo creates a usable placeholder RecommendedVideo', () {
      final video = YouTubeLinkParser.parse('https://youtu.be/_qiwIU7-lR4')!.toPlaceholderVideo();
      expect(video.id, '_qiwIU7-lR4');
      expect(video.title, isNotEmpty);
      expect(video.thumbnailUrl, contains('_qiwIU7-lR4'));
    });

    test(
      'finds YouTube URL after non-YouTube URL, handles uppercase host/scheme and trailing slash',
      () {
        final mixed = YouTubeLinkParser.parse(
          'Read https://example.com/post then watch HTTPS://WWW.YOUTUBE.COM/shorts/dQw4w9WgXcQ/',
        );
        expect(mixed, isNotNull);
        expect(mixed!.videoId, 'dQw4w9WgXcQ');

        final shortSlash = YouTubeLinkParser.parse('https://youtu.be/_qiwIU7-lR4/');
        expect(shortSlash?.videoId, '_qiwIU7-lR4');
      },
    );
  });

  group('YouTubeLinkParser channel, playlist, and /e/ variants', () {
    test(
      'parseChannel accepts @handle, /channel/, /c/, and /user/ with valid tabs and query params',
      () {
        final cases = <(String url, String id, String display)>[
          (
            'https://www.youtube.com/@petrelfimovofficial',
            '@petrelfimovofficial',
            '@petrelfimovofficial',
          ),
          (
            'https://youtube.com/@petrelfimovofficial/videos',
            '@petrelfimovofficial',
            '@petrelfimovofficial',
          ),
          (
            'https://m.youtube.com/@petrelfimovofficial?sub_confirmation=1',
            '@petrelfimovofficial',
            '@petrelfimovofficial',
          ),
          (
            'https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg',
            'UCSsp9ecTXWgmwQD0Ij62ffg',
            '',
          ),
          (
            'https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg/videos?sub_confirmation=1',
            'UCSsp9ecTXWgmwQD0Ij62ffg',
            '',
          ),
          (
            'https://music.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg',
            'UCSsp9ecTXWgmwQD0Ij62ffg',
            '',
          ),
          ('https://www.youtube.com/c/LinusTechTips', 'c:LinusTechTips', 'LinusTechTips'),
          ('https://www.youtube.com/c/LinusTechTips/featured', 'c:LinusTechTips', 'LinusTechTips'),
          ('https://www.youtube.com/user/LinusTechTips', 'user:LinusTechTips', 'LinusTechTips'),
          (
            'https://www.youtube.com/user/LinusTechTips/videos',
            'user:LinusTechTips',
            'LinusTechTips',
          ),
        ];

        for (final (url, expectedId, expectedDisplay) in cases) {
          final parsed = YouTubeLinkParser.parseChannel(url);
          expect(parsed, isNotNull, reason: 'Expected channel link for $url');
          expect(parsed!.channelId, expectedId, reason: 'channelId for $url');
          expect(parsed.displayName, expectedDisplay, reason: 'displayName for $url');
        }
      },
    );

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
        YouTubeLinkParser.parsePlaylist(
          'https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PL123456',
        ),
        isNull,
      );
      expect(YouTubeLinkParser.parsePlaylist('https://www.youtube.com/playlist?list=VL'), isNull);
      expect(YouTubeLinkParser.parsePlaylist('https://example.com/playlist?list=PL123456'), isNull);
    });

    test('parse recognizes legacy /e/<videoId> alias', () {
      expect(
        YouTubeLinkParser.parse('https://www.youtube.com/e/dQw4w9WgXcQ')?.videoId,
        'dQw4w9WgXcQ',
      );
    });
  });

  group('IncomingLinkService', () {
    const channel = MethodChannel('myou/links');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      );
    });

    test('consumes initial link and forwards non-blank warm links', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          if (call.method == 'consumeInitialLink') {
            return 'https://youtu.be/_qiwIU7-lR4?t=30';
          }
          return null;
        },
      );

      final service = IncomingLinkService();
      addTearDown(service.dispose);

      expect(await service.consumeInitialLink(), 'https://youtu.be/_qiwIU7-lR4?t=30');

      final received = <String>[];
      final sub = service.links.listen(received.add);
      addTearDown(sub.cancel);

      final codec = const StandardMethodCodec();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onIncomingLink', '   ')),
        (_) {},
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onIncomingLink', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
        ),
        (_) {},
      );

      await pumpEventQueue();
      expect(received, ['https://www.youtube.com/watch?v=dQw4w9WgXcQ']);
    });

    test('returns null on MissingPluginException and PlatformException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          throw MissingPluginException();
        },
      );
      final missingService = IncomingLinkService();
      addTearDown(missingService.dispose);
      expect(await missingService.consumeInitialLink(), isNull);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async {
          throw PlatformException(code: 'ERR', message: 'boom');
        },
      );
      final errorService = IncomingLinkService();
      addTearDown(errorService.dispose);
      expect(await errorService.consumeInitialLink(), isNull);
    });
  });

  group('MyouApp deep link integration', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('MyouApp opens incoming YouTube channel link directly in ChannelScreen', (
      tester,
    ) async {
      final proxy = _linkProxy();
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(linkStream: linkCtrl.stream);
      addTearDown(proxy.dispose);
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: FakePlayerBackend.new,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      await tester.pump();

      linkCtrl.add('https://www.youtube.com/@petrelfimovofficial');
      await tester.pumpAndSettle();

      final channelScreen = tester.widget<ChannelScreen>(find.byType(ChannelScreen));
      expect(channelScreen.channelId, '@petrelfimovofficial');
      expect(channelScreen.initialChannelName, '@petrelfimovofficial');
    });

    testWidgets('MyouApp opens incoming YouTube playlist link directly in PlaylistVideosScreen', (
      tester,
    ) async {
      final proxy = _linkProxy();
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(linkStream: linkCtrl.stream);
      addTearDown(proxy.dispose);
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: FakePlayerBackend.new,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      await tester.pump();

      linkCtrl.add('https://www.youtube.com/playlist?list=PLincoming99');
      await tester.pumpAndSettle();

      final playlistScreen = tester.widget<PlaylistVideosScreen>(find.byType(PlaylistVideosScreen));
      expect(playlistScreen.playlist.id, 'PLincoming99');
    });

    testWidgets('cold start link opens PlayerScreen at requested timestamp', (tester) async {
      final proxy = _linkProxy();
      addTearDown(proxy.dispose);
      final backends = <FakePlayerBackend>[];
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(
        initialLink: 'https://youtu.be/_qiwIU7-lR4?t=125',
        linkStream: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: () {
            final b = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
            backends.add(b);
            return b;
          },
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(backends, hasLength(1));
      expect(backends.first.opens, hasLength(1));
      expect(backends.first.opens.first.url, 'https://example.com/_qiwIU7-lR4.mp4');
      expect(backends.first.opens.first.start, const Duration(seconds: 125));
    });

    testWidgets('warm link replaces active PlayerScreen and keeps FeedScreen at root', (
      tester,
    ) async {
      final watchReports = <({String videoId, Map<String, dynamic> payload})>[];
      final proxy = _linkProxy(watchReports: watchReports);
      addTearDown(proxy.dispose);
      final backends = <FakePlayerBackend>[];
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(
        initialLink: 'https://youtu.be/_qiwIU7-lR4?t=15',
        linkStream: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: () {
            final b = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
            backends.add(b);
            return b;
          },
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsOneWidget);
      final firstPlayerElement = tester.element(find.byType(PlayerScreen));
      expect(backends, hasLength(1));

      backends[0].emitPosition(const Duration(seconds: 18));
      backends[0].emitPosition(const Duration(seconds: 21));
      await tester.pump();

      linkCtrl.add('https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(firstPlayerElement.mounted, isFalse);
      expect(tester.widget<PlayerScreen>(find.byType(PlayerScreen)).video.id, 'dQw4w9WgXcQ');
      expect(backends, hasLength(2));
      expect(backends[1].opens.first.url, 'https://example.com/dQw4w9WgXcQ.mp4');
      expect(backends[1].opens.first.start, isNull);
      expect(
        watchReports.any((r) => r.videoId == '_qiwIU7-lR4' && r.payload['event'] == 'exit'),
        isTrue,
      );
      expect(
        watchReports
            .firstWhere((r) => r.videoId == '_qiwIU7-lR4' && r.payload['event'] == 'start')
            .payload['st'],
        15.0,
      );

      final navState = tester.state<NavigatorState>(find.byType(Navigator));
      navState.pop();
      await tester.pumpAndSettle();

      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.byType(FeedScreen), findsOneWidget);
    });

    testWidgets('warm link arriving before initial link prevents stale overwrite', (tester) async {
      final proxy = _linkProxy();
      addTearDown(proxy.dispose);
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(
        initialLink: 'https://youtu.be/_qiwIU7-lR4',
        linkStream: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      // Emit warm link before post-frame consumeInitialLink completes.
      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: FakePlayerBackend.new,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      linkCtrl.add('https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(tester.widget<PlayerScreen>(find.byType(PlayerScreen)).video.id, 'dQw4w9WgXcQ');
    });

    testWidgets('non-YouTube shared text shows SnackBar and stays on FeedScreen', (tester) async {
      final proxy = _linkProxy();
      addTearDown(proxy.dispose);
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = _FakeIncomingLinkService(linkStream: linkCtrl.stream);
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: FakePlayerBackend.new,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MyouApp(proxyClient: proxy, isTv: false, incomingLinkService: linkService),
        ),
      );
      await tester.pump();

      linkCtrl.add('Just some random note');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsNothing);
      expect(find.byType(FeedScreen), findsOneWidget);
      expect(find.textContaining('No YouTube video link found'), findsOneWidget);
    });
  });
}
