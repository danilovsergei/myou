import 'dart:async';
import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

class _FakeVideoFeedbackRunner implements VideoFeedbackRunner {
  Object? error;
  final List<({String videoId, String action})> calls = [];

  @override
  Future<void> submitVideoFeedback(String videoId, String action) async {
    calls.add((videoId: videoId, action: action));
    final err = error;
    if (err != null) throwTestError(err);
  }
}

void main() {
  group('POST /api/video/<id>/feedback', () {
    test('validates method, videoId, and missing runner with 405/400/503', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner()),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final badMethod = await requestJson('GET', Uri.parse('$base/api/video/vid1/feedback'));
      expect(badMethod.statusCode, HttpStatus.methodNotAllowed);

      final badId = await requestJson('POST', Uri.parse('$base/api/video/bad!id/feedback'),
          body: {'action': 'not_interested'});
      expect(badId.statusCode, HttpStatus.badRequest);

      final noRunner = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'not_interested'});
      expect(noRunner.statusCode, HttpStatus.serviceUnavailable);
    });

    test('validates action and maps runner errors to 409/503/502', () async {
      final runner = _FakeVideoFeedbackRunner();
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(runner: FakeYtDlpRunner(), videoFeedback: runner),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final badAction = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'nope'});
      expect(badAction.statusCode, HttpStatus.badRequest);

      runner.error = const FeedbackTokenUnavailableException('missing token');
      final missingTok = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'not_interested'});
      expect(missingTok.statusCode, HttpStatus.conflict);

      runner.error = StateError('not logged in');
      final unauth = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'not_interested'});
      expect(unauth.statusCode, HttpStatus.serviceUnavailable);

      runner.error = const HttpException('upstream 500');
      final upstream = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'not_interested'});
      expect(upstream.statusCode, HttpStatus.badGateway);

      runner.error = TimeoutException('slow');
      final timeout = await requestJson('POST', Uri.parse('$base/api/video/vid1/feedback'),
          body: {'action': 'not_interested'});
      expect(timeout.statusCode, HttpStatus.badGateway);
    });

    Future<({String base, _FakeVideoFeedbackRunner fbRunner})> startEvictionServer() async {
      final fbRunner = _FakeVideoFeedbackRunner();
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          videoFeedback: fbRunner,
          browse: MyouBrowseFetchers(
            recommendations: ({required int limit}) async => const [
              RecommendedVideo(
                id: 'vid_1',
                title: 'One',
                channel: 'Chan One',
                channelId: 'UCone',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
                canMarkNotInterested: true,
                canDontRecommendChannel: true,
              ),
              RecommendedVideo(
                id: 'vid_2',
                title: 'Two',
                channel: 'Chan Two',
                channelId: 'UCtwo',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
                canMarkNotInterested: true,
                canDontRecommendChannel: true,
              ),
              RecommendedVideo(
                id: 'vid_3',
                title: 'Three',
                channel: 'Chan Two',
                channelId: 'UCtwo',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
                canMarkNotInterested: true,
                canDontRecommendChannel: true,
              ),
              RecommendedVideo(
                id: 'vid_4',
                title: 'Four',
                channel: 'Name Only Chan',
                channelId: '',
                thumbnailUrl: '',
                durationSeconds: 60,
                durationText: '1:00',
                canMarkNotInterested: true,
                canDontRecommendChannel: true,
              ),
            ],
            subscribedChannelDetails: ({required int limit}) async => (
              channels: const [
                WatchedChannelSummary(channelId: 'UCtwo', name: 'Chan Two', isSubscribed: true),
              ],
              isPartial: false,
            ),
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      return (base: 'http://127.0.0.1:${server.boundHttpPort}', fbRunner: fbRunner);
    }

    test('not_interested evicts only the target video from cache', () async {
      final ctx = await startEvictionServer();
      final initial =
          await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      expect((initial.json['videos'] as List).length, 4);

      final niResp = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/video/vid_1/feedback'),
        body: {'action': 'not_interested'},
      );
      expect(niResp.statusCode, HttpStatus.ok);
      expect(niResp.json, {'status': 'ok', 'videoId': 'vid_1', 'action': 'not_interested'});

      final afterNi =
          await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      expect(afterNi.json['cached'], isTrue);
      expect((afterNi.json['videos'] as List).map((v) => v['id']), ['vid_2', 'vid_3', 'vid_4']);
    });

    test('dont_recommend_channel evicts channel videos without hiding from Channels tab', () async {
      final ctx = await startEvictionServer();
      await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      final chansBefore = await requestJson('GET', Uri.parse('${ctx.base}/api/channels?refresh=1'));
      expect((chansBefore.json['channels'] as List).map((c) => c['channelId']), contains('UCtwo'));

      final drcResp = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/video/vid_2/feedback'),
        body: {'action': 'dont_recommend_channel', 'channelId': 'UCtwo', 'channel': 'Chan Two'},
      );
      expect(drcResp.statusCode, HttpStatus.ok);

      final afterDrc =
          await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      expect((afterDrc.json['videos'] as List).map((v) => v['id']), ['vid_1', 'vid_4']);
      final chansAfter = await requestJson('GET', Uri.parse('${ctx.base}/api/channels'));
      expect((chansAfter.json['channels'] as List).map((c) => c['channelId']), contains('UCtwo'));
    });

    test('dont_recommend_channel falls back to name matching and derives metadata from cache',
        () async {
      final ctx = await startEvictionServer();
      await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));

      final deriveResp = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/video/vid_2/feedback'),
        body: {'action': 'dont_recommend_channel'},
      );
      expect(deriveResp.statusCode, HttpStatus.ok);
      final afterDerive =
          await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      expect(afterDerive.json['cached'], isTrue);
      expect((afterDerive.json['videos'] as List).map((v) => v['id']), ['vid_1', 'vid_4']);

      // Evicting remaining items clears the cache bucket so next GET re-fetches.
      await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/video/vid_1/feedback'),
        body: {'action': 'not_interested'},
      );
      final fallbackResp = await requestJson(
        'POST',
        Uri.parse('${ctx.base}/api/video/vid_4/feedback'),
        body: {'action': 'dont_recommend_channel', 'channel': 'name only chan'},
      );
      expect(fallbackResp.statusCode, HttpStatus.ok);
      expect(ctx.fbRunner.calls.length, 3);
      final afterFallback =
          await requestJson('GET', Uri.parse('${ctx.base}/api/recommendations?limit=10'));
      expect(afterFallback.json['cached'], isFalse);
    });

    test('stale in-flight recommendations fetch does not overwrite cache after feedback eviction',
        () async {
      final completer = Completer<List<RecommendedVideo>>();
      final recsStarted = Completer<void>();
      addTearDown(() {
        if (!completer.isCompleted) completer.complete(const []);
      });
      var calls = 0;
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeYtDlpRunner(),
          videoFeedback: _FakeVideoFeedbackRunner(),
          browse: MyouBrowseFetchers(recommendations: ({required int limit}) {
            calls++;
            if (calls == 1) {
              if (!recsStarted.isCompleted) recsStarted.complete();
              return completer.future;
            }
            return Future.value(const [
              RecommendedVideo(
                id: 'fresh_only',
                title: 'Fresh',
                channel: 'Chan',
                channelId: 'UCfresh',
                thumbnailUrl: '',
                durationSeconds: 30,
                durationText: '0:30',
              ),
            ]);
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      final recsFuture = requestJson('GET', Uri.parse('$base/api/recommendations?limit=5'));
      await recsStarted.future;

      final fbResp = await requestJson(
        'POST',
        Uri.parse('$base/api/video/stale_vid/feedback'),
        body: {'action': 'not_interested'},
      );
      expect(fbResp.statusCode, HttpStatus.ok);

      completer.complete(const [
        RecommendedVideo(
          id: 'stale_vid',
          title: 'Stale',
          channel: 'Chan',
          channelId: 'UCstale',
          thumbnailUrl: '',
          durationSeconds: 30,
          durationText: '0:30',
        ),
      ]);
      await recsFuture;

      final after = await requestJson('GET', Uri.parse('$base/api/recommendations?limit=5'));
      expect((after.json['videos'] as List).map((v) => v['id']), ['fresh_only']);
    });
  });
}
