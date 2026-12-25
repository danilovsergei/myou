import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

FakeProxyClient _audioProxy(ResolvedStreamData resolved) =>
    FakeProxyClient(onResolve: (_, _) async => resolved);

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
      VideoStreamOption(
        height: 1080,
        formatId: '137',
        url: 'http://proxy/stream/_qiwIU7-lR4?itag=137',
      ),
      VideoStreamOption(
        height: 720,
        formatId: '136',
        url: 'http://proxy/stream/_qiwIU7-lR4?itag=136',
      ),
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
      VideoStreamOption(
        height: 720,
        formatId: '136',
        url: 'http://proxy/stream/single_123?itag=136',
      ),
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
    final proxy = _audioProxy(singleAudioResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_audio_track_button')), findsNothing);
  });

  testWidgets(
    'phone player defaults to original audio, switches live without reloading video, and preserves track across quality switch',
    (tester) async {
      final proxy = _audioProxy(multiAudioResolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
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
    },
  );

  testWidgets('TV player opens audio track dialog and switches audio live', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());

    final proxy = _audioProxy(multiAudioResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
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

  testWidgets('hides audio track button when selected stream is muxed (hasAudio: true)', (
    tester,
  ) async {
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
        AudioTrackOption(
          formatId: '140-4',
          language: 'ru',
          label: 'Russian',
          url: ruUrl,
          isOriginal: true,
        ),
        AudioTrackOption(formatId: '140-2', language: 'en-US', label: 'English (US)', url: enUrl),
      ],
    );
    final proxy = _audioProxy(muxedResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('player_audio_track_button')), findsNothing);
    expect(backend.externalAudioUrls, isEmpty);
  });

  testWidgets('reverts audio track badge when setExternalAudio fails during live switch', (
    tester,
  ) async {
    final proxy = _audioProxy(multiAudioResolved);
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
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
    final proxy = _audioProxy(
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
    addTearDown(proxy.dispose);
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: video, proxyClient: proxy, isTv: true),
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

  testWidgets(
    'narrow 360x800 portrait phone top bar renders audio and quality pills without overflow',
    (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _audioProxy(multiAudioResolved);
      addTearDown(proxy.dispose);
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('player_audio_track_button')), findsOneWidget);
      expect(find.byKey(const Key('player_quality_button')), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
