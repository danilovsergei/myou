import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeFeedProxyClient extends ProxyClient {
  int recCalls = 0;
  bool shouldFail = true;
  bool? lastRefresh;
  List<RecommendedVideo> videosToReturn = const [
    RecommendedVideo(
      id: 'vid_ok_1',
      title: 'Recovered Video',
      channel: 'Myou Test Channel',
      channelId: 'UC_TEST',
      thumbnailUrl: '',
      durationSeconds: 180,
      durationText: '3:00',
    ),
  ];

  _FakeFeedProxyClient()
      : super(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    recCalls++;
    lastRefresh = refresh;
    if (shouldFail) {
      throw const ProxyHttpException(503, 'Connection timed out');
    }
    return videosToReturn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('TV FeedScreen Retry focus, AppBar TvFocusable, and Doze resume', () {
    testWidgets('TV error state autofocuses TvFocusable Retry button and short OK recovers feed', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeFeedProxyClient()..shouldFail = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(proxy.recCalls, 1);
      final retryFinder = find.byKey(const Key('feed_retry_button'));
      expect(retryFinder, findsOneWidget);
      expect(tester.widget<Widget>(retryFinder), isA<TvFocusable>());
      expect(find.byKey(const Key('feed_error_settings_button')), findsOneWidget);
      expect(tester.widget<Widget>(find.byKey(const Key('feed_error_settings_button'))), isA<TvFocusable>());

      // Retry should already hold focus automatically in TV error state.
      final focusedContext = FocusManager.instance.primaryFocus?.context;
      expect(focusedContext, isNotNull);
      expect(
        find.ancestor(of: find.byElementPredicate((e) => e == focusedContext), matching: retryFinder),
        findsOneWidget,
      );

      // Short OK triggers Retry directly (not AppBar Updates).
      proxy.shouldFail = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(proxy.recCalls, 2);
      expect(proxy.lastRefresh, isTrue);
      expect(find.text('Recovered Video'), findsOneWidget);
    });

    testWidgets('TV error state Retry long-press OK opens voice search via TvLongPressActionScope', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeFeedProxyClient()..shouldFail = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
      await tester.pump(const Duration(milliseconds: 550));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(find.byType(SearchScreen), findsOneWidget);
    });

    testWidgets('auto-retries active tab on AppLifecycleState.resumed only when stuck in error with no content', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeFeedProxyClient()..shouldFail = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(proxy.recCalls, 1);
      expect(find.byKey(const Key('feed_retry_button')), findsOneWidget);

      // Waking from Doze/sleep while stuck on error triggers automatic retry.
      proxy.shouldFail = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(proxy.recCalls, 2);
      expect(proxy.lastRefresh, isTrue);
      expect(find.text('Recovered Video'), findsOneWidget);

      // Resuming again when content is already loaded must NOT refetch.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(proxy.recCalls, 2);
    });

    testWidgets('does not auto-retry on resume when another route is pushed over FeedScreen or a retry is already in flight', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      Completer<List<RecommendedVideo>>? pending;
      final proxy = _FakeFeedProxyClient()..shouldFail = true;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(
            proxyClient: _CallbackFeedProxyClient(
              onFetch: () {
                proxy.recCalls++;
                final current = pending;
                if (current != null) return current.future;
                if (proxy.shouldFail) {
                  return Future<List<RecommendedVideo>>.error(
                    const ProxyHttpException(503, 'Connection timed out'),
                  );
                }
                return Future.value(proxy.videosToReturn);
              },
            ),
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(proxy.recCalls, 1);

      // Push another route over the errored FeedScreen: resuming must NOT refetch in background.
      final nav = Navigator.of(tester.element(find.byType(FeedScreen)));
      nav.push(MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Overlay'))));
      await tester.pumpAndSettle();

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(proxy.recCalls, 1);

      // Pop back and start an in-flight retry: resuming while loading must NOT double-fetch.
      nav.pop();
      await tester.pumpAndSettle();
      pending = Completer<List<RecommendedVideo>>();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      expect(proxy.recCalls, 2);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(proxy.recCalls, 2);

      pending.complete(proxy.videosToReturn);
      await tester.pumpAndSettle();
      expect(find.text('Recovered Video'), findsOneWidget);
    });

    testWidgets('AppBar actions use TvFocusable on TV (OK on Refresh reloads) and IconButton on Phone', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const actionKeys = [
        Key('feed_search_button'),
        Key('feed_logs_button'),
        Key('feed_updates_button'),
        Key('feed_settings_button'),
        Key('feed_refresh_button'),
      ];

      final tvProxy = _FakeFeedProxyClient()..shouldFail = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(proxyClient: tvProxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      for (final key in actionKeys) {
        expect(tester.widget<Widget>(find.byKey(key)), isA<TvFocusable>());
      }

      final refreshFocusNode = tester.widget<Focus>(
        find
            .descendant(
              of: find.byKey(const Key('feed_refresh_button')),
              matching: find.byType(Focus),
            )
            .first,
      ).focusNode!;
      refreshFocusNode.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(tvProxy.recCalls, 2);
      expect(tvProxy.lastRefresh, isTrue);

      // Phone mode preserves IconButton.
      final phoneProxy = _FakeFeedProxyClient()..shouldFail = false;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FeedScreen(proxyClient: phoneProxy, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();
      for (final key in actionKeys) {
        expect(tester.widget<Widget>(find.byKey(key)), isA<IconButton>());
      }
    });
  });

  group('ProxyClient.discoverOnLan socket error safety', () {
    test('returns null without uncaught zone errors on udpPort 0 broadcast (timeout or socket error)', () async {
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      );
      addTearDown(client.dispose);

      final uncaught = <Object>[];
      final discovered = await runZonedGuarded<Future<String?>>(
        () => client.discoverOnLan(
          udpPort: 0,
          timeout: const Duration(milliseconds: 50),
        ),
        (error, _) => uncaught.add(error),
      );
      expect(discovered, isNull);
      expect(uncaught, isEmpty);
    });
  });
}

class _CallbackFeedProxyClient extends ProxyClient {
  final Future<List<RecommendedVideo>> Function() onFetch;

  _CallbackFeedProxyClient({required this.onFetch})
      : super(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((_) async => http.Response('{}', 200)),
        );

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) =>
      onFetch();
}
