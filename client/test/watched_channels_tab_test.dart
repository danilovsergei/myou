import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';

AppUpdateService _createNoopUpdateService() => AppUpdateService(
      httpClient: MockClient((_) async => http.Response('', 404)),
      versionDetailsProvider: () async => const AppVersionDetails(
        versionName: '1.0.0',
        buildNumber: '1',
        gitCommit: 'test',
        formattedBuildTime: 'Dec 22, 12:00',
      ),
      deviceTargetProvider: () async => const {'target': 'arm64'},
    );

class _FakeSettingsService extends AppSettingsService {
  @override
  Future<void> load() async {}
}

class _FakeProxyClient extends ProxyClient {
  int channelsCalls = 0;
  int recommendationsCalls = 0;
  List<WatchedChannelSummary> channelsToReturn;
  ChannelVideosData channelVideosToReturn;
  Object? channelsError;

  _FakeProxyClient({
    required this.channelsToReturn,
    required this.channelVideosToReturn,
  }) : super(baseUrl: 'http://127.0.0.1:8090', httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async {
    recommendationsCalls++;
    return const [
      RecommendedVideo(
        id: 'home_1',
        title: 'Home Video',
        channel: 'Home Channel',
        channelId: 'UChome000000000000000000',
        thumbnailUrl: '',
        durationSeconds: 120,
        durationText: '2:00',
      ),
    ];
  }

  @override
  Future<List<WatchedChannelSummary>> fetchWatchedChannels({
    int limit = 100,
    bool refresh = false,
  }) async {
    channelsCalls++;
    final err = channelsError;
    if (err != null) throw err;
    return channelsToReturn;
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(
    String channelId, {
    int limit = 30,
    bool refresh = false,
  }) async {
    return channelVideosToReturn;
  }
}

void main() {
  group('WatchedChannelSummary.fromJson', () {
    test('parses fields and normalizes protocol-relative avatarUrl', () {
      final summary = WatchedChannelSummary.fromJson({
        'channelId': 'UC_368FANcHhkhZ7oVqkW86A',
        'name': 'TableTennisDaily',
        'avatarUrl': '//yt3.ggpht.com/avatar=s88',
        'isSubscribed': false,
        'watchCount': 72,
        'lastWatchedAt': '2026-12-22T10:00:00Z',
        'hasNewVideos': true,
        'newVideoCount': 2,
        'latestUploadAt': '2026-12-22T09:00:00Z',
      });

      expect(summary.channelId, 'UC_368FANcHhkhZ7oVqkW86A');
      expect(summary.name, 'TableTennisDaily');
      expect(summary.avatarUrl, 'https://yt3.ggpht.com/avatar=s88');
      expect(summary.isSubscribed, isFalse);
      expect(summary.watchCount, 72);
      expect(summary.lastWatchedAt, DateTime.utc(2026, 12, 22, 10));
      expect(summary.hasNewVideos, isTrue);
      expect(summary.newVideoCount, 2);
      expect(summary.latestUploadAt, DateTime.utc(2026, 12, 22, 9));

      final clamped = WatchedChannelSummary.fromJson({
        'channelId': 'UC_368FANcHhkhZ7oVqkW86A',
        'name': 'TableTennisDaily',
        'hasNewVideos': true,
        'newVideoCount': 0,
      });
      expect(clamped.hasNewVideos, isFalse);
      expect(clamped.newVideoCount, 0);
    });
  });

  group('ProxyClient.fetchWatchedChannels', () {
    test('requests /api/channels with limit and refresh and parses response', () async {
      final requestedUris = <Uri>[];
      final mockClient = MockClient((req) async {
        requestedUris.add(req.url);
        return http.Response(
          jsonEncode({
            'channels': [
              {
                'channelId': 'UC1234567890123456789012',
                'name': 'Adam Bobrow',
                'avatarUrl': '//yt3.ggpht.com/adam.jpg',
                'isSubscribed': true,
                'watchCount': 55,
                'hasNewVideos': true,
                'newVideoCount': 1,
                'latestUploadAt': '2026-12-22T08:00:00Z',
              },
            ],
            'total': 1,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
      addTearDown(client.dispose);

      final channels = await client.fetchWatchedChannels(limit: 50, refresh: true);
      expect(requestedUris.single.path, '/api/channels');
      expect(requestedUris.single.queryParameters['limit'], '50');
      expect(requestedUris.single.queryParameters['refresh'], '1');
      expect(channels.single.name, 'Adam Bobrow');
      expect(channels.single.avatarUrl, 'https://yt3.ggpht.com/adam.jpg');
      expect(channels.single.hasNewVideos, isTrue);
      expect(channels.single.newVideoCount, 1);
    });

    test('throws ProxyHttpException on non-200 response', () async {
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{"error":"boom"}', 503)),
      );
      addTearDown(client.dispose);

      expect(
        () => client.fetchWatchedChannels(),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });
  });

  group('FeedScreen Channels tab', () {
    const chOne = 'UC1111111111111111111111';
    const chTwo = 'UC2222222222222222222222';
    const chThree = 'UC3333333333333333333333';

    List<WatchedChannelSummary> sampleChannels({bool firstHasNew = true}) => [
          WatchedChannelSummary(
            channelId: chOne,
            name: 'TableTennisDaily',
            watchCount: 72,
            isSubscribed: false,
            hasNewVideos: firstHasNew,
            newVideoCount: firstHasNew ? 1 : 0,
          ),
          const WatchedChannelSummary(
            channelId: chTwo,
            name: 'Adam Bobrow',
            watchCount: 55,
            isSubscribed: true,
            hasNewVideos: true,
            newVideoCount: 2,
          ),
          const WatchedChannelSummary(
            channelId: chThree,
            name: 'Chessscape',
            watchCount: 30,
            isSubscribed: true,
            hasNewVideos: false,
            newVideoCount: 0,
          ),
        ];

    ChannelVideosData sampleChannelVideos() => const ChannelVideosData(
          channelId: chOne,
          channelName: 'TableTennisDaily',
          avatarUrl: '',
          videos: [],
        );

    testWidgets('Phone places Channels next to Home, caches tab, shows NEW pills, and reloads on return',
        (tester) async {
      final proxy = _FakeProxyClient(
        channelsToReturn: sampleChannels(),
        channelVideosToReturn: sampleChannelVideos(),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: _FakeSettingsService(),
            updateService: _createNoopUpdateService(),
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verify Channels tab button is right after Home inside phone_bottom_nav.
      final nav = find.byKey(const Key('phone_bottom_nav'));
      expect(nav, findsOneWidget);
      final homeDx = tester.getCenter(find.descendant(of: nav, matching: find.byKey(const Key('feed_tab_home')))).dx;
      final channelsDx =
          tester.getCenter(find.descendant(of: nav, matching: find.byKey(const Key('feed_tab_channels')))).dx;
      final subsDx =
          tester.getCenter(find.descendant(of: nav, matching: find.byKey(const Key('feed_tab_subscriptions')))).dx;
      expect(channelsDx, greaterThan(homeDx));
      expect(channelsDx, lessThan(subsDx));

      // Open Channels tab and verify cards + badges.
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(proxy.channelsCalls, 1);
      expect(find.byKey(const Key('phone_channels_list')), findsOneWidget);
      expect(find.byKey(const Key('watched_channel_$chOne')), findsOneWidget);
      expect(find.byKey(const Key('watched_channel_$chTwo')), findsOneWidget);
      expect(find.byKey(const Key('watched_channel_$chThree')), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);
      expect(find.text('2 NEW'), findsOneWidget);

      // Switching away and back reuses cached channels without refetching.
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(proxy.channelsCalls, 1);

      // Explicit refresh refetches.
      await tester.tap(find.byKey(const Key('feed_refresh_button')));
      await tester.pumpAndSettle();
      expect(proxy.channelsCalls, 2);

      // Tapping channel card opens ChannelScreen; returning silently reloads Channels tab.
      proxy.channelsToReturn = sampleChannels(firstHasNew: false);
      await tester.tap(find.byKey(const Key('watched_channel_$chOne')));
      await tester.pumpAndSettle();
      expect(find.byType(ChannelScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(proxy.channelsCalls, 3);
      expect(find.text('NEW'), findsNothing);
      expect(find.text('2 NEW'), findsOneWidget);
    });

    testWidgets('TV places Channels next to Home in rail, renders grid, and opens ChannelScreen on OK',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _FakeProxyClient(
        channelsToReturn: sampleChannels(),
        channelVideosToReturn: sampleChannelVideos(),
      );
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: _FakeSettingsService(),
            updateService: _createNoopUpdateService(),
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      final rail = find.byKey(const Key('tv_nav_rail'));
      expect(rail, findsOneWidget);
      final homeDy = tester.getCenter(find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_home')))).dy;
      final channelsDy =
          tester.getCenter(find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_channels')))).dy;
      final subsDy =
          tester.getCenter(find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_subscriptions')))).dy;
      expect(channelsDy, greaterThan(homeDy));
      expect(channelsDy, lessThan(subsDy));

      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_channels_grid')), findsOneWidget);
      expect(find.byKey(const Key('watched_channel_$chOne')), findsOneWidget);
      expect(find.text('NEW'), findsOneWidget);
      expect(find.text('2 NEW'), findsOneWidget);

      // Focus channel card and press Select/OK.
      final cardFocus = tester.widget<Focus>(
        find.descendant(
          of: find.byKey(const Key('watched_channel_$chOne')),
          matching: find.byType(Focus),
        ).first,
      );
      cardFocus.focusNode!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(find.byType(ChannelScreen), findsOneWidget);
    });

    testWidgets('Channels tab shows empty state and recovers from error via Retry', (tester) async {
      final proxy = _FakeProxyClient(
        channelsToReturn: const [],
        channelVideosToReturn: sampleChannelVideos(),
      )..channelsError = const ProxyHttpException(503, 'server unavailable');
      addTearDown(proxy.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: _FakeSettingsService(),
            updateService: _createNoopUpdateService(),
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(find.text('Unable to load channels'), findsOneWidget);

      proxy.channelsError = null;
      await tester.tap(find.byKey(const Key('feed_retry_button')));
      await tester.pumpAndSettle();
      expect(find.text('No watched channels yet.'), findsOneWidget);
    });
  });
}
