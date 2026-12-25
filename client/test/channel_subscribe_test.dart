import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_proxy_client.dart';

class _FakeSubscribeProxyClient extends FakeProxyClient {
  ChannelVideosData channelData;
  ChannelSubscriptionInfo? subscriptionInfo;
  Exception? subscriptionFetchError;
  Exception? subscriptionSetError;
  Completer<ChannelSubscriptionInfo>? pendingFetch;
  Completer<void>? pendingSet;
  final List<({String channelId, bool refresh})> fetchCalls = [];
  final List<({String channelId, bool subscribed, String channelName, String avatarUrl})> setCalls =
      [];

  _FakeSubscribeProxyClient({required this.channelData, this.subscriptionInfo});

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async => channelData;

  @override
  Future<ChannelSubscriptionInfo> fetchChannelSubscriptionStatus(
    String channelId, {
    bool refresh = false,
  }) async {
    fetchCalls.add((channelId: channelId, refresh: refresh));
    final pending = pendingFetch;
    if (pending != null) return pending.future;
    final err = subscriptionFetchError;
    if (err != null) throw err;
    return subscriptionInfo ??
        ChannelSubscriptionInfo(channelId: channelId, subscribed: false, authenticated: false);
  }

  @override
  Future<void> setChannelSubscription({
    required String channelId,
    required bool subscribed,
    String channelName = '',
    String avatarUrl = '',
  }) async {
    setCalls.add((
      channelId: channelId,
      subscribed: subscribed,
      channelName: channelName,
      avatarUrl: avatarUrl,
    ));
    final pending = pendingSet;
    if (pending != null) {
      await pending.future;
    }
    final err = subscriptionSetError;
    if (err != null) throw err;
    subscriptionInfo = ChannelSubscriptionInfo(
      channelId: channelId,
      subscribed: subscribed,
      authenticated: true,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channelId = 'UCuAXFkgsw1L7xaCfnd5JJOw';
  const sampleChannelData = ChannelVideosData(
    channelId: channelId,
    channelName: 'Rick Astley',
    avatarUrl: '',
    videos: [
      RecommendedVideo(
        id: 'vid1',
        title: 'Never Gonna Give You Up',
        channel: 'Rick Astley',
        channelId: channelId,
        thumbnailUrl: '',
        durationSeconds: 213,
        durationText: '3:33',
      ),
    ],
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('Model & ProxyClient', () {
    test('ChannelSubscriptionInfo.fromJson handles full and empty payloads', () {
      final full = ChannelSubscriptionInfo.fromJson({
        'channelId': channelId,
        'subscribed': true,
        'authenticated': true,
      });
      expect(full.channelId, channelId);
      expect(full.subscribed, isTrue);
      expect(full.authenticated, isTrue);
      expect(full.copyWith(subscribed: false).subscribed, isFalse);

      final empty = ChannelSubscriptionInfo.fromJson(const {});
      expect(empty.channelId, '');
      expect(empty.subscribed, isFalse);
      expect(empty.authenticated, isFalse);
    });

    test('ProxyClient fetch/set channel subscription endpoints and errors', () async {
      http.Request? captured;
      var status = 200;
      var body = jsonEncode({'channelId': channelId, 'subscribed': true, 'authenticated': true});
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          captured = req;
          return http.Response(body, status);
        }),
      );
      addTearDown(client.dispose);

      final fetched = await client.fetchChannelSubscriptionStatus(channelId, refresh: true);
      expect(captured?.method, 'GET');
      expect(captured?.url.path, '/api/channel/$channelId/subscription');
      expect(captured?.url.queryParameters['refresh'], '1');
      expect(fetched.subscribed, isTrue);
      expect(fetched.authenticated, isTrue);

      await client.setChannelSubscription(
        channelId: channelId,
        subscribed: false,
        channelName: 'Rick Astley',
        avatarUrl: 'https://example.com/a.jpg',
      );
      expect(captured?.method, 'POST');
      expect(captured?.url.path, '/api/channel/$channelId/subscription');
      expect(jsonDecode(captured!.body), {
        'subscribed': false,
        'channelName': 'Rick Astley',
        'avatarUrl': 'https://example.com/a.jpg',
      });

      status = 502;
      body = jsonEncode({'error': 'upstream failed'});
      await expectLater(
        () => client.setChannelSubscription(channelId: channelId, subscribed: true),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
      );
    });
  });

  group('Phone ChannelScreen subscribe button', () {
    testWidgets('subscribes immediately, confirms unsubscribe, cancels cleanly', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('channel_subscribe_button'));
      expect(btn, findsOneWidget);
      expect(find.text('Subscribe'), findsOneWidget);

      // Subscribe immediately without dialog.
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);
      expect(find.text('Subscribed to Rick Astley'), findsOneWidget);
      expect(proxy.setCalls.single.subscribed, isTrue);

      // Tapping Subscribed opens confirmation dialog.
      await tester.tap(btn);
      await tester.pumpAndSettle();
      expect(find.text('Unsubscribe from Rick Astley?'), findsOneWidget);

      // Cancel keeps subscribed state with no API call.
      await tester.tap(find.byKey(const Key('unsubscribe_cancel_button')));
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);
      expect(proxy.setCalls, hasLength(1));

      // Confirming unsubscribes.
      await tester.tap(btn);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('unsubscribe_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.text('Subscribe'), findsOneWidget);
      expect(find.text('Unsubscribed from Rick Astley'), findsOneWidget);
      expect(proxy.setCalls.last.subscribed, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('rolls back and shows error SnackBar when mutation fails', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);
      proxy.subscriptionSetError = ProxyHttpException(502, 'YouTube error');

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('channel_subscribe_button')));
      await tester.pumpAndSettle();
      expect(find.text('Subscribe'), findsOneWidget);
      expect(find.textContaining('YouTube error'), findsOneWidget);
    });

    testWidgets('hides button when unauthenticated or fetch fails', (tester) async {
      final unauthProxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: false,
        ),
      );
      addTearDown(unauthProxy.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: unauthProxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('channel_subscribe_button')), findsNothing);

      final errProxy = _FakeSubscribeProxyClient(channelData: sampleChannelData);
      addTearDown(errProxy.dispose);
      errProxy.subscriptionFetchError = ProxyHttpException(502, 'down');
      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            key: const ValueKey('err_ch'),
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: errProxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('channel_subscribe_button')), findsNothing);
    });

    testWidgets('resolves canonical UC id from @handle navigation before querying subscription', (
      tester,
    ) async {
      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: true,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: '@rickastley',
            initialChannelName: '@rickastley',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(proxy.fetchCalls.single.channelId, channelId);
      expect(find.byKey(const Key('channel_subscribe_button')), findsOneWidget);
      expect(find.text('Subscribed'), findsOneWidget);
    });

    testWidgets('blocks duplicate taps while in flight', (tester) async {
      final setCompleter = Completer<void>();
      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);
      proxy.pendingSet = setCompleter;

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('channel_subscribe_button'));
      await tester.tap(btn);
      await tester.pump();
      await tester.tap(btn);
      await tester.pump();
      expect(proxy.setCalls, hasLength(1));

      setCompleter.complete();
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);
    });

    testWidgets('stale initial GET completing after refresh does not overwrite newer state', (
      tester,
    ) async {
      final staleFetch = Completer<ChannelSubscriptionInfo>();
      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: true,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);
      proxy.pendingFetch = staleFetch;

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Rick Astley',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pump();

      // Trigger refresh which starts a newer GET returning subscribed=true.
      proxy.pendingFetch = null;
      await tester.tap(find.byTooltip('Refresh'));
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);

      // Now complete the older stale GET with subscribed=false; UI must remain Subscribed.
      staleFetch.complete(
        const ChannelSubscriptionInfo(channelId: channelId, subscribed: false, authenticated: true),
      );
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);
    });
  });

  group('TV ChannelScreen subscribe button', () {
    testWidgets('renders TvFocusable button and confirmation dialog at 960x540 without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());
      addTearDown(() => tester.view.resetDevicePixelRatio());

      final proxy = _FakeSubscribeProxyClient(
        channelData: const ChannelVideosData(
          channelId: channelId,
          channelName: 'A Very Long YouTube Channel Name For Overflow Testing',
          avatarUrl: '',
          videos: [],
        ),
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: true,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'A Very Long YouTube Channel Name For Overflow Testing',
            proxyClient: proxy,
            isTv: true,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final btn = find.byKey(const Key('channel_subscribe_button'));
      expect(btn, findsOneWidget);
      expect(tester.widget(btn), isA<TvFocusable>());
      expect(find.text('Subscribed'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(btn);
      await tester.pumpAndSettle();
      final cancelBtn = tester.widget<TvFocusable>(
        find.byKey(const Key('unsubscribe_cancel_button')),
      );
      expect(cancelBtn.autoFocus, isTrue);

      await tester.tap(find.byKey(const Key('unsubscribe_confirm_button')));
      await tester.pumpAndSettle();
      expect(find.text('Subscribe'), findsOneWidget);
      expect(proxy.setCalls.single.subscribed, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stale subscription GET after confirmed POST does not overwrite state', (
      tester,
    ) async {
      final staleGet = Completer<ChannelSubscriptionInfo>();
      addTearDown(() {
        if (!staleGet.isCompleted) {
          staleGet.complete(
            const ChannelSubscriptionInfo(
              channelId: channelId,
              subscribed: false,
              authenticated: true,
            ),
          );
        }
      });
      final proxy = _FakeSubscribeProxyClient(
        channelData: sampleChannelData,
        subscriptionInfo: const ChannelSubscriptionInfo(
          channelId: channelId,
          subscribed: false,
          authenticated: true,
        ),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: channelId,
            initialChannelName: 'Test Channel',
            proxyClient: proxy,
            isTv: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Subscribe'), findsOneWidget);

      // Start a refresh GET that returns stale subscribed=false, then tap Subscribe.
      proxy.pendingFetch = staleGet;
      await tester.tap(find.byKey(const Key('channel_refresh_button')));
      await tester.pump();
      expect(proxy.fetchCalls.where((c) => c.refresh), hasLength(1));

      await tester.tap(find.byKey(const Key('channel_subscribe_button')));
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);

      staleGet.complete(
        const ChannelSubscriptionInfo(channelId: channelId, subscribed: false, authenticated: true),
      );
      await tester.pumpAndSettle();
      expect(find.text('Subscribed'), findsOneWidget);
    });
  });
}
