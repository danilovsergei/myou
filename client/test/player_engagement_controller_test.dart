import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/player/player_engagement_controller.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_proxy_client.dart';

RecommendedVideo _rec(String id) => RecommendedVideo(
  id: id,
  title: 'Video $id',
  channel: 'Chan',
  thumbnailUrl: '',
  durationSeconds: 60,
  durationText: '1:00',
);

http.Response _likeResponse(
  VideoLikeStatus status, {
  String likeCountText = '12',
  bool authenticated = true,
}) => http.Response(
  jsonEncode(
    VideoLikeInfo(
      videoId: 'vid1',
      status: status,
      likeCountText: likeCountText,
      authenticated: authenticated,
    ).toJson(),
  ),
  200,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('PlayerEngagementController', () {
    test(
      'toggleLike serializes mutations, toggles off same status, and rolls back on error',
      () async {
        final calls = <VideoLikeStatus>[];
        final firstGate = Completer<void>();
        final firstStarted = Completer<void>();
        final secondStarted = Completer<void>();
        final secondDone = Completer<void>();
        addTearDown(() {
          if (!firstGate.isCompleted) firstGate.complete();
        });
        final messages = <String>[];
        var changes = 0;

        final proxy = FakeProxyClient(
          onSetVideoLikeStatus: (_, status) async {
            calls.add(status);
            if (calls.length == 1) {
              if (!firstStarted.isCompleted) firstStarted.complete();
              await firstGate.future;
            } else {
              if (!secondStarted.isCompleted) secondStarted.complete();
              throw StateError('rate limit');
            }
          },
        );
        addTearDown(proxy.dispose);

        final ctrl = PlayerEngagementController(
          videoId: 'vid1',
          proxyClient: proxy,
          onChanged: () => changes++,
          onShowMessage: (msg) {
            messages.add(msg);
            if (!secondDone.isCompleted) secondDone.complete();
          },
        );
        addTearDown(ctrl.dispose);

        ctrl.toggleLike(VideoLikeStatus.like);
        expect(ctrl.likeInfo.status, VideoLikeStatus.like);
        await firstStarted.future;

        // Second tap while first is in flight toggles back to none and must wait for tap 1.
        ctrl.toggleLike(VideoLikeStatus.like);
        expect(ctrl.likeInfo.status, VideoLikeStatus.none);
        expect(calls, [VideoLikeStatus.like]);
        expect(secondStarted.isCompleted, isFalse);

        firstGate.complete();
        await secondDone.future;

        expect(calls, [VideoLikeStatus.like, VideoLikeStatus.none]);
        expect(ctrl.likeInfo.status, VideoLikeStatus.like);
        expect(messages.single, contains('rate limit'));
        expect(changes, 3);
      },
    );

    test(
      'early failing tap before loadLikeStatus preserves optimistic state and rolls back',
      () async {
        final getGate = Completer<http.Response>();
        final getStarted = Completer<void>();
        final postGate = Completer<void>();
        final postStarted = Completer<void>();
        final rollbackDone = Completer<void>();
        addTearDown(() {
          if (!getGate.isCompleted) getGate.complete(http.Response('{}', 500));
          if (!postGate.isCompleted) postGate.complete();
        });
        final messages = <String>[];

        final httpClient = MockClient((req) {
          if (req.url.path == '/api/video/vid1/like') {
            if (!getStarted.isCompleted) getStarted.complete();
            return getGate.future;
          }
          return Future.value(http.Response('{}', 200));
        });
        addTearDown(httpClient.close);
        final proxy = FakeProxyClient(
          httpClient: httpClient,
          onSetVideoLikeStatus: (_, _) async {
            if (!postStarted.isCompleted) postStarted.complete();
            await postGate.future;
            throw StateError('offline');
          },
        );
        addTearDown(proxy.dispose);

        final ctrl = PlayerEngagementController(
          videoId: 'vid1',
          proxyClient: proxy,
          onChanged: () {},
          onShowMessage: (msg) {
            messages.add(msg);
            if (!rollbackDone.isCompleted) rollbackDone.complete();
          },
        );
        addTearDown(ctrl.dispose);

        final loadFuture = ctrl.loadLikeStatus();
        await getStarted.future;

        ctrl.toggleLike(VideoLikeStatus.like);
        await postStarted.future;
        expect(ctrl.likeInfo.status, VideoLikeStatus.like);

        getGate.complete(_likeResponse(VideoLikeStatus.dislike));
        await loadFuture;

        expect(ctrl.likeInfo.status, VideoLikeStatus.like);
        expect(ctrl.likeInfo.likeCountText, '12');

        postGate.complete();
        await rollbackDone.future;

        expect(ctrl.likeInfo.status, VideoLikeStatus.dislike);
        expect(messages.single, contains('offline'));
      },
    );

    test(
      'early succeeding tap keeps confirmed status across late GET and switches cleanly',
      () async {
        final getGate = Completer<http.Response>();
        final getStarted = Completer<void>();
        final firstPostDone = Completer<void>();
        final failSwitchDone = Completer<void>();
        addTearDown(() {
          if (!getGate.isCompleted) getGate.complete(http.Response('{}', 500));
        });
        var postCalls = 0;

        final httpClient = MockClient((req) {
          if (req.url.path == '/api/video/vid1/like') {
            if (!getStarted.isCompleted) getStarted.complete();
            return getGate.future;
          }
          return Future.value(http.Response('{}', 200));
        });
        addTearDown(httpClient.close);
        final proxy = FakeProxyClient(
          httpClient: httpClient,
          onSetVideoLikeStatus: (_, _) async {
            postCalls++;
            if (postCalls == 1) {
              if (!firstPostDone.isCompleted) firstPostDone.complete();
              return;
            }
            throw StateError('switch fail');
          },
        );
        addTearDown(proxy.dispose);

        final ctrl = PlayerEngagementController(
          videoId: 'vid1',
          proxyClient: proxy,
          onChanged: () {},
          onShowMessage: (_) {
            if (!failSwitchDone.isCompleted) failSwitchDone.complete();
          },
        );
        addTearDown(ctrl.dispose);

        final loadFuture = ctrl.loadLikeStatus();
        await getStarted.future;

        ctrl.toggleLike(VideoLikeStatus.like);
        await firstPostDone.future;

        getGate.complete(_likeResponse(VideoLikeStatus.dislike, likeCountText: '99'));
        await loadFuture;

        expect(ctrl.likeInfo.status, VideoLikeStatus.like);
        expect(ctrl.likeInfo.likeCountText, '99');
        expect(ctrl.likeInfo.authenticated, isTrue);

        ctrl.toggleLike(VideoLikeStatus.dislike);
        expect(ctrl.likeInfo.status, VideoLikeStatus.dislike);
        expect(ctrl.likeInfo.likeCountText, '99');
        await failSwitchDone.future;

        expect(ctrl.likeInfo.status, VideoLikeStatus.like);
        expect(ctrl.likeInfo.likeCountText, '99');
      },
    );

    test('loadLikeStatus drops stale overlapping GET and absorbs failures', () async {
      final firstGate = Completer<http.Response>();
      final firstStarted = Completer<void>();
      addTearDown(() {
        if (!firstGate.isCompleted) firstGate.complete(http.Response('{}', 500));
      });
      var calls = 0;
      final httpClient = MockClient((_) {
        calls++;
        if (calls == 1) {
          if (!firstStarted.isCompleted) firstStarted.complete();
          return firstGate.future;
        }
        if (calls == 2) {
          return Future.value(_likeResponse(VideoLikeStatus.like, likeCountText: '42'));
        }
        return Future.error(StateError('network error'));
      });
      addTearDown(httpClient.close);
      final proxy = FakeProxyClient(httpClient: httpClient);
      addTearDown(proxy.dispose);

      final ctrl = PlayerEngagementController(
        videoId: 'vid1',
        proxyClient: proxy,
        onChanged: () {},
      );
      addTearDown(ctrl.dispose);

      final staleLoad = ctrl.loadLikeStatus();
      await firstStarted.future;
      await ctrl.loadLikeStatus();
      expect(ctrl.likeInfo.status, VideoLikeStatus.like);
      expect(ctrl.likeInfo.likeCountText, '42');

      firstGate.complete(_likeResponse(VideoLikeStatus.dislike, likeCountText: '1'));
      await staleLoad;
      expect(ctrl.likeInfo.status, VideoLikeStatus.like);
      expect(ctrl.likeInfo.likeCountText, '42');

      await ctrl.loadLikeStatus();
      expect(ctrl.likeInfo.status, VideoLikeStatus.like);
      expect(ctrl.likeInfo.likeCountText, '42');
    });

    test('loadRelatedVideos clears error on reload and ignores stale failing response', () async {
      final staleFailGate = Completer<List<RecommendedVideo>>();
      final staleFailStarted = Completer<void>();
      addTearDown(() {
        if (!staleFailGate.isCompleted) staleFailGate.complete(const []);
      });
      var call = 0;
      final proxy = FakeProxyClient(
        onRelatedVideos: (_, _, refresh) async {
          call++;
          if (call == 1) {
            if (!staleFailStarted.isCompleted) staleFailStarted.complete();
            return staleFailGate.future;
          }
          if (call == 2) throw StateError('upstream down');
          return [_rec('recovered')];
        },
      );
      addTearDown(proxy.dispose);

      final ctrl = PlayerEngagementController(
        videoId: 'vid1',
        proxyClient: proxy,
        onChanged: () {},
      );
      addTearDown(ctrl.dispose);

      final staleLoad = ctrl.loadRelatedVideos();
      await staleFailStarted.future;

      await ctrl.loadRelatedVideos(refresh: true);
      expect(ctrl.relatedError, contains('upstream down'));

      await ctrl.loadRelatedVideos();
      expect(ctrl.relatedError, isNull);
      expect(ctrl.relatedVideos.map((v) => v.id), ['recovered']);

      staleFailGate.completeError(StateError('stale fail'));
      await staleLoad;
      expect(ctrl.relatedError, isNull);
      expect(ctrl.relatedVideos.map((v) => v.id), ['recovered']);
    });

    test('dispose ignores subsequent calls and suppresses in-flight completions', () async {
      final relGate = Completer<List<RecommendedVideo>>();
      final relStarted = Completer<void>();
      final getGate = Completer<http.Response>();
      final getStarted = Completer<void>();
      final postGate = Completer<void>();
      final postStarted = Completer<void>();
      final postReleased = Completer<void>();
      addTearDown(() {
        if (!relGate.isCompleted) relGate.complete(const []);
        if (!getGate.isCompleted) getGate.complete(http.Response('{}', 500));
        if (!postGate.isCompleted) postGate.complete();
      });
      var changes = 0;
      var likeCalls = 0;
      final messages = <String>[];
      final httpClient = MockClient((req) {
        if (req.url.path == '/api/video/vid1/like') {
          if (!getStarted.isCompleted) getStarted.complete();
          return getGate.future;
        }
        return Future.value(http.Response('{}', 200));
      });
      addTearDown(httpClient.close);
      final proxy = FakeProxyClient(
        httpClient: httpClient,
        onRelatedVideos: (_, _, _) async {
          if (!relStarted.isCompleted) relStarted.complete();
          return relGate.future;
        },
        onSetVideoLikeStatus: (_, _) async {
          likeCalls++;
          if (!postStarted.isCompleted) postStarted.complete();
          await postGate.future;
          if (!postReleased.isCompleted) postReleased.complete();
          throw StateError('after dispose');
        },
      );
      addTearDown(proxy.dispose);

      final ctrl = PlayerEngagementController(
        videoId: 'vid1',
        proxyClient: proxy,
        onChanged: () => changes++,
        onShowMessage: messages.add,
      );

      final relFuture = ctrl.loadRelatedVideos();
      await relStarted.future;
      final getFuture = ctrl.loadLikeStatus();
      await getStarted.future;
      ctrl.toggleLike(VideoLikeStatus.like);
      await postStarted.future;
      final changesBeforeDispose = changes;

      ctrl.dispose();
      relGate.complete([_rec('after_dispose')]);
      getGate.complete(_likeResponse(VideoLikeStatus.dislike));
      postGate.complete();
      await Future.wait([relFuture, getFuture, postReleased.future]);

      await ctrl.loadRelatedVideos();
      await ctrl.loadLikeStatus();
      ctrl.toggleLike(VideoLikeStatus.dislike);
      await pumpEventQueue();

      expect(changes, changesBeforeDispose);
      expect(ctrl.relatedVideos, isEmpty);
      expect(ctrl.likeInfo.status, VideoLikeStatus.like);
      expect(messages, isEmpty);
      expect(likeCalls, 1);
    });
  });
}
