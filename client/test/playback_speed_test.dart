import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SpeedProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;
  final List<RecommendedVideo> related;

  _SpeedProxyClient(this.resolved, {this.related = const []})
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async => resolved;

  @override
  Future<List<RecommendedVideo>> fetchRelatedVideos(
    String videoId, {
    int limit = 15,
    bool refresh = false,
  }) async =>
      related;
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

class _SpeedPlayerBackend implements PlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();

  final List<String> ops = [];
  bool throwOnNextSpeed = false;
  Future<void> Function(double speed)? onSetSpeed;
  bool _disposed = false;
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
  Future<void> setProperty(String key, String value) async {
    if (key == 'speed') {
      final parsed = double.tryParse(value);
      if (parsed != null && onSetSpeed != null) {
        await onSetSpeed!(parsed);
      } else if (throwOnNextSpeed) {
        throwOnNextSpeed = false;
        throw Exception('mpv speed failed');
      }
    }
    ops.add('prop:$key=$value');
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    ops.add('open:$url');
    _durCtrl.add(_duration);
    _posCtrl.add(_position);
  }

  @override
  Future<void> setExternalAudio(String audioUrl) async {
    ops.add('audio:$audioUrl');
  }

  @override
  Future<void> play() async {
    ops.add('play');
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
    return const SizedBox.expand(key: Key('speed_test_surface'));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    unawaited(_playingCtrl.close());
    unawaited(_posCtrl.close());
    unawaited(_durCtrl.close());
    unawaited(_bufCtrl.close());
    unawaited(_errCtrl.close());
  }
}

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
    videoStreams: videoStreams ??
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
    testWidgets('portrait 360x800 renders all pills without overflow and selects 0.25x, 1.5x, 3x',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(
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

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_audio_track_button')), findsOneWidget);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(find.byKey(const Key('player_quality_button')), findsOneWidget);
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1x')), findsOneWidget);
      // Initial 1x non-live load must not emit prop:speed=
      expect(backend.ops.where((o) => o.startsWith('prop:speed=')), isEmpty);

      // Open menu and verify all 10 options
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

      // Select 1.5x
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(backend.ops, contains('prop:speed=1.5'));
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1.5x')), findsOneWidget);

      // Select 3x
      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('3x'));
      await tester.pumpAndSettle();
      expect(backend.ops, contains('prop:speed=3.0'));
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('3x')), findsOneWidget);

      // Select 0.25x
      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('0.25x'));
      await tester.pumpAndSettle();
      expect(backend.ops, contains('prop:speed=0.25'));
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('0.25x')), findsOneWidget);
    });

    testWidgets('landscape renders speed pill without overflow', (tester) async {
      tester.view.physicalSize = const Size(800, 360);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(_sampleResolved());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
    });

    testWidgets('rolls back displayed speed when setProperty throws', (tester) async {
      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(_sampleResolved());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      backend.throwOnNextSpeed = true;
      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2x'));
      await tester.pumpAndSettle();

      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1x')), findsOneWidget);
    });

    testWidgets('re-selecting active speed reschedules auto-hide and concurrent rollback race keeps newer speed',
        (tester) async {
      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(_sampleResolved());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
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
      await tester.tap(find.byKey(const Key('speed_test_surface')));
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
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1.5x')), findsOneWidget);

      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('2x'));
      await tester.pump();
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('2x')), findsOneWidget);

      slowFail.complete();
      await tester.pumpAndSettle();
      expect(find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('2x')), findsOneWidget);
    });
  });

  group('Google TV playback speed dialog', () {
    testWidgets('960x540 D-pad navigation reaches speed button, opens dialog, selects 1.25x, restores focus',
        (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(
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

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.byType(TvFocusable)),
        findsNothing,
      );
      expect(tester.widget(find.byKey(const Key('player_speed_button'))), isA<TvFocusable>());

      // Focus play button, then D-pad Up -> Logs, Right -> Chapters -> Audio -> Speed
      final playBtn = tester.widget<TvFocusable>(find.byKey(const Key('player_play_pause_button')));
      playBtn.focusNode!.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_logs_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_chapters_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_audio_track_button');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');

      // Open dialog and verify all 10 presets are listed
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_playback_speed_dialog')), findsOneWidget);
      for (final keySuffix in ['0.25x', '0.5x', '0.75x', '1x', '1.25x', '1.5x', '1.75x', '2x', '2.5x', '3x']) {
        expect(find.byKey(Key('tv_speed_item_$keySuffix')), findsOneWidget);
      }

      // Cancel dialog without selecting restores focus to speed button
      Navigator.of(tester.element(find.byKey(const Key('tv_playback_speed_dialog')))).pop();
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');

      // Verify arrowLeft returns to audio track button, then back to speed button
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_audio_track_button');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');

      // Re-open and select 1.25x
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_speed_item_1.25x')));
      await tester.pumpAndSettle();
      expect(backend.ops, contains('prop:speed=1.25'));
      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1.25x')),
        findsOneWidget,
      );
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_speed_button');
    });
  });

  group('Reload preservation, reset on new video, and live stream hiding', () {
    testWidgets('preserves speed across quality switch and keeps playing if reapply throws', (tester) async {
      final backend = _SpeedPlayerBackend();
      addTearDown(backend.dispose);
      final proxy = _SpeedProxyClient(_sampleResolved());

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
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
      // Switch to the other available quality so _selectQuality actually reloads the stream
      final currently1080 = find
          .descendant(
            of: find.byKey(const Key('player_quality_button')),
            matching: find.text('1080p'),
          )
          .evaluate()
          .isNotEmpty;
      final targetQuality = currently1080 ? '720p' : '1080p';
      await tester.tap(find.byKey(const Key('player_quality_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(targetQuality).last);
      await tester.pumpAndSettle();

      final openIdx = backend.ops.indexWhere((o) => o.startsWith('open:'));
      final speedIdx = backend.ops.indexOf('prop:speed=1.5');
      expect(openIdx, greaterThanOrEqualTo(0));
      expect(speedIdx, greaterThan(openIdx));
      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1.5x')),
        findsOneWidget,
      );

      // Reapply error during reload must NOT abort playback to error overlay
      backend.throwOnNextSpeed = true;
      await tester.tap(find.byKey(const Key('player_quality_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(currently1080 ? '1080p' : '720p').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('player_speed_button')), findsOneWidget);
      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1x')),
        findsOneWidget,
      );
    });

    testWidgets('hides speed button on live streams', (tester) async {
      final liveBackend = _SpeedPlayerBackend();
      addTearDown(liveBackend.dispose);
      final liveProxy = _SpeedProxyClient(_sampleResolved(isLive: true));
      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            key: const ValueKey('live'),
            video: _sampleVideo(id: 'live1', title: 'Live Stream'),
            proxyClient: liveProxy,
            isTv: false,
            playerBackend: liveBackend,
            mediaServiceBridge: _NoopMediaBridge(),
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

      final prevFactory = PlayerScreen.debugBackendFactory;
      final backends = <_SpeedPlayerBackend>[];
      PlayerScreen.debugBackendFactory = () {
        final b = _SpeedPlayerBackend();
        backends.add(b);
        return b;
      };
      addTearDown(() {
        PlayerScreen.debugBackendFactory = prevFactory;
        for (final b in backends) {
          unawaited(b.dispose());
        }
      });

      final relatedVideo = _sampleVideo(id: 'vid2', title: 'Next Video');
      final proxy = _SpeedProxyClient(_sampleResolved(), related: [relatedVideo]);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: _sampleVideo(),
            proxyClient: proxy,
            isTv: false,
            mediaServiceBridge: _NoopMediaBridge(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('player_speed_button')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1.5x')),
        findsOneWidget,
      );

      await tester.ensureVisible(find.text('Next Video'));
      await tester.tap(find.text('Next Video'));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: find.byKey(const Key('player_speed_button')), matching: find.text('1x')),
        findsOneWidget,
      );
    });
  });
}
