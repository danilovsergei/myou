import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_kit/media_kit.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/android_playback_pipeline.dart';
import 'package:myou_client/player/player_backend.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/media_service_bridge.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SimpleProxyClient extends ProxyClient {
  final ResolvedStreamData resolved;

  _SimpleProxyClient(this.resolved)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async => true;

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

class _FakeDiagnosticsPlayerBackend
    implements PlayerBackend, FirstFrameAwarePlayerBackend, DiagnosticsAwarePlayerBackend {
  final _playingCtrl = StreamController<bool>.broadcast();
  final _posCtrl = StreamController<Duration>.broadcast();
  final _durCtrl = StreamController<Duration>.broadcast();
  final _bufCtrl = StreamController<bool>.broadcast();
  final _errCtrl = StreamController<String>.broadcast();
  final _firstFrameCtrl = StreamController<bool>.broadcast();
  final _aspectRatioCtrl = StreamController<double>.broadcast();
  final _mpvLogCtrl = StreamController<({String prefix, String text})>.broadcast();

  final List<String> props = [];
  final List<String> hwdecCalls = [];
  final Map<String, String?> propValues = {};
  int openCalls = 0;
  int? mockVideoHeight;

  void Function(int wid)? onSurfaceCreatedCb;
  void Function(int width, int height)? onSurfaceChangedCb;
  FutureOr<void> Function()? onSurfaceDestroyedCb;

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 120);

  void emitFirstFrame(bool ready) => _firstFrameCtrl.add(ready);
  void emitAspectRatio(double ratio) => _aspectRatioCtrl.add(ratio);
  void emitLog(String prefix, String text) => _mpvLogCtrl.add((prefix: prefix, text: text));
  void emitError(String err) => _errCtrl.add(err);

  void emitPosition(Duration pos) {
    _position = pos;
    _posCtrl.add(pos);
  }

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
  Stream<bool> get firstFrameStream => _firstFrameCtrl.stream;
  @override
  Stream<double> get aspectRatioStream => _aspectRatioCtrl.stream;
  @override
  Stream<({String prefix, String text})> get mpvLogStream => _mpvLogCtrl.stream;
  @override
  int? get videoHeight => mockVideoHeight;

  @override
  Future<String?> getProperty(String key) async => propValues[key];

  @override
  void setAndroidHwdec(String hwdec) {
    hwdecCalls.add(hwdec);
  }

  @override
  Future<void> setProperty(String key, String value) async {
    props.add('$key=$value');
  }

  @override
  Future<void> open(String url, {Duration? start}) async {
    openCalls++;
    _firstFrameCtrl.add(false);
    _durCtrl.add(_duration);
    _posCtrl.add(start ?? _position);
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
  }) {
    onSurfaceCreatedCb = onSurfaceCreated;
    onSurfaceChangedCb = onSurfaceChanged;
    onSurfaceDestroyedCb = onSurfaceDestroyed;
    return const SizedBox.expand(key: Key('diag_test_surface'));
  }

  @override
  Future<void> dispose() async {
    await _playingCtrl.close();
    await _posCtrl.close();
    await _durCtrl.close();
    await _bufCtrl.close();
    await _errCtrl.close();
    await _firstFrameCtrl.close();
    await _aspectRatioCtrl.close();
    await _mpvLogCtrl.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const video = RecommendedVideo(
    id: 'vid_zc',
    title: 'Zero Copy Test Video',
    channel: 'Test Channel',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_zc',
    isLive: false,
    durationSeconds: 120,
    videoStreams: [
      VideoStreamOption(
        height: 1080,
        formatId: '137',
        url: 'http://proxy/stream/vid_zc?itag=137',
      ),
    ],
    audioUrl: 'http://proxy/stream/vid_zc?itag=140',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AndroidPlaybackPipeline & helpers', () {
    test('defines directSurface and gpuCopy properties', () {
      expect(AndroidPlaybackPipeline.directSurface.vo, 'mediacodec_embed');
      expect(AndroidPlaybackPipeline.directSurface.hwdec, 'mediacodec');
      expect(AndroidPlaybackPipeline.directSurface.supportsAutomaticFallback, isTrue);

      expect(AndroidPlaybackPipeline.gpuCopy.vo, 'gpu');
      expect(AndroidPlaybackPipeline.gpuCopy.hwdec, 'mediacodec-copy');
      expect(AndroidPlaybackPipeline.gpuCopy.supportsAutomaticFallback, isFalse);
    });

    test('isDirectSurfaceFailureLog detects VO, chain, and SW fallback failures', () {
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vo',
          'Error opening/initializing the selected video_out (--vo) device.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'cplayer',
          'Could not initialize video chain.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'vd',
          'Using software decoding.',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog(
          'VO/MEDIACODEC_EMBED',
          'Surface ERROR during reconfig',
        ),
        isTrue,
      );
      expect(
        AndroidPlaybackPipeline.isDirectSurfaceFailureLog('cplayer', 'Playing normally'),
        isFalse,
      );
      expect(AndroidPlaybackPipeline.isDirectSurfaceFailureLog('   ', '   '), isFalse);
    });

    test('formatDiagnosticsBadge formats live values and defaults cleanly', () {
      final live = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        hwdecCurrent: 'mediacodec',
        currentVo: 'mediacodec_embed',
        videoCodec: 'vp9 (Profile 0)',
        droppedFrames: 3,
      );
      expect(live.codecLabel, 'VP9');
      expect(live.decoderLabel, 'HW: mediacodec');
      expect(live.voLabel, 'vo: mediacodec_embed');
      expect(live.dropsLabel, '3 drops');

      final sw = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.gpuCopy,
        hwdecCurrent: 'no',
        currentVo: 'gpu',
        videoCodec: 'av01',
        droppedFrames: -2,
      );
      expect(sw.codecLabel, 'AV1');
      expect(sw.decoderLabel, 'SW');
      expect(sw.voLabel, 'vo: gpu');
      expect(sw.dropsLabel, '0 drops');

      final fallbackAndroid = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        isAndroid: true,
      );
      expect(fallbackAndroid.codecLabel, '--');
      expect(fallbackAndroid.decoderLabel, 'HW: mediacodec');
      expect(fallbackAndroid.voLabel, 'vo: mediacodec_embed');

      final fallbackDesktop = AndroidPlaybackPipeline.formatDiagnosticsBadge(
        configuredPipeline: AndroidPlaybackPipeline.directSurface,
        isAndroid: false,
      );
      expect(fallbackDesktop.decoderLabel, 'HW: auto');
      expect(fallbackDesktop.voLabel, 'vo: gpu');
    });

    test('computeVideoAspectRatio handles aspect, display size, rotation, clamping, and fallback', () {
      expect(computeVideoAspectRatio(aspect: 2.39, width: 1920, height: 1080), closeTo(2.39, 0.001));
      expect(computeVideoAspectRatio(displayWidth: 1440, displayHeight: 1080), closeTo(4 / 3, 0.001));
      expect(computeVideoAspectRatio(width: 1920, height: 1080, rotate: 90), closeTo(9 / 16, 0.001));
      expect(computeVideoAspectRatio(width: 1920, height: 1080, rotate: -90), closeTo(9 / 16, 0.001));
      expect(computeVideoAspectRatio(width: 1920, height: 1080, rotate: 180), closeTo(16 / 9, 0.001));
      expect(computeVideoAspectRatio(aspect: 10.0), 4.0);
      expect(computeVideoAspectRatio(aspect: 0.1), 0.25);
      expect(computeVideoAspectRatio(width: 0, height: 0), closeTo(16 / 9, 0.001));
      expect(computeVideoAspectRatio(aspect: double.nan), closeTo(16 / 9, 0.001));
    });
  });

  group('MediaKitPlayerBackend.shouldResetFirstFrameNotification', () {
    test('resets on mediacodec_embed and gpu but not null', () {
      expect(
        MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'mediacodec_embed'),
        isTrue,
      );
      expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'gpu'), isTrue);
      expect(MediaKitPlayerBackend.shouldResetFirstFrameNotification('vo', 'null'), isFalse);
      expect(
        MediaKitPlayerBackend.shouldResetFirstFrameNotification(
          'vo',
          'mediacodec_embed',
          configuringOpen: true,
        ),
        isFalse,
      );
    });
  });

  group('PlayerLifecycleCoordinator with pipelineProvider', () {
    test('attaches directSurface, fast re-attaches on quick resume, and re-enables vid after long pause', () async {
      final ops = <String>[];
      var pipeline = AndroidPlaybackPipeline.directSurface;
      final coord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => true,
        allowBackgroundAudio: true,
        pipelineProvider: () => pipeline,
        setProperty: (k, v) async => ops.add('$k=$v'),
        pausePlayer: () async => ops.add('pause'),
        onSetScreenWakelock: (_) {},
        backgroundVideoDisableDelay: const Duration(milliseconds: 20),
      );

      await coord.onSurfaceCreated(101);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=101',
        'hwdec=mediacodec',
        'hwdec-codecs=all',
        'vo=mediacodec_embed',
        'vid=auto',
      ]);
      ops.clear();

      // directSurface disables video immediately on background (vid=no, vo=null, wid=0)
      // to avoid CPU software decode stalls; resume re-enables vid=auto before vo=mediacodec_embed.
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      expect(ops, [
        'vid=no',
        'vo=null',
        'wid=0',
      ]);
      ops.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(102);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=102',
        'vid=auto',
        'vo=mediacodec_embed',
      ]);
      ops.clear();

      // Live pipeline switch disconnects previous VO before attaching gpu/mediacodec-copy
      pipeline = AndroidPlaybackPipeline.gpuCopy;
      await coord.reapplyPipeline();
      expect(ops, [
        'vo=null',
        'android-surface-size=1920x1080',
        'wid=102',
        'hwdec=mediacodec-copy',
        'hwdec-codecs=all',
        'vo=gpu',
        'vid=auto',
      ]);
      ops.clear();

      // gpuCopy still uses the 60s warm-video grace timer on quick resume.
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      expect(ops, ['vo=null', 'wid=0']);
      ops.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(103);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=103',
        'vo=gpu',
      ]);
      ops.clear();

      // Long background grace timer on gpuCopy -> vid=no -> resume re-enables vid=auto before vo=gpu
      await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await coord.onSurfaceDestroyed();
      await Future<void>.delayed(const Duration(milliseconds: 45));
      expect(ops, ['vo=null', 'wid=0', 'vid=no']);
      ops.clear();

      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(104);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=104',
        'vid=auto',
        'vo=gpu',
      ]);
      coord.dispose();
    });

    test('aborts re-attach when backgrounded, destroyed, or disposed while awaiting vo=null', () async {
      final ops = <String>[];
      var voNullStarted = Completer<void>();
      var voNullGate = Completer<void>();
      var gateVoNull = false;
      var pipeline = AndroidPlaybackPipeline.directSurface;

      final coord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: true,
        pipelineProvider: () => pipeline,
        setProperty: (k, v) async {
          ops.add('$k=$v');
          if (gateVoNull && k == 'vo' && v == 'null') {
            gateVoNull = false;
            voNullStarted.complete();
            await voNullGate.future;
          }
        },
        pausePlayer: () async => ops.add('pause'),
        onSetScreenWakelock: (_) {},
      );

      // Background while vo=null is in flight -> still detaches wid=0 cleanly
      await coord.onSurfaceCreated(201);
      ops.clear();
      gateVoNull = true;
      pipeline = AndroidPlaybackPipeline.gpuCopy;
      final r1 = coord.reapplyPipeline();
      await voNullStarted.future;
      final p1 = coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      voNullGate.complete();
      await Future.wait([r1, p1]);
      expect(ops, ['vo=null', 'wid=0']);

      // Surface destroyed while vo=null is in flight -> must NOT reattach destroyed wid, clears wid=0
      voNullStarted = Completer<void>();
      voNullGate = Completer<void>();
      pipeline = AndroidPlaybackPipeline.directSurface;
      await coord.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await coord.onSurfaceCreated(202);
      ops.clear();
      gateVoNull = true;
      pipeline = AndroidPlaybackPipeline.gpuCopy;
      final r2 = coord.reapplyPipeline();
      await voNullStarted.future;
      final d2 = coord.onSurfaceDestroyed();
      voNullGate.complete();
      await Future.wait([r2, d2]);
      expect(ops, ['vo=null', 'wid=0']);

      // Dispose while vo=null is in flight -> must NOT reattach after dispose
      voNullStarted = Completer<void>();
      voNullGate = Completer<void>();
      pipeline = AndroidPlaybackPipeline.directSurface;
      await coord.onSurfaceCreated(203);
      ops.clear();
      gateVoNull = true;
      pipeline = AndroidPlaybackPipeline.gpuCopy;
      final r3 = coord.reapplyPipeline();
      await voNullStarted.future;
      coord.dispose();
      voNullGate.complete();
      await r3;
      expect(ops, ['vo=null']);
    });

    test('TV mode with pipelineProvider sends vid=no and wid=0 on interrupted switch destroy', () async {
      final ops = <String>[];
      final voNullStarted = Completer<void>();
      final voNullGate = Completer<void>();
      var gateVoNull = false;
      var pipeline = AndroidPlaybackPipeline.directSurface;

      final coord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        pipelineProvider: () => pipeline,
        setProperty: (k, v) async {
          ops.add('$k=$v');
          if (gateVoNull && k == 'vo' && v == 'null') {
            gateVoNull = false;
            voNullStarted.complete();
            await voNullGate.future;
          }
        },
        pausePlayer: () async => ops.add('pause'),
        onSetScreenWakelock: (_) {},
      );

      await coord.onSurfaceCreated(301);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=301',
        'hwdec=mediacodec',
        'hwdec-codecs=all',
        'vo=mediacodec_embed',
        'vid=auto',
      ]);
      ops.clear();

      gateVoNull = true;
      pipeline = AndroidPlaybackPipeline.gpuCopy;
      final r = coord.reapplyPipeline();
      await voNullStarted.future;
      final d = coord.onSurfaceDestroyed();
      voNullGate.complete();
      await Future.wait([r, d]);
      expect(ops, ['vo=null', 'vid=no', 'wid=0']);
      coord.dispose();
    });
  });

  group('AppSettingsService & SettingsScreen showPlayerDiagnostics', () {
    test('defaults to false, persists, reloads, and notifies listeners', () async {
      final service = AppSettingsService();
      expect(service.showPlayerDiagnostics, isFalse);

      var notified = 0;
      service.addListener(() => notified++);

      await service.setShowPlayerDiagnostics(true);
      expect(service.showPlayerDiagnostics, isTrue);
      expect(notified, 1);

      final reloaded = AppSettingsService();
      await reloaded.load();
      expect(reloaded.showPlayerDiagnostics, isTrue);

      await service.setShowPlayerDiagnostics(false);
      expect(service.showPlayerDiagnostics, isFalse);
      expect(notified, 2);

      final reloadedFalse = AppSettingsService(initialShowPlayerDiagnostics: true);
      await reloadedFalse.load();
      expect(reloadedFalse.showPlayerDiagnostics, isFalse);
    });

    testWidgets('SettingsScreen toggles on-screen diagnostics on phone and TV', (tester) async {
      for (final isTv in [false, true]) {
        final settings = AppSettingsService();
        final proxy = _SimpleProxyClient(resolved);
        await tester.pumpWidget(
          MaterialApp(
            home: SettingsScreen(
              proxyClient: proxy,
              settingsService: settings,
              isTv: isTv,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final toggle = find.byKey(const Key('settings_show_diagnostics_toggle'));
        await tester.scrollUntilVisible(
          toggle,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(settings.showPlayerDiagnostics, isFalse);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(settings.showPlayerDiagnostics, isTrue);
      }
    });
  });

  group('PlayerScreen zero-copy integration', () {
    testWidgets('attaches directSurface, updates aspect ratio, and falls back to gpu/mediacodec-copy once on failure log',
        (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend()
        ..mockVideoHeight = 1080
        ..propValues.addAll({
          'hwdec-current': 'mediacodec',
          'current-vo': 'mediacodec_embed',
          'video-codec': 'vp9',
          'vo-drop-frame-count': '0',
        });
      final settings = AppSettingsService(initialShowPlayerDiagnostics: false);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            settingsService: settings,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(501);
      await tester.pump();

      expect(backend.hwdecCalls.first, 'mediacodec');
      expect(backend.props, contains('hwdec=mediacodec'));
      expect(backend.props, contains('vo=mediacodec_embed'));
      expect(backend.openCalls, 1);

      // Dynamic aspect ratio updates
      backend.emitAspectRatio(4 / 3);
      await tester.pump();
      final ratioWidget = tester.widget<AspectRatio>(
        find.byKey(const Key('android_video_aspect_ratio')),
      );
      expect(ratioWidget.aspectRatio, closeTo(4 / 3, 0.001));

      // Trigger direct-surface failure while still awaiting first frame -> auto fallback + reopen
      backend.props.clear();
      backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.hwdecCalls.last, 'mediacodec-copy');
      expect(backend.props, contains('vo=null'));
      expect(backend.props, contains('hwdec=mediacodec-copy'));
      expect(backend.props, contains('vo=gpu'));
      expect(backend.openCalls, 2);

      // Subsequent failure log does NOT trigger a second fallback or reopen
      backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed again');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(backend.openCalls, 2);
    });

    testWidgets('diagnostics pill is hidden when setting is off and shown live without overflow at 360x800 when on',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend()
        ..mockVideoHeight = 1080
        ..propValues.addAll({
          'hwdec-current': 'mediacodec',
          'current-vo': 'mediacodec_embed',
          'video-codec': 'vp9 (Profile 0)',
          'vo-drop-frame-count': '2',
        });
      final settings = AppSettingsService(initialShowPlayerDiagnostics: false);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            settingsService: settings,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(601);
      await tester.pump();
      backend.emitFirstFrame(true);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('player_diagnostics_pill')), findsNothing);

      await settings.setShowPlayerDiagnostics(true);
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('player_diagnostics_pill')), findsOneWidget);
      expect(find.textContaining('1080p'), findsOneWidget);
      expect(find.textContaining('VP9'), findsOneWidget);
      expect(find.textContaining('HW: mediacodec'), findsOneWidget);
      expect(find.textContaining('vo: mediacodec_embed'), findsOneWidget);
      expect(find.textContaining('2 drops'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('mid-playback fallback switches pipeline without reopening stream', (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend()
        ..mockVideoHeight = 0
        ..propValues.addAll({
          'hwdec-current': 'mediacodec',
          'current-vo': 'mediacodec_embed',
          'video-codec': 'h264',
          'vo-drop-frame-count': '0',
        });
      final settings = AppSettingsService(initialShowPlayerDiagnostics: true);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            settingsService: settings,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(701);
      await tester.pump();
      backend.emitFirstFrame(true);
      await tester.pumpAndSettle();

      // videoHeight == 0 falls back to selected stream height (1080p), not 0p
      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('0p'), findsNothing);
      expect(backend.openCalls, 1);

      backend.props.clear();
      backend.propValues['hwdec-current'] = 'mediacodec-copy';
      backend.propValues['current-vo'] = 'gpu';
      backend.emitLog('vo/mediacodec_embed', 'Surface failed mid-playback');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 1);
      expect(backend.hwdecCalls.last, 'mediacodec-copy');
      expect(backend.props, contains('vo=null'));
      expect(backend.props, contains('hwdec=mediacodec-copy'));
      expect(backend.props, contains('vo=gpu'));
      expect(find.textContaining('vo: gpu'), findsOneWidget);
      expect(find.textContaining('HW: mediacodec-copy'), findsOneWidget);
    });

    testWidgets('non-Android PlayerScreen suppresses setAndroidHwdec and fallback', (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: false,
          ),
        ),
      );
      await tester.pump();

      expect(backend.hwdecCalls, isEmpty);
      backend.emitLog('vo/mediacodec_embed', 'Error opening surface failed');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.hwdecCalls, isEmpty);
      expect(backend.openCalls, 1);
    });

    testWidgets('fallback reopen aborts if player exits while awaiting reapplyPipeline', (tester) async {
      final voNullStarted = Completer<void>();
      final voNullGate = Completer<void>();
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend();
      var gateVoNull = false;

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: false,
            playerBackend: _GatedPropBackend(
              backend,
              onSetProperty: (k, v) async {
                if (gateVoNull && k == 'vo' && v == 'null') {
                  gateVoNull = false;
                  voNullStarted.complete();
                  await voNullGate.future;
                }
              },
            ),
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(801);
      await tester.pump();
      expect(backend.openCalls, 1);

      gateVoNull = true;
      backend.emitLog('vo/mediacodec_embed', 'Surface error during load');
      await voNullStarted.future;

      // User exits while vo=null is in flight -> fallback must NOT reopen
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pump();
      voNullGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 1);
    });

    test('PlayerLifecycleCoordinator.waitForSurfaceAttached waits for surface creation and exits cleanly on dispose/background/timeout', () async {
      final ops = <String>[];
      final coord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        pipelineProvider: () => AndroidPlaybackPipeline.directSurface,
        setProperty: (k, v) async => ops.add('$k=$v'),
        pausePlayer: () async => ops.add('pause'),
        onSetScreenWakelock: (_) {},
      );

      var completed = false;
      final waitFuture = coord
          .waitForSurfaceAttached(timeout: const Duration(seconds: 2))
          .then((_) => completed = true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(completed, isFalse);
      expect(ops, isEmpty);

      await coord.onSurfaceCreated(901);
      await waitFuture;
      expect(completed, isTrue);
      expect(ops, [
        'android-surface-size=1920x1080',
        'wid=901',
        'hwdec=mediacodec',
        'hwdec-codecs=all',
        'vo=mediacodec_embed',
        'vid=auto',
      ]);

      // Already attached returns immediately
      await coord.waitForSurfaceAttached(timeout: const Duration(milliseconds: 20));
      expect(ops, hasLength(6));
      coord.dispose();

      // Timeout returns without throwing when surface never arrives
      final timeoutCoord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        setProperty: (k, v) async {},
        pausePlayer: () async {},
        onSetScreenWakelock: (_) {},
      );
      await timeoutCoord.waitForSurfaceAttached(timeout: const Duration(milliseconds: 20));
      timeoutCoord.dispose();

      // Backgrounding unblocks waiter immediately
      final bgCoord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        setProperty: (k, v) async {},
        pausePlayer: () async {},
        onSetScreenWakelock: (_) {},
      );
      final bgWait = bgCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await bgCoord.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await bgWait.timeout(const Duration(milliseconds: 200));
      bgCoord.dispose();

      // In-flight detachForExit unblocks waiter immediately
      final exitCoord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        setProperty: (k, v) async {},
        pausePlayer: () async {},
        onSetScreenWakelock: (_) {},
      );
      final exitWait = exitCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await exitCoord.detachForExit();
      await exitWait.timeout(const Duration(milliseconds: 200));
      exitCoord.dispose();

      // In-flight dispose unblocks waiter immediately
      final disposeCoord = PlayerLifecycleCoordinator(
        isAndroidProvider: () => true,
        isPlayingProvider: () => false,
        allowBackgroundAudio: false,
        setProperty: (k, v) async {},
        pausePlayer: () async {},
        onSetScreenWakelock: (_) {},
      );
      final disposeWait = disposeCoord.waitForSurfaceAttached(timeout: const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      disposeCoord.dispose();
      await disposeWait.timeout(const Duration(milliseconds: 200));
    });

    test('MediaKitPlayerBackend.waitForLoadedVideoTrack handles ready, auto/no, error, abort, stream close, and timeout', () async {
      // Immediate real video track in initialTracks
      final immediate = await MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: Tracks(video: [VideoTrack('1', null, null)]),
        tracksStream: const Stream.empty(),
        errorStream: const Stream.empty(),
        abortSignal: Completer<void>().future,
      );
      expect(immediate, VideoTrackWaitResult.ready);

      // Ignores auto/no and completes ready when real track arrives
      final tracksCtrl = StreamController<Tracks>.broadcast();
      final errCtrl = StreamController<String>.broadcast();
      addTearDown(tracksCtrl.close);
      addTearDown(errCtrl.close);
      final waitReady = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: Tracks(video: [VideoTrack.auto(), VideoTrack.no()]),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      tracksCtrl.add(Tracks(video: [VideoTrack.auto(), VideoTrack.no()]));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      tracksCtrl.add(Tracks(video: [VideoTrack.auto(), VideoTrack.no(), VideoTrack('1', null, null)]));
      expect(await waitReady, VideoTrackWaitResult.ready);

      // Error wakes immediately with VideoTrackWaitResult.error
      final waitErr = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      errCtrl.add('Failed to open stream');
      expect(await waitErr, VideoTrackWaitResult.error);

      // Abort signal cancels immediately without waiting for timeout
      final abortCtrl = Completer<void>();
      final waitAbort = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: abortCtrl.future,
        timeout: const Duration(seconds: 5),
      );
      abortCtrl.complete();
      expect(await waitAbort.timeout(const Duration(milliseconds: 200)), VideoTrackWaitResult.aborted);

      // Stream close returns aborted
      final closingTracks = StreamController<Tracks>();
      final waitDone = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: closingTracks.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      await closingTracks.close();
      expect(await waitDone, VideoTrackWaitResult.aborted);

      // Timeout returns VideoTrackWaitResult.timedOut
      final waitTimeout = await MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
        timeout: const Duration(milliseconds: 20),
      );
      expect(waitTimeout, VideoTrackWaitResult.timedOut);
    });

    testWidgets('cached resolve waits for Android surface attach before calling backend.open()',
        (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      // resolveVideo finished immediately, but surface hasn't been created yet -> open() must wait!
      expect(backend.openCalls, 0);

      backend.onSurfaceCreatedCb?.call(901);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(backend.props, contains('vo=mediacodec_embed'));
      expect(backend.props, contains('vid=auto'));
      expect(backend.openCalls, 1);
    });

    testWidgets('recovers via auto-retry when cplayer logs No video or audio streams selected.',
        (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
            errorRetryDelay: const Duration(milliseconds: 20),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(902);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.openCalls, 1);

      backend.emitLog('cplayer', 'No video or audio streams selected.');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 2);
    });

    testWidgets('recovers via auto-retry when cplayer logs no audio or video data played',
        (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final backend = _FakeDiagnosticsPlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
            errorRetryDelay: const Duration(milliseconds: 20),
          ),
        ),
      );
      await tester.pump();
      backend.onSurfaceCreatedCb?.call(903);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(backend.openCalls, 1);

      backend.emitLog('cplayer', 'finished playback, no audio or video data played (reason 4)');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(backend.openCalls, 2);
    });

    test('computeVideoAspectRatio rotates aspect and display size for 90 and 270 degrees', () {
      expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 90), closeTo(9 / 16, 0.001));
      expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 270), closeTo(9 / 16, 0.001));
      expect(computeVideoAspectRatio(aspect: 16 / 9, rotate: 180), closeTo(16 / 9, 0.001));
      expect(
        computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: 90),
        closeTo(9 / 16, 0.001),
      );
      expect(
        computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: -90),
        closeTo(9 / 16, 0.001),
      );
      expect(
        computeVideoAspectRatio(displayWidth: 1920, displayHeight: 1080, rotate: 180),
        closeTo(16 / 9, 0.001),
      );
    });

    test('MediaKitPlayerBackend.computeAspectRatioFromVideoParams avoids double-swapping state dimensions', () {
      // Raw mpv videoParams with rotate=90 are swapped once
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(dw: 1920, dh: 1080, rotate: 90),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(aspect: 16 / 9, rotate: 270),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
      // Fallback to already-rotated stateWidth/stateHeight must NOT apply vp.rotate again
      expect(
        MediaKitPlayerBackend.computeAspectRatioFromVideoParams(
          const VideoParams(rotate: 90),
          stateWidth: 1080,
          stateHeight: 1920,
        ),
        closeTo(9 / 16, 0.001),
      );
    });

    test('MediaKitPlayerBackend.waitForLoadedVideoTrack ignores non-fatal errorStream messages', () async {
      final tracksCtrl = StreamController<Tracks>.broadcast();
      final errCtrl = StreamController<String>.broadcast();
      addTearDown(tracksCtrl.close);
      addTearDown(errCtrl.close);

      final wait = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );

      errCtrl.add('Invalid NAL unit size, decoding error');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      tracksCtrl.add(Tracks(video: [VideoTrack('1', null, null)]));
      expect(await wait, VideoTrackWaitResult.ready);

      // Fatal open errors still abort immediately
      final fatalWait = MediaKitPlayerBackend.waitForLoadedVideoTrack(
        initialTracks: const Tracks(),
        tracksStream: tracksCtrl.stream,
        errorStream: errCtrl.stream,
        abortSignal: Completer<void>().future,
      );
      errCtrl.add('HTTP error 403 Forbidden');
      expect(await fatalWait, VideoTrackWaitResult.error);
    });

    testWidgets('fatal cplayer error during fallback reapplyPipeline does not abort fallback reopen',
        (tester) async {
      final proxy = _SimpleProxyClient(resolved);
      final inner = _FakeDiagnosticsPlayerBackend();
      final voNullGate = Completer<void>();
      var gateHit = false;
      final backend = _GatedPropBackend(
        inner,
        onSetProperty: (key, value) async {
          if (key == 'vo' && value == 'null' && !gateHit) {
            gateHit = true;
            await voNullGate.future;
          }
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
            errorRetryDelay: const Duration(milliseconds: 10),
          ),
        ),
      );
      await tester.pump();
      inner.onSurfaceCreatedCb?.call(902);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(inner.openCalls, 1);

      // Exhaust the single auto-retry first so a racing fatal error would normally show error overlay
      inner.emitLog('cplayer', 'Failed to open http://proxy/stream/vid_zc');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(inner.openCalls, 2);

      // Trigger direct-surface fallback and hold reapplyPipeline() at vo=null
      inner.emitLog('vo/mediacodec_embed', 'Surface ERROR during reconfig');
      await tester.pump();
      expect(gateHit, isTrue);

      // Fatal error arrives while vo=null is still in flight
      inner.emitLog('cplayer', 'No video or audio streams selected.');
      await tester.pump();

      // Release vo=null gate; fallback must still reopen on gpu/mediacodec-copy with no error overlay
      voNullGate.complete();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(inner.openCalls, 3);
      expect(inner.hwdecCalls, contains('mediacodec-copy'));
      expect(find.text('No video or audio streams selected.'), findsNothing);
    });

    testWidgets('diagnostics pill shows -- for missing codec and omits resolution when height is unknown',
        (tester) async {
      final settings = AppSettingsService();
      await settings.load();
      await settings.setShowPlayerDiagnostics(true);

      final resolveCompleter = Completer<ResolvedStreamData>();
      final proxy = _DelayedProxyClient(resolveCompleter.future);
      final backend = _FakeDiagnosticsPlayerBackend();

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerScreen(
            video: video,
            proxyClient: proxy,
            isTv: true,
            settingsService: settings,
            playerBackend: backend,
            mediaServiceBridge: _NoopMediaBridge(),
            isAndroidOverride: true,
          ),
        ),
      );
      await tester.pump();

      expect(find.byKey(const Key('player_diagnostics_pill')), findsOneWidget);
      expect(find.text('--'), findsOneWidget);
      expect(find.text('1080p'), findsNothing);
      expect(find.text('H264'), findsNothing);

      resolveCompleter.complete(resolved);
      await tester.pump();
    });
  });
}

class _DelayedProxyClient extends ProxyClient {
  final Future<ResolvedStreamData> future;

  _DelayedProxyClient(this.future)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<bool> checkHealth({Duration timeout = const Duration(seconds: 3)}) async => true;

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) => future;
}

class _GatedPropBackend
    implements PlayerBackend, FirstFrameAwarePlayerBackend, DiagnosticsAwarePlayerBackend {
  final _FakeDiagnosticsPlayerBackend inner;
  final Future<void> Function(String key, String value) onSetProperty;

  _GatedPropBackend(this.inner, {required this.onSetProperty});

  @override
  Future<void> setProperty(String key, String value) async {
    await inner.setProperty(key, value);
    await onSetProperty(key, value);
  }

  @override
  bool get isPlaying => inner.isPlaying;
  @override
  Duration get position => inner.position;
  @override
  Duration get duration => inner.duration;
  @override
  Stream<bool> get playingStream => inner.playingStream;
  @override
  Stream<Duration> get positionStream => inner.positionStream;
  @override
  Stream<Duration> get durationStream => inner.durationStream;
  @override
  Stream<bool> get bufferingStream => inner.bufferingStream;
  @override
  Stream<String> get errorStream => inner.errorStream;
  @override
  Stream<bool> get firstFrameStream => inner.firstFrameStream;
  @override
  Stream<double> get aspectRatioStream => inner.aspectRatioStream;
  @override
  Stream<({String prefix, String text})> get mpvLogStream => inner.mpvLogStream;
  @override
  int? get videoHeight => inner.videoHeight;
  @override
  Future<String?> getProperty(String key) => inner.getProperty(key);
  @override
  void setAndroidHwdec(String hwdec) => inner.setAndroidHwdec(hwdec);
  @override
  Future<void> open(String url, {Duration? start}) => inner.open(url, start: start);
  @override
  Future<void> setExternalAudio(String audioUrl) => inner.setExternalAudio(audioUrl);
  @override
  Future<void> play() => inner.play();
  @override
  Future<void> pause() => inner.pause();
  @override
  Future<void> playOrPause() => inner.playOrPause();
  @override
  Future<void> seek(Duration position) => inner.seek(position);
  @override
  Future<void> stop() => inner.stop();
  @override
  Widget buildVideoView({
    required void Function(int wid) onSurfaceCreated,
    required void Function(int width, int height) onSurfaceChanged,
    required FutureOr<void> Function() onSurfaceDestroyed,
  }) =>
      inner.buildVideoView(
        onSurfaceCreated: onSurfaceCreated,
        onSurfaceChanged: onSurfaceChanged,
        onSurfaceDestroyed: onSurfaceDestroyed,
      );
  @override
  Future<void> dispose() => inner.dispose();
}
