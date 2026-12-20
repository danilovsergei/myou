import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/main.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';
import 'package:myou_client/services/incoming_link_service.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/services/youtube_link_parser.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeProxyClient extends ProxyClient {
  final List<String> resolvedIds = [];
  final List<({String videoId, Map<String, dynamic> payload})> watchReports = [];

  _FakeProxyClient()
      : super(
          httpClient: MockClient((_) async => http.Response('{"videos":[]}', 200)),
        );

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
    resolvedIds.add(videoId);
    return ResolvedStreamData(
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
  final Duration _duration = const Duration(seconds: 300);
  bool disposed = false;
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
  Future<void> setExternalAudio(String url) async {}

  void emitPosition(Duration position) {
    _position = position;
    _posCtrl.add(position);
  }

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
  }) =>
      const SizedBox.expand();

  @override
  Future<void> dispose() async {
    disposed = true;
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
  }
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

    test('finds YouTube URL after non-YouTube URL, handles uppercase host/scheme and trailing slash',
        () {
      final mixed = YouTubeLinkParser.parse(
        'Read https://example.com/post then watch HTTPS://WWW.YOUTUBE.COM/shorts/dQw4w9WgXcQ/',
      );
      expect(mixed, isNotNull);
      expect(mixed!.videoId, 'dQw4w9WgXcQ');

      final shortSlash = YouTubeLinkParser.parse('https://youtu.be/_qiwIU7-lR4/');
      expect(shortSlash?.videoId, '_qiwIU7-lR4');
    });
  });

  group('IncomingLinkService', () {
    const channel = MethodChannel('myou/links');

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('consumes initial link and forwards non-blank warm links', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'consumeInitialLink') {
          return 'https://youtu.be/_qiwIU7-lR4?t=30';
        }
        return null;
      });

      final service = IncomingLinkService();
      addTearDown(service.dispose);

      expect(await service.consumeInitialLink(), 'https://youtu.be/_qiwIU7-lR4?t=30');

      final received = <String>[];
      final sub = service.links.listen(received.add);
      addTearDown(sub.cancel);

      final codec = const StandardMethodCodec();
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onIncomingLink', '   ')),
        (_) {},
      );
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onIncomingLink', 'https://www.youtube.com/watch?v=dQw4w9WgXcQ'),
        ),
        (_) {},
      );

      await Future<void>.delayed(Duration.zero);
      expect(received, ['https://www.youtube.com/watch?v=dQw4w9WgXcQ']);
    });

    test('returns null on MissingPluginException and PlatformException', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw MissingPluginException();
      });
      final missingService = IncomingLinkService();
      addTearDown(missingService.dispose);
      expect(await missingService.consumeInitialLink(), isNull);

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'ERR', message: 'boom');
      });
      final errorService = IncomingLinkService();
      addTearDown(errorService.dispose);
      expect(await errorService.consumeInitialLink(), isNull);
    });
  });

  group('Regression tests from code review', () {
    test('MediaServiceBridge keeps newer handler active when older bridge disposes', () async {
      const channel = MethodChannel('myou/media_service');
      final codec = const StandardMethodCodec();
      final oldBridge = MediaServiceBridge(enabledOverride: true);
      final newBridge = MediaServiceBridge(enabledOverride: true);
      addTearDown(newBridge.dispose);

      final received = <String>[];
      final sub = newBridge.commands.listen(received.add);
      addTearDown(sub.cancel);

      oldBridge.dispose();

      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onMediaCommand', 'pause')),
        (_) {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(received, ['pause']);
    });

    test('WatchProgressTracker starts segment at initialPosition instead of 0', () async {
      final reports = <Map<String, dynamic>>[];
      final tracker = WatchProgressTracker(
        videoId: '_qiwIU7-lR4',
        duration: const Duration(seconds: 900),
        initialPosition: const Duration(seconds: 500),
        startThreshold: const Duration(seconds: 5),
        onReport: ({required videoId, required payload}) async {
          reports.add(payload);
        },
      );
      addTearDown(tracker.dispose);

      tracker.onPlayingChanged(true);
      tracker.onPositionTick(const Duration(seconds: 503));
      tracker.onPositionTick(const Duration(seconds: 506));
      await Future<void>.delayed(Duration.zero);

      expect(reports, hasLength(1));
      expect(reports.first['event'], 'start');
      expect(reports.first['st'], 500.0);
      expect(reports.first['et'], 506.0);
    });
  });

  group('MyouApp deep link integration', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('cold start link opens PlayerScreen at requested timestamp', (tester) async {
      final proxy = _FakeProxyClient();
      final backends = <_RecordingPlayerBackend>[];
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        initialLinkOverride: 'https://youtu.be/_qiwIU7-lR4?t=125',
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: () {
            final b = _RecordingPlayerBackend();
            backends.add(b);
            return b;
          },
          mediaServiceBridgeOverride: _FakeMediaBridge(),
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

    testWidgets('warm link replaces active PlayerScreen and keeps FeedScreen at root',
        (tester) async {
      final proxy = _FakeProxyClient();
      final backends = <_RecordingPlayerBackend>[];
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        initialLinkOverride: 'https://youtu.be/_qiwIU7-lR4?t=15',
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: () {
            final b = _RecordingPlayerBackend();
            backends.add(b);
            return b;
          },
          mediaServiceBridgeOverride: _FakeMediaBridge(),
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
      expect(
        tester.widget<PlayerScreen>(find.byType(PlayerScreen)).video.id,
        'dQw4w9WgXcQ',
      );
      expect(backends, hasLength(2));
      expect(backends[1].opens.first.url, 'https://example.com/dQw4w9WgXcQ.mp4');
      expect(backends[1].opens.first.start, isNull);
      expect(
        proxy.watchReports.any(
          (r) => r.videoId == '_qiwIU7-lR4' && r.payload['event'] == 'exit',
        ),
        isTrue,
      );
      expect(
        proxy.watchReports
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

    testWidgets('warm link arriving before initial link prevents stale overwrite',
        (tester) async {
      final proxy = _FakeProxyClient();
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        initialLinkOverride: 'https://youtu.be/_qiwIU7-lR4',
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      // Emit warm link before post-frame consumeInitialLink completes.
      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: _RecordingPlayerBackend.new,
          mediaServiceBridgeOverride: _FakeMediaBridge(),
        ),
      );
      linkCtrl.add('https://www.youtube.com/watch?v=dQw4w9WgXcQ');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.byType(PlayerScreen), findsOneWidget);
      expect(
        tester.widget<PlayerScreen>(find.byType(PlayerScreen)).video.id,
        'dQw4w9WgXcQ',
      );
    });

    testWidgets('non-YouTube shared text shows SnackBar and stays on FeedScreen',
        (tester) async {
      final proxy = _FakeProxyClient();
      final linkCtrl = StreamController<String>.broadcast();
      final linkService = IncomingLinkService(
        linkStreamOverride: linkCtrl.stream,
      );
      addTearDown(linkCtrl.close);
      addTearDown(linkService.dispose);

      await tester.pumpWidget(
        MyouApp(
          proxyClient: proxy,
          isTv: false,
          incomingLinkService: linkService,
          playerBackendFactory: _RecordingPlayerBackend.new,
          mediaServiceBridgeOverride: _FakeMediaBridge(),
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
