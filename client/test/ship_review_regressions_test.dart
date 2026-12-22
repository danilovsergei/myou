import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:myou_client/player/android_playback_pipeline.dart';
import 'package:myou_client/player/player_lifecycle_coordinator.dart';
import 'package:myou_client/player/watch_progress_tracker.dart';
import 'package:myou_client/services/proxy_client.dart';

class _TrackingClient extends http.BaseClient {
  final Future<http.Response> Function(http.BaseRequest request) handler;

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
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('WatchProgressTracker.onSeekCancel resumes progress heartbeats after aborted seek', () async {
    final events = <String>[];
    final tracker = WatchProgressTracker(
      videoId: 'vid_seek_cancel',
      duration: const Duration(seconds: 300),
      startThreshold: const Duration(seconds: 1),
      heartbeatInterval: const Duration(milliseconds: 40),
      onReport: ({required videoId, required payload}) async {
        events.add(payload['event'] as String);
      },
    );
    addTearDown(tracker.dispose);

    tracker.onPlayingChanged(true);
    tracker.onPositionTick(Duration.zero);
    tracker.onPositionTick(const Duration(seconds: 2));
    expect(events, ['start']);

    tracker.onSeekStart();
    tracker.onPositionTick(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 70));
    expect(events, ['start']);

    tracker.onSeekCancel();
    tracker.onPositionTick(const Duration(seconds: 12));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(events, contains('progress'));
  });

  test('ProxyClient.checkHealth respects maxRetries=0 without spawning a retry client', () async {
    var created = 0;
    final proxy = ProxyClient(
      baseUrl: 'http://192.168.31.49:8090',
      retryDelay: Duration.zero,
      maxRetries: 0,
      httpClientFactory: () {
        created++;
        return _TrackingClient((_) async => throw const SocketException('unreachable'));
      },
    );
    addTearDown(proxy.dispose);

    expect(await proxy.checkHealth(timeout: const Duration(milliseconds: 100)), isFalse);
    expect(created, 1);
  });

  test('PlayerLifecycleCoordinator disables video immediately on directSurface when wid is unbound', () async {
    final ops = <String>[];
    var pipeline = AndroidPlaybackPipeline.gpuCopy;

    final coord = PlayerLifecycleCoordinator(
      isAndroidProvider: () => true,
      isPlayingProvider: () => true,
      allowBackgroundAudio: true,
      pipelineProvider: () => pipeline,
      setProperty: (k, v) async => ops.add('$k=$v'),
      pausePlayer: () async => ops.add('pause'),
      onSetScreenWakelock: (_) {},
      backgroundVideoDisableDelay: const Duration(seconds: 60),
    );
    addTearDown(coord.dispose);

    // Attach and destroy on gpuCopy so _hasAttachedOnce==true, _widBound==false, _videoDisabledInBackground==false.
    await coord.onSurfaceCreated(10);
    await coord.onSurfaceDestroyed();
    ops.clear();

    // Switching to directSurface before backgrounding hits the unbound-wid branch and sends vid=no immediately.
    pipeline = AndroidPlaybackPipeline.directSurface;
    await coord.onAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(ops, ['vid=no']);
  });
}
