import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
import 'package:shared_preferences/shared_preferences.dart';

class _TrackingClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) handler;
  bool closed = false;

  _TrackingClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final resp = await handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.value(resp.bodyBytes),
      resp.statusCode,
      headers: resp.headers,
      request: request,
    );
  }

  @override
  void close() {
    closed = true;
    super.close();
  }
}

class _ControllableProxyClient extends ProxyClient {
  ResolvedStreamData? resolved;
  Completer<ResolvedStreamData>? pendingResolve;

  _ControllableProxyClient()
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    if (pendingResolve != null) {
      return pendingResolve!.future;
    }
    return resolved!;
  }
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

class _FakePlayerBackend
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
  final List<Duration> seeks = [];
  int openCalls = 0;

  void Function(int wid)? onSurfaceCreatedCb;
  void Function(int width, int height)? onSurfaceChangedCb;
  FutureOr<void> Function()? onSurfaceDestroyedCb;

  bool _playing = false;
  Duration _position = Duration.zero;
  final Duration _duration = const Duration(seconds: 240);

  void emitFirstFrame(bool ready) => _firstFrameCtrl.add(ready);
  void emitLog(String prefix, String text) => _mpvLogCtrl.add((prefix: prefix, text: text));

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
  int? get videoHeight => 720;

  @override
  Future<String?> getProperty(String key) async => null;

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
    _posCtrl.add(start ?? Duration.zero);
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
    seeks.add(position);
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
    return const SizedBox.expand(key: Key('stall_test_surface'));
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

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const video = RecommendedVideo(
    id: 'vid_stall',
    title: 'Stall Test Video',
    channel: 'Test Channel',
    thumbnailUrl: '',
    durationSeconds: 240,
    durationText: '4:00',
  );

  const resolved = ResolvedStreamData(
    youtubeId: 'vid_stall',
    isLive: false,
    durationSeconds: 240,
    videoStreams: [
      VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/vid_stall?itag=136'),
    ],
    audioUrl: 'http://proxy/stream/vid_stall?itag=140',
  );

  test('MediaKitPlayerBackend.buildMpvDefaultProperties sets network-timeout=12 alongside stream-lavf-o', () {
    final androidProps = MediaKitPlayerBackend.buildMpvDefaultProperties(
      isAndroid: true,
      androidHwdec: 'mediacodec',
    );
    expect(androidProps, contains(('network-timeout', '12')));
    expect(androidProps, contains(('stream-lavf-o', 'reconnect=1,reconnect_delay_max=5')));
    expect(androidProps, contains(('hwdec', 'mediacodec')));

    final desktopProps = MediaKitPlayerBackend.buildMpvDefaultProperties(
      isAndroid: false,
      androidHwdec: 'mediacodec',
    );
    expect(desktopProps, contains(('network-timeout', '12')));
    expect(desktopProps.any((e) => e.$1 == 'hwdec'), isFalse);
  });

  test('ProxyClient survives 2 consecutive transport failures and succeeds on attempt 3 with backoff', () async {
    final clients = <_TrackingClient>[];
    final attemptTimestamps = <DateTime>[];

    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      retryDelay: const Duration(milliseconds: 25),
      httpClientFactory: () {
        final idx = clients.length;
        final tc = _TrackingClient((req) async {
          attemptTimestamps.add(DateTime.now());
          if (idx < 2) {
            throw const SocketException('Temporary VPN blip');
          }
          return http.Response(jsonEncode({'videos': []}), 200);
        });
        clients.add(tc);
        return tc;
      },
    );
    addTearDown(proxy.dispose);

    final videos = await proxy.fetchRecommendations();
    expect(videos, isEmpty);
    expect(clients.length, 3);
    expect(clients[0].closed, isTrue);
    expect(clients[1].closed, isTrue);
    expect(clients[2].closed, isFalse);
    expect(proxy.isConnected, isTrue);

    final firstGap = attemptTimestamps[1].difference(attemptTimestamps[0]);
    final secondGap = attemptTimestamps[2].difference(attemptTimestamps[1]);
    expect(firstGap, greaterThanOrEqualTo(const Duration(milliseconds: 18)));
    expect(secondGap, greaterThanOrEqualTo(const Duration(milliseconds: 40)));
  });

  test('ProxyClient.checkHealth caps retries at 1 so unreachable startup stays fast', () async {
    final clients = <_TrackingClient>[];
    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      retryDelay: Duration.zero,
      maxRetries: 2,
      httpClientFactory: () {
        final tc = _TrackingClient((_) async => throw const SocketException('unreachable'));
        clients.add(tc);
        return tc;
      },
    );
    addTearDown(proxy.dispose);

    expect(await proxy.checkHealth(timeout: const Duration(milliseconds: 100)), isFalse);
    expect(clients.length, 2);
  });

  testWidgets('PlayerScreen ignores software-decoding fallback log while backgrounded and keeps mediacodec_embed', (tester) async {
    final proxy = _ControllableProxyClient()..resolved = resolved;
    final backend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: _NoopMediaBridge(),
          isAndroidOverride: true,
        ),
      ),
    );
    await tester.pump();
    backend.onSurfaceCreatedCb?.call(101);
    await tester.pump();
    backend.emitFirstFrame(true);
    await tester.pumpAndSettle();

    expect(backend.hwdecCalls, ['mediacodec']);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await backend.onSurfaceDestroyedCb?.call();
    await tester.pump();

    // Transient SW decode log emitted while backgrounded/surface hidden must NOT trigger fallback.
    backend.emitLog('vd', 'Using software decoding.');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(backend.hwdecCalls, ['mediacodec']);
    expect(backend.openCalls, 1);

    // Also suppress fallback during inactive (isSurfaceHidden == false, isBackgrounded == true).
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    backend.emitLog('vd', 'Using software decoding.');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 30));

    expect(backend.hwdecCalls, ['mediacodec']);
    expect(backend.openCalls, 1);

    // Resume re-attaches zero-copy mediacodec_embed cleanly.
    backend.props.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    backend.onSurfaceCreatedCb?.call(102);
    await tester.pump();

    expect(backend.props, contains('vo=mediacodec_embed'));
    expect(backend.props, isNot(contains('vo=gpu')));
    expect(backend.props, isNot(contains('hwdec=mediacodec-copy')));
  });

  testWidgets('PlayerScreen disables phone slider and ignores TV seek while loading before open()', (tester) async {
    // 1. Phone portrait slider is disabled while _loading == true
    final phonePending = Completer<ResolvedStreamData>();
    final phoneProxy = _ControllableProxyClient()..pendingResolve = phonePending;
    final phoneBackend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: phoneProxy,
          isTv: false,
          playerBackend: phoneBackend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    final slider = tester.widget<Slider>(find.byType(Slider));
    expect(slider.onChanged, isNull);
    expect(slider.onChangeStart, isNull);
    expect(slider.onChangeEnd, isNull);
    expect(phoneBackend.seeks, isEmpty);

    // 2. TV D-pad Left/Right does not call backend.seek while _loading == true
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final tvPending = Completer<ResolvedStreamData>();
    final tvProxy = _ControllableProxyClient()..pendingResolve = tvPending;
    final tvBackend = _FakePlayerBackend();

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: video,
          proxyClient: tvProxy,
          isTv: true,
          playerBackend: tvBackend,
          mediaServiceBridge: _NoopMediaBridge(),
        ),
      ),
    );
    await tester.pump();

    final progressFinder = find.byKey(const Key('tv_progress_bar_focusable'));
    final progressFocus = tester.widget<Focus>(
      find.descendant(of: progressFinder, matching: find.byType(Focus)).first,
    ).focusNode!;
    progressFocus.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tvBackend.seeks, isEmpty);
  });
}
