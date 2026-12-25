import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/device_channel_mock.dart';
import 'test_helpers/fake_proxy_client.dart';

class _FakeFeedbackProxyClient extends FakeProxyClient {
  final List<RecommendedVideo> homeVideos;
  final List<RecommendedVideo> subVideos;
  final List<RecommendedVideo> historyVideos;
  final List<({String videoId, VideoFeedbackAction action, String channelId, String channel})>
  feedbackCalls = [];
  Exception? feedbackError;
  Future<void> Function(String videoId, VideoFeedbackAction action)? onFeedback;

  _FakeFeedbackProxyClient({
    required this.homeVideos,
    this.subVideos = const [],
    this.historyVideos = const [],
  });

  @override
  Future<bool> checkHealth({
    Duration timeout = const Duration(seconds: 3),
    int? maxRetries,
  }) async => true;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async => homeVideos;

  @override
  Future<List<RecommendedVideo>> fetchSubscriptions({int limit = 30, bool refresh = false}) async =>
      subVideos;

  @override
  Future<List<RecommendedVideo>> fetchHistory({int limit = 30, bool refresh = false}) async =>
      historyVideos;

  @override
  Future<void> submitVideoFeedback({
    required String videoId,
    required VideoFeedbackAction action,
    String channelId = '',
    String channel = '',
  }) async {
    feedbackCalls.add((videoId: videoId, action: action, channelId: channelId, channel: channel));
    final handler = onFeedback;
    if (handler != null) {
      await handler(videoId, action);
      return;
    }
    final err = feedbackError;
    if (err != null) throw err;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const videoA = RecommendedVideo(
    id: 'vidA',
    title: 'Alpha Video',
    channel: 'Alpha Chan',
    channelId: 'UCalpha',
    thumbnailUrl: '',
    durationSeconds: 120,
    durationText: '2:00',
    canMarkNotInterested: true,
    canDontRecommendChannel: true,
  );

  const videoB1 = RecommendedVideo(
    id: 'vidB1',
    title: 'Beta One',
    channel: 'Beta Chan',
    channelId: 'UCbeta',
    thumbnailUrl: '',
    durationSeconds: 180,
    durationText: '3:00',
    canMarkNotInterested: true,
    canDontRecommendChannel: true,
  );

  const videoB2 = RecommendedVideo(
    id: 'vidB2',
    title: 'Beta Two',
    channel: 'Beta Chan',
    channelId: 'UCbeta',
    thumbnailUrl: '',
    durationSeconds: 240,
    durationText: '4:00',
    canMarkNotInterested: true,
    canDontRecommendChannel: true,
  );

  const videoNoFeedback = RecommendedVideo(
    id: 'vidPlain',
    title: 'Plain Video',
    channel: 'Plain Chan',
    channelId: 'UCplain',
    thumbnailUrl: '',
    durationSeconds: 60,
    durationText: '1:00',
  );

  late List<({String text, String? subject})> sharedCalls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    sharedCalls = [];
    mockDeviceChannel((call) async {
      if (call.method == 'shareText') {
        final args = call.arguments as Map;
        sharedCalls.add((text: args['text'] as String, subject: args['subject'] as String?));
      }
      return true;
    });
  });

  group('Model & ProxyClient', () {
    test(
      'RecommendedVideo.fromJson parses feedback flags and withWatchProgress preserves them',
      () {
        final parsed = RecommendedVideo.fromJson({
          'id': 'v1',
          'title': 'Title',
          'channel': 'Chan',
          'durationSeconds': 100,
          'durationText': '1:40',
          'canMarkNotInterested': true,
          'canDontRecommendChannel': true,
        });
        expect(parsed.canMarkNotInterested, isTrue);
        expect(parsed.canDontRecommendChannel, isTrue);

        final updated = parsed.withWatchProgress(resumePositionSeconds: 45, watchedPercent: 45);
        expect(updated.canMarkNotInterested, isTrue);
        expect(updated.canDontRecommendChannel, isTrue);

        final defaulted = RecommendedVideo.fromJson({
          'id': 'v2',
          'title': 'Default',
          'channel': 'Chan',
        });
        expect(defaulted.canMarkNotInterested, isFalse);
        expect(defaulted.canDontRecommendChannel, isFalse);
      },
    );

    test('ProxyClient.submitVideoFeedback sends POST payload and throws on non-2xx', () async {
      http.Request? captured;
      var status = 200;
      var respBody = '{"status":"ok"}';
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          captured = req;
          return http.Response(respBody, status);
        }),
      );
      addTearDown(client.dispose);

      await client.submitVideoFeedback(
        videoId: 'abc_123',
        action: VideoFeedbackAction.dontRecommendChannel,
        channelId: 'UCtest',
        channel: 'Test Chan',
      );
      expect(captured?.method, 'POST');
      expect(captured?.url.path, '/api/video/abc_123/feedback');
      expect(jsonDecode(captured!.body), {
        'action': 'dont_recommend_channel',
        'channelId': 'UCtest',
        'channel': 'Test Chan',
      });

      status = 409;
      respBody = '{"error":"token expired"}';
      await expectLater(
        () => client.submitVideoFeedback(
          videoId: 'abc_123',
          action: VideoFeedbackAction.notInterested,
        ),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 409)),
      );
    });
  });

  group('Phone Home feed overflow menu', () {
    testWidgets('replaces share icon with overflow menu and handles Share without removing video', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      RecommendedVideo? selected;
      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (v) => selected = v),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('video_menu_button_vidA')), findsOneWidget);
      expect(find.byKey(const Key('video_share_button_vidA')), findsNothing);

      await tester.tap(find.byKey(const Key('video_menu_button_vidA')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('video_action_not_interested_vidA')), findsOneWidget);
      expect(find.byKey(const Key('video_action_dont_recommend_vidA')), findsOneWidget);
      expect(find.byKey(const Key('video_action_share_vidA')), findsOneWidget);
      await tester.tap(find.byKey(const Key('video_action_share_vidA')));
      await tester.pumpAndSettle();

      expect(selected, isNull);
      expect(sharedCalls, [(text: 'https://youtu.be/vidA', subject: 'Alpha Video')]);
      expect(find.text('Alpha Video'), findsOneWidget);
    });

    testWidgets('Not interested removes video and Don\'t recommend removes entire channel', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('video_menu_button_vidA')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('video_action_not_interested_vidA')));
      await tester.pumpAndSettle();

      expect(find.text('Alpha Video'), findsNothing);
      expect(find.text('Beta One'), findsOneWidget);
      expect(find.text('Beta Two'), findsOneWidget);
      expect(proxy.feedbackCalls.single.action, VideoFeedbackAction.notInterested);
      expect(find.textContaining('Removed from Home feed'), findsOneWidget);

      await tester.tap(find.byKey(const Key('video_menu_button_vidB1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('video_action_dont_recommend_vidB1')));
      await tester.pumpAndSettle();

      expect(find.text('Beta One'), findsNothing);
      expect(find.text('Beta Two'), findsNothing);
      expect(proxy.feedbackCalls.last.action, VideoFeedbackAction.dontRecommendChannel);
      expect(proxy.feedbackCalls.last.channelId, 'UCbeta');
    });

    testWidgets('Subscriptions and History tabs keep direct share button', (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(
        homeVideos: const [videoA],
        subVideos: const [videoNoFeedback],
        historyVideos: const [videoNoFeedback],
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('video_share_button_vidPlain')), findsOneWidget);
      expect(find.byKey(const Key('video_menu_button_vidPlain')), findsNothing);

      await tester.tap(find.byKey(const Key('feed_tab_history')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('video_share_button_vidPlain')), findsOneWidget);
      expect(find.byKey(const Key('video_menu_button_vidPlain')), findsNothing);
    });

    testWidgets('rolls back and shows error SnackBar when feedback API fails', (tester) async {
      tester.view.physicalSize = const Size(390, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
      addTearDown(proxy.dispose);
      proxy.feedbackError = ProxyHttpException(502, 'YouTube rejected feedback');

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('video_menu_button_vidB1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('video_action_dont_recommend_vidB1')));
      await tester.pumpAndSettle();

      expect(find.text('Beta One'), findsOneWidget);
      expect(find.text('Beta Two'), findsOneWidget);
      expect(find.textContaining('YouTube rejected feedback'), findsOneWidget);
    });

    testWidgets(
      'Don\'t recommend channel falls back to case-insensitive channel name when channelId is empty',
      (tester) async {
        tester.view.physicalSize = const Size(390, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());
        addTearDown(() => tester.view.resetDevicePixelRatio());

        const noId1 = RecommendedVideo(
          id: 'nid1',
          title: 'No ID One',
          channel: 'Shared Name',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
          canDontRecommendChannel: true,
        );
        const noId2 = RecommendedVideo(
          id: 'nid2',
          title: 'No ID Two',
          channel: 'shared name',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
          canDontRecommendChannel: true,
        );
        final proxy = _FakeFeedbackProxyClient(homeVideos: const [noId1, noId2, videoA]);
        addTearDown(proxy.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('video_menu_button_nid1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('video_action_dont_recommend_nid1')));
        await tester.pumpAndSettle();

        expect(find.text('No ID One'), findsNothing);
        expect(find.text('No ID Two'), findsNothing);
        expect(find.text('Alpha Video'), findsOneWidget);
      },
    );

    testWidgets(
      'overlapping mutations: first fails and reappears while second succeeds and stays hidden',
      (tester) async {
        tester.view.physicalSize = const Size(390, 1200);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() => tester.view.resetPhysicalSize());
        addTearDown(() => tester.view.resetDevicePixelRatio());

        final firstCompleter = Completer<void>();
        final secondCompleter = Completer<void>();
        final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
        addTearDown(proxy.dispose);
        proxy.onFeedback = (videoId, _) =>
            videoId == 'vidA' ? firstCompleter.future : secondCompleter.future;

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('video_menu_button_vidA')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('video_action_not_interested_vidA')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('video_menu_button_vidB1')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('video_action_not_interested_vidB1')));
        await tester.pumpAndSettle();

        expect(find.text('Alpha Video'), findsNothing);
        expect(find.text('Beta One'), findsNothing);
        expect(find.text('Beta Two'), findsOneWidget);

        // First fails -> Alpha Video must reappear while Beta One stays hidden.
        firstCompleter.completeError(ProxyHttpException(502, 'First failed'));
        await tester.pumpAndSettle();
        expect(find.text('Alpha Video'), findsOneWidget);
        expect(find.text('Beta One'), findsNothing);
        expect(find.textContaining('First failed'), findsOneWidget);

        // Second succeeds -> Alpha Video stays visible and Beta One stays removed.
        secondCompleter.complete();
        await tester.pumpAndSettle();
        expect(find.text('Alpha Video'), findsOneWidget);
        expect(find.text('Beta One'), findsNothing);
        expect(find.text('Beta Two'), findsOneWidget);
      },
    );

    testWidgets('partial capability shows only supported feedback action alongside Share', (
      tester,
    ) async {
      const onlyNotInterested = RecommendedVideo(
        id: 'vidOnlyNi',
        title: 'Only NI',
        channel: 'Chan',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
        canMarkNotInterested: true,
      );
      final proxy = _FakeFeedbackProxyClient(homeVideos: const [onlyNotInterested]);
      addTearDown(proxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('video_menu_button_vidOnlyNi')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('video_action_not_interested_vidOnlyNi')), findsOneWidget);
      expect(find.byKey(const Key('video_action_dont_recommend_vidOnlyNi')), findsNothing);
      expect(find.byKey(const Key('video_action_share_vidOnlyNi')), findsOneWidget);
    });
  });

  group('TV Home feed manage mode', () {
    testWidgets('renders manage mode without overflow at real 960x540 Google TV resolution', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
      addTearDown(proxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tv_home_manage_toggle')));
      await tester.pumpAndSettle();

      expect(find.text('Not interested'), findsWidgets);
      expect(find.text("Don't recommend channel"), findsWidgets);
      expect(tester.takeException(), isNull);
    });
    testWidgets('toggles manage mode, executes Not interested, and rolls back on failure', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoA, videoB1, videoB2]);
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      final toggle = find.byKey(const Key('tv_home_manage_toggle'));
      expect(toggle, findsOneWidget);
      expect(find.byKey(const Key('tv_home_not_interested_vidA')), findsNothing);

      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsOneWidget);
      expect(find.byKey(const Key('tv_home_not_interested_vidA')), findsOneWidget);
      expect(find.byKey(const Key('tv_home_dont_recommend_vidA')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const Key('tv_home_not_interested_vidA')));
      await tester.pumpAndSettle();
      expect(find.text('Alpha Video'), findsNothing);
      expect(find.text('Beta One'), findsOneWidget);
      expect(tester.takeException(), isNull);

      proxy.feedbackError = ProxyHttpException(500, 'Server down');
      await tester.tap(find.byKey(const Key('tv_home_dont_recommend_vidB1')));
      await tester.pumpAndSettle();
      expect(find.text('Beta One'), findsOneWidget);
      expect(find.textContaining('Server down'), findsOneWidget);
    });

    testWidgets('resets manage mode on tab switch and keeps long-press voice search', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(
        homeVideos: const [videoA, videoB1],
        subVideos: const [videoNoFeedback],
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('tv_home_manage_toggle')));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsOneWidget);

      await tester.tap(find.byKey(const Key('feed_tab_subscriptions')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      expect(find.text('Manage'), findsOneWidget);
      expect(find.byKey(const Key('tv_home_not_interested_vidB1')), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets('hides tv_home_manage_toggle when no Home videos support feedback', (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeFeedbackProxyClient(homeVideos: const [videoNoFeedback]);
      addTearDown(proxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_home_manage_toggle')), findsNothing);
    });
  });
}
