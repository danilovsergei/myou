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
import 'package:shared_preferences/shared_preferences.dart';

class _AudioProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;

  _AudioProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;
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

class _RecordingAudioPlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  final List<String> openUrls = [];
  final List<String> externalAudioUrls = [];
  bool throwOnNextExternalAudio = false;
  bool _playing = false;
  final Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 120);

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
    openUrls.add(url);
    _durCtrl.add(_duration);
    _posCtrl.add(_position);
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    if (throwOnNextExternalAudio) {
      throwOnNextExternalAudio = false;
      throw Exception('audio switch failed');
    }
    externalAudioUrls.add(audioUrl);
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
  Future<void> seek(Duration position) async {}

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
    return const SizedBox.expand(key: Key('audio_test_surface'));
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
    id: '_qiwIU7-lR4',
    title: 'OLED Video',
    channel: 'Tech Channel',
    thumbnailUrl: 'https://i.ytimg.com/vi/_qiwIU7-lR4/hqdefault.jpg',
    durationSeconds: 600,
    durationText: '10:00',
  );

  const ruUrl = 'http://proxy/stream/_qiwIU7-lR4?itag=140-4';
  const enUrl = 'http://proxy/stream/_qiwIU7-lR4?itag=140-2';
  const esUrl = 'http://proxy/stream/_qiwIU7-lR4?itag=140-0';

  const multiAudioResolved = ResolvedStreamData(
    youtubeId: '_qiwIU7-lR4',
    isLive: false,
    durationSeconds: 600,
    videoStreams: [
      VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/_qiwIU7-lR4?itag=137'),
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/_qiwIU7-lR4?itag=136'),
    ],
    audioUrl: ruUrl,
    audioTracks: [
      AudioTrackOption(
        formatId: '140-4',
        language: 'ru',
        label: 'Russian',
        url: ruUrl,
        isOriginal: true,
      ),
      AudioTrackOption(
        formatId: '140-2',
        language: 'en-US',
        label: 'English (US)',
        url: enUrl,
        isOriginal: false,
      ),
      AudioTrackOption(
        formatId: '140-0',
        language: 'es-US',
        label: 'Spanish (US)',
        url: esUrl,
        isOriginal: false,
      ),
    ],
  );

  const singleAudioResolved = ResolvedStreamData(
    youtubeId: 'single_123',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/single_123?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/single_123?itag=140',
    audioTracks: [
      AudioTrackOption(
        formatId: '140',
        language: 'en',
        label: 'English',
        url: 'http://proxy/stream/single_123?itag=140',
        isOriginal: true,
      ),
    ],
  );

  test('ResolvedStreamData.fromJson parses audioTracks and defaults safely when omitted', () {
    final parsed = ResolvedStreamData.fromJson({
      'youtubeId': '_qiwIU7-lR4',
      'isLive': false,
      'durationSeconds': 600,
      'videoStreams': [],
      'audioUrl': ruUrl,
      'audioTracks': [
        {
          'formatId': '140-4',
          'language': 'ru',
          'label': 'Russian',
          'url': ruUrl,
          'isOriginal': true,
        },
        {
          'formatId': '140-2',
          'language': 'en-US',
          'label': 'English (US)',
          'url': enUrl,
          'isOriginal': false,
        },
        {
          'formatId': '140-0',
          'language': 'es-US',
          'label': 'Spanish (US)',
          'url': esUrl,
          'isOriginal': false,
        },
      ],
    });

    expect(parsed.audioTracks.length, 3);
    expect(parsed.audioTracks[0].displayLabel, 'Russian (Original)');
    expect(parsed.audioTracks[0].shortCode, 'RU');
    expect(parsed.audioTracks[1].displayLabel, 'English (US)');
    expect(parsed.audioTracks[1].shortCode, 'EN');
    expect(parsed.audioTracks[2].shortCode, 'ES');

    final legacy = ResolvedStreamData.fromJson({
      'youtubeId': 'old_vid',
      'isLive': false,
      'videoStreams': [],
      'audioUrl': 'http://proxy/stream/old_vid?itag=140',
    });
    expect(legacy.audioTracks, isEmpty);

    const noLabelOrig = AudioTrackOption(
      formatId: '140',
      language: 'ru',
      label: '',
      url: ruUrl,
      isOriginal: true,
    );
    expect(noLabelOrig.displayLabel, 'ru (Original)');
  });

  testWidgets('hides audio track button when only one audio track exists', (tester) async {
    final proxy = _AudioProxyClient(singleAudioResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    expect(find.byKey(const Key('player_audio_track_button')), findsNothing);
  });

  testWidgets('phone player defaults to original audio, switches live without reloading video, and preserves track across quality switch', (tester) async {
    final proxy = _AudioProxyClient(multiAudioResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    expect(backend.openUrls.length, 1);
    expect(backend.externalAudioUrls, [ruUrl]);

    final button = find.byKey(const Key('player_audio_track_button'));
    expect(button, findsOneWidget);
    expect(find.descendant(of: button, matching: find.text('RU')), findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('Russian (Original)'), findsOneWidget);
    expect(find.text('English (US)'), findsOneWidget);
    expect(find.text('Spanish (US)'), findsOneWidget);

    await tester.tap(find.text('English (US)'));
    await tester.pumpAndSettle();

    // Live audio switch: no extra open() call
    expect(backend.openUrls.length, 1);
    expect(backend.externalAudioUrls, [ruUrl, enUrl]);
    expect(find.descendant(of: button, matching: find.text('EN')), findsOneWidget);

    // Switch quality -> preserves English audio track
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p'));
    await tester.pumpAndSettle();

    expect(backend.openUrls.length, 2);
    expect(backend.externalAudioUrls.last, enUrl);
    expect(find.descendant(of: button, matching: find.text('EN')), findsOneWidget);
  });

  testWidgets('TV player opens audio track dialog and switches audio live', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    final proxy = _AudioProxyClient(multiAudioResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    final button = find.byKey(const Key('player_audio_track_button'));
    expect(button, findsOneWidget);
    expect(find.descendant(of: button, matching: find.text('RU')), findsOneWidget);

    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('Audio Track'), findsOneWidget);
    expect(find.text('Spanish (US)'), findsOneWidget);

    await tester.tap(find.text('Spanish (US)'));
    await tester.pumpAndSettle();

    expect(backend.openUrls.length, 1);
    expect(backend.externalAudioUrls, [ruUrl, esUrl]);
    expect(find.descendant(of: button, matching: find.text('ES')), findsOneWidget);
  });

  testWidgets('hides audio track button when selected stream is muxed (hasAudio: true)', (tester) async {
    const muxedResolved = ResolvedStreamData(
      youtubeId: 'muxed_1',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 360,
          formatId: '18',
          url: 'http://proxy/stream/muxed_1?itag=18',
          hasAudio: true,
        ),
      ],
      audioUrl: ruUrl,
      audioTracks: [
        AudioTrackOption(formatId: '140-4', language: 'ru', label: 'Russian', url: ruUrl, isOriginal: true),
        AudioTrackOption(formatId: '140-2', language: 'en-US', label: 'English (US)', url: enUrl),
      ],
    );
    final proxy = _AudioProxyClient(muxedResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    expect(find.byKey(const Key('player_audio_track_button')), findsNothing);
    expect(backend.externalAudioUrls, isEmpty);
  });

  testWidgets('reverts audio track badge when setExternalAudio fails during live switch', (tester) async {
    final proxy = _AudioProxyClient(multiAudioResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    final button = find.byKey(const Key('player_audio_track_button'));
    expect(find.descendant(of: button, matching: find.text('RU')), findsOneWidget);

    backend.throwOnNextExternalAudio = true;
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('English (US)'));
    await tester.pumpAndSettle();

    expect(find.descendant(of: button, matching: find.text('RU')), findsOneWidget);
  });

  testWidgets('TV audio track dialog scrolls cleanly with 15 tracks at 960x540', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    final manyTracks = List.generate(
      15,
      (i) => AudioTrackOption(
        formatId: '140-$i',
        language: 'l$i',
        label: 'Language $i',
        url: 'http://proxy/stream/v?itag=140-$i',
        isOriginal: i == 0,
      ),
    );
    final proxy = _AudioProxyClient(
      ResolvedStreamData(
        youtubeId: 'many_audio',
        isLive: false,
        durationSeconds: 120,
        videoStreams: const [
          VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/v?itag=136'),
        ],
        audioUrl: manyTracks.first.url,
        audioTracks: manyTracks,
      ),
    );
    final backend = _RecordingAudioPlayerBackend();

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

    await tester.tap(find.byKey(const Key('player_audio_track_button')));
    await tester.pumpAndSettle();

    expect(find.text('Audio Track'), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow 360x800 portrait phone top bar renders audio and quality pills without overflow', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    final proxy = _AudioProxyClient(multiAudioResolved);
    final backend = _RecordingAudioPlayerBackend();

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

    expect(find.byKey(const Key('player_audio_track_button')), findsOneWidget);
    expect(find.byKey(const Key('player_quality_button')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
