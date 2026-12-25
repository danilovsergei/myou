import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/external_link_service.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/linkified_text.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/device_channel_mock.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

FakeProxyClient _linksProxy(Map<String, ResolvedStreamData> resolvedById) => FakeProxyClient(
  onCheckHealth: (_) async => true,
  onResolve: (videoId, _) async => resolvedById[videoId] ?? resolvedById.values.first,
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
);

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

FakePlayerBackend Function() _backendSequence(
  FakePlayerBackend first, [
  FakePlayerBackend Function()? rest,
]) {
  var usedFirst = false;
  return () {
    if (!usedFirst) {
      usedFirst = true;
      return first;
    }
    return (rest ?? FakePlayerBackend.new)();
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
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
      expect(segments.map((s) => (s.text, s.url)).toList(), [
        ('Docs: ', null),
        ('https://example.com/docs', 'https://example.com/docs'),
        ('\nLegacy ', null),
        ('http://example.org/page', 'http://example.org/page'),
        (' ok', null),
      ]);
    });

    test('strips trailing punctuation into following plain text segment', () {
      final segments = parseHttpLinkSegments(
        "Check https://example.com/a, https://example.com/b. Also 'https://example.com/c'!",
      );
      expect(segments.where((s) => s.isLink).map((s) => s.url).toList(), [
        'https://example.com/a',
        'https://example.com/b',
        'https://example.com/c',
      ]);
      expect(
        segments.map((s) => s.text).join(),
        "Check https://example.com/a, https://example.com/b. Also 'https://example.com/c'!",
      );
    });

    test('preserves balanced parentheses and strips unbalanced outer closing delimiters', () {
      final segments = parseHttpLinkSegments(
        'See https://en.wikipedia.org/wiki/Dart_(programming_language) and (https://en.wikipedia.org/wiki/Dart_(programming_language)).',
      );
      expect(segments.where((s) => s.isLink).map((s) => s.url).toList(), [
        'https://en.wikipedia.org/wiki/Dart_(programming_language)',
        'https://en.wikipedia.org/wiki/Dart_(programming_language)',
      ]);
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
      expect(isAllowedHttpUrl('https://example.com/path'), isTrue);
      expect(isAllowedHttpUrl('http://sub.example.org:8080'), isTrue);
      expect(isAllowedHttpUrl(''), isFalse);
      expect(isAllowedHttpUrl('https://'), isFalse);
      expect(isAllowedHttpUrl('http://.'), isFalse);
      expect(isAllowedHttpUrl('ftp://example.com'), isFalse);
      expect(isAllowedHttpUrl('javascript:alert(1)'), isFalse);
    });

    test('openUrl invokes MethodChannel myou/device openUrl and rejects invalid URLs', () async {
      final calls = <MethodCall>[];
      mockDeviceChannel((call) async {
        calls.add(call);
        return true;
      });

      await openExternalUrl('  https://example.com/docs  ');
      expect(calls.length, 1);
      expect(calls.single.method, 'openUrl');
      expect(calls.single.arguments, {'url': 'https://example.com/docs'});

      await expectLater(() => openExternalUrl('ftp://example.com'), throwsArgumentError);

      await openExternalUrl('HTTPS://Example.COM/Docs');
      expect(calls.last.arguments, {'url': 'https://example.com/Docs'});
    });

    testWidgets('openUrlWithFeedback shows SnackBar when opening fails', (tester) async {
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          throw PlatformException(code: 'NO_BROWSER', message: 'No external browser available');
        }
        return true;
      });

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

      await openExternalUrlWithFeedback(savedContext, 'https://example.com');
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
            body: LinkifiedSelectableText(text: 'No links here', onTapLink: (_) {}),
          ),
        ),
      );

      final widget = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(widget.data, 'No links here');
      expect(widget.textSpan, isNull);
    });

    testWidgets('renders SelectableText.rich with underlined links and handles updates/dispose', (
      tester,
    ) async {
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

    ResolvedStreamData buildResolved({required String id, required String description}) {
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
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description:
              'Docs: https://example.com/docs and feed https://www.youtube.com/feed/subscriptions',
        ),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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

    testWidgets(
      'tapping same-video YouTube timestamp link seeks in place without opening browser',
      (tester) async {
        await setPortraitViewport(tester);
        final opened = <String>[];
        mockDeviceChannel((call) async {
          if (call.method == 'openUrl') {
            opened.add((call.arguments as Map)['url'] as String);
          }
          return true;
        });

        final proxy = _linksProxy({
          'mainVid0001': buildResolved(
            id: 'mainVid0001',
            description: 'Jump ahead https://youtu.be/mainVid0001?t=90',
          ),
        });
        final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
        addTearDown(proxy.dispose);
        addTearDown(backend.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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
      },
    );

    testWidgets('tapping same-video YouTube link without timestamp is a no-op', (tester) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Self link https://youtu.be/mainVid0001',
        ),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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

    testWidgets('tapping another YouTube video link replaces PlayerScreen with initialPosition', (
      tester,
    ) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Watch next https://youtu.be/dQw4w9WgXcQ?t=42',
        ),
        'dQw4w9WgXcQ': buildResolved(id: 'dQw4w9WgXcQ', description: 'Target video'),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      FakePlayerBackend? replacementBackend;
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);
      addTearDown(() => replacementBackend?.dispose());

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend, () {
            replacementBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
            return replacementBackend!;
          }),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Subscribe: https://www.youtube.com/@petrelfimovofficial',
        ),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description:
              'Subscribe To Darius M Unleashed: https://www.youtube.com/channel/UCSsp9ecTXWgmwQD0Ij62ffg',
        ),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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

    testWidgets('tapping /playlist?list=... link opens PlaylistVideosScreen directly', (
      tester,
    ) async {
      await setPortraitViewport(tester);
      final opened = <String>[];
      mockDeviceChannel((call) async {
        if (call.method == 'openUrl') {
          opened.add((call.arguments as Map)['url'] as String);
        }
        return true;
      });

      final proxy = _linksProxy({
        'mainVid0001': buildResolved(
          id: 'mainVid0001',
          description: 'Full series: https://www.youtube.com/playlist?list=PLdemo123',
        ),
      });
      final backend = FakePlayerBackend(currentDuration: const Duration(seconds: 300));
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: _backendSequence(backend),
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: mainVideo, proxyClient: proxy, isTv: false),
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
}
