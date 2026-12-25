import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/player/player_state.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

FakeProxyClient _speedProxy(
  ResolvedStreamData resolved, {
  List<RecommendedVideo> related = const [],
}) => FakeProxyClient(
  onResolve: (_, _) async => resolved,
  onRelatedVideos: (_, _, _) async => related,
);

RecommendedVideo _sampleVideo({String id = 'vid1', String title = 'Speed Test Video'}) {
  return RecommendedVideo(
    id: id,
    title: title,
    channel: 'Test Channel',
    channelId: 'UCtest',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );
}

ResolvedStreamData _sampleResolved({
  bool isLive = false,
  List<AudioTrackOption> audioTracks = const [],
  List<VideoStreamOption>? videoStreams,
  List<VideoChapter> chapters = const [],
}) {
  return ResolvedStreamData(
    youtubeId: 'vid1',
    title: 'Speed Test Video',
    channel: 'Test Channel',
    channelId: 'UCtest',
    durationSeconds: isLive ? null : 120,
    isLive: isLive,
    videoStreams:
        videoStreams ??
        const [
          VideoStreamOption(
            formatId: '137',
            height: 1080,
            hasAudio: false,
            url: 'http://proxy/stream/vid1?itag=137',
          ),
          VideoStreamOption(
            formatId: '136',
            height: 720,
            hasAudio: false,
            url: 'http://proxy/stream/vid1?itag=136',
          ),
        ],
    audioUrl: 'http://proxy/stream/vid1?itag=140',
    audioTracks: audioTracks,
    chapters: chapters,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('formatPlaybackSpeed', () {
    test('formats whole and fractional speeds cleanly', () {
      expect(formatPlaybackSpeed(0.25), '0.25x');
      expect(formatPlaybackSpeed(0.5), '0.5x');
      expect(formatPlaybackSpeed(0.75), '0.75x');
      expect(formatPlaybackSpeed(1.0), '1x');
      expect(formatPlaybackSpeed(1.25), '1.25x');
      expect(formatPlaybackSpeed(1.5), '1.5x');
      expect(formatPlaybackSpeed(1.75), '1.75x');
      expect(formatPlaybackSpeed(2.0), '2x');
      expect(formatPlaybackSpeed(2.5), '2.5x');
      expect(formatPlaybackSpeed(3.0), '3x');
    });
  });

  group('Phone playback speed control', () {
    Future<FakePlayerBackend> pumpPortraitSpeedPlayer(WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _speedProxy(
        _sampleResolved(
          audioTracks: const [
            AudioTrackOption(
              formatId: '140-orig',
              language: 'en',
              label: 'English (Original)',
              url: 'http://proxy/stream/vid1?itag=140-orig',
              isOriginal: true,
            ),
            AudioTrackOption(
              formatId: '140-dub',
              language: 'es',
              label: 'Spanish',
              url: 'http://proxy/stream/vid1?itag=140-dub',
              isOriginal: false,
            ),
          ],
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return backend;
    }

    testWidgets('portrait 360x800 renders all pills without overflow and lists all 10 speeds', (
      tester,
    ) async {
      final backend = await pumpPortraitSpeedPlayer(tester);

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_audio_track_button')), findsOneWidget);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(find.byKey(const Key('player_quality_button')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1x'),
        ),
        findsOneWidget,
      );
      // Initial 1x non-live load must not emit prop:speed=
      expect(backend.ops.where((o) => o.startsWith('prop:speed=')), isEmpty);

      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      for (final label in [
        '0.25x',
        '0.5x',
        '0.75x',
        '1x (Normal)',
        '1.25x',
        '1.5x',
        '1.75x',
        '2x',
        '2.5x',
        '3x',
      ]) {
        expect(find.text(label), findsOneWidget);
      }
    });

    testWidgets('portrait speed menu applies 1.5x, 3x, and 0.25x to backend', (tester) async {
      final backend = await pumpPortraitSpeedPlayer(tester);

      for (final (label, prop) in [('1.5x', '1.5'), ('3x', '3.0'), ('0.25x', '0.25')]) {
        await tester.tap(find.byKey(const Key('player_speed_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        expect(backend.ops, contains('prop:speed=$prop'));
        expect(
          find.descendant(
            of: find.byKey(const Key('player_speed_button')),
            matching: find.text(label),
          ),
          findsOneWidget,
        );
      }
    });

    testWidgets('landscape renders speed pill without overflow', (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _speedProxy(_sampleResolved());
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
    });

    testWidgets('rolls back displayed speed when setProperty throws', (tester) async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _speedProxy(_sampleResolved());
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      backend.throwOnNextSpeed = true;
      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2x'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1x'),
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      're-selecting active speed reschedules auto-hide and concurrent rollback race keeps newer speed',
      (tester) async {
        final backend = FakePlayerBackend();
        addTearDown(backend.dispose);
        final proxy = _speedProxy(_sampleResolved());
        addTearDown(proxy.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: PlayerEnvironment(
              backendFactory: () => backend,
              mediaServiceBridge: NoopMediaServiceBridge(),
              child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Re-select active 1x speed -> controls must still auto-hide
        await tester.tap(find.byKey(const Key('player_speed_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('1x (Normal)'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 5));
        expect(find.byKey(const Key('player_speed_button')), findsNothing);

        // Tap surface to bring controls back, then trigger concurrent race: 1.5x fails late after 2x succeeds
        await tester.tap(find.byKey(const Key('fake_player_surface')));
        await tester.pumpAndSettle();
        final slowFail = Completer<void>();
        backend.onSetSpeed = (speed) async {
          if (speed == 1.5) {
            await slowFail.future;
            throw Exception('stale failure');
          }
        };

        await tester.tap(find.byKey(const Key('player_speed_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('1.5x'));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('player_speed_button')),
            matching: find.text('1.5x'),
          ),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('player_speed_button')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('2x'));
        await tester.pump();
        expect(
          find.descendant(
            of: find.byKey(const Key('player_speed_button')),
            matching: find.text('2x'),
          ),
          findsOneWidget,
        );

        slowFail.complete();
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byKey(const Key('player_speed_button')),
            matching: find.text('2x'),
          ),
          findsOneWidget,
        );
      },
    );
  });

  group('Google TV playback speed dialog', () {
    Future<FakePlayerBackend> pumpTvPlayer(WidgetTester tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _speedProxy(
        _sampleResolved(
          chapters: const [VideoChapter(title: 'Intro', startSeconds: 0)],
          audioTracks: const [
            AudioTrackOption(
              formatId: '140-orig',
              language: 'en',
              label: 'English (Original)',
              url: 'http://proxy/stream/vid1?itag=140-orig',
              isOriginal: true,
            ),
            AudioTrackOption(
              formatId: '140-dub',
              language: 'es',
              label: 'Spanish',
              url: 'http://proxy/stream/vid1?itag=140-dub',
              isOriginal: false,
            ),
          ],
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: true),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return backend;
    }

    testWidgets('960x540 D-pad navigation reaches speed button and returns left to audio', (
      tester,
    ) async {
      await pumpTvPlayer(tester);
      expect(tester.takeException(), isNull);
      expect(tester.widget(find.byKey(const Key('player_speed_button'))), isA<TvFocusable>());
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.byType(TvFocusable),
        ),
        findsNothing,
      );

      final playBtn = tester.widget<TvFocusable>(find.byKey(const Key('player_play_pause_button')));
      playBtn.focusNode!.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_logs_button');

      for (final expected in [
        'player_chapters_button',
        'player_audio_track_button',
        'player_speed_button',
      ]) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pump();
        expect(FocusManager.instance.primaryFocus?.debugLabel, expected);
      }

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_audio_track_button');
    });

    testWidgets('dialog lists all 10 presets, restores focus on cancel, and applies 1.25x', (
      tester,
    ) async {
      final backend = await pumpTvPlayer(tester);
      final speedBtn = tester.widget<TvFocusable>(find.byKey(const Key('player_speed_button')));
      speedBtn.focusNode!.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_playback_speed_dialog')), findsOneWidget);
      for (final s in [
        '0.25x',
        '0.5x',
        '0.75x',
        '1x',
        '1.25x',
        '1.5x',
        '1.75x',
        '2x',
        '2.5x',
        '3x',
      ]) {
        expect(find.byKey(Key('tv_speed_item_$s')), findsOneWidget);
      }

      Navigator.of(tester.element(find.byKey(const Key('tv_playback_speed_dialog')))).pop();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_speed_item_1.25x')));
      await tester.pumpAndSettle();
      expect(backend.ops, contains('prop:speed=1.25'));
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1.25x'),
        ),
        findsOneWidget,
      );
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');
    });
  });

  group('Reload preservation, reset on new video, and live stream hiding', () {
    testWidgets('preserves speed across quality switch and keeps playing if reapply throws', (
      tester,
    ) async {
      final backend = FakePlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _speedProxy(_sampleResolved());
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Choose 1.5x
      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();

      backend.ops.clear();
      // Default quality starts at 1080p; switch explicitly to 720p to trigger reload.
      expect(
        find.descendant(
          of: find.byKey(const Key('player_quality_button')),
          matching: find.text('1080p'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('player_quality_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('720p').last);
      await tester.pumpAndSettle();

      final openIdx = backend.ops.indexWhere((o) => o.startsWith('open:'));
      final speedIdx = backend.ops.indexOf('prop:speed=1.5');
      expect(openIdx, greaterThanOrEqualTo(0));
      expect(speedIdx, greaterThan(openIdx));
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1.5x'),
        ),
        findsOneWidget,
      );

      // Reapply error during reload must NOT abort playback to error overlay
      backend.throwOnNextSpeed = true;
      await tester.tap(find.byKey(const Key('player_quality_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1080p').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1x'),
        ),
        findsOneWidget,
      );
    });

    testWidgets('hides speed button on live streams', (tester) async {
      final liveBackend = FakePlayerBackend();
      addTearDown(liveBackend.dispose);
      final liveProxy = _speedProxy(_sampleResolved(isLive: true));
      addTearDown(liveProxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => liveBackend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(
              key: const ValueKey('live'),
              video: _sampleVideo(id: 'live1', title: 'Live Stream'),
              proxyClient: liveProxy,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_speed_button')), findsNothing);
    });

    testWidgets('opening a new video from related videos resets speed pill to 1x', (tester) async {
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backends = <FakePlayerBackend>[];
      addTearDown(() async {
        await Future.wait(backends.map((b) => b.dispose()));
      });

      final relatedVideo = _sampleVideo(id: 'vid2', title: 'Next Video');
      final proxy = _speedProxy(_sampleResolved(), related: [relatedVideo]);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        PlayerEnvironment(
          backendFactory: () {
            final b = FakePlayerBackend();
            backends.add(b);
            return b;
          },
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: MaterialApp(
            home: PlayerScreen(video: _sampleVideo(), proxyClient: proxy, isTv: false),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1.5x'),
        ),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Next Video'));
      await tester.tap(find.text('Next Video'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('player_speed_button')),
          matching: find.text('1x'),
        ),
        findsOneWidget,
      );
    });
  });

  group('playbackSpeedMenuLabel', () {
    test('marks 1x as Normal and formats other rates cleanly', () {
      expect(playbackSpeedMenuLabel(0.25), '0.25x');
      expect(playbackSpeedMenuLabel(1.0), '1x (Normal)');
      expect(playbackSpeedMenuLabel(1.5), '1.5x');
      expect(playbackSpeedMenuLabel(2.0), '2x');
    });
  });
}
