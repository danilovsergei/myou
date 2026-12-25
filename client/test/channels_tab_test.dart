import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'test_helpers/channel_fixtures.dart';
import 'test_helpers/fake_app_update_service.dart';
import 'test_helpers/fake_proxy_client.dart';

class _ChannelsTabProxyClient extends FakeProxyClient {
  int channelsCalls = 0;
  List<WatchedChannelSummary> channelsToReturn;
  final ChannelVideosData? channelVideosToReturn;
  final List<({String channelId, String name})> hideCalls = [];
  final List<List<String>> orderCalls = [];
  Exception? channelsError;
  Exception? hideError;
  Exception? orderError;

  _ChannelsTabProxyClient({required this.channelsToReturn, this.channelVideosToReturn});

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
    if (channelVideosToReturn != null) return channelVideosToReturn!;
    return super.fetchChannelVideos(channelId, limit: limit, refresh: refresh);
  }

  @override
  Future<void> hideWatchedChannel({required String channelId, required String name}) async {
    hideCalls.add((channelId: channelId, name: name));
    final err = hideError;
    if (err != null) throw err;
    channelsToReturn = channelsToReturn
        .where((c) => c.channelId != channelId && c.name != name)
        .toList();
  }

  @override
  Future<void> updatePinnedChannels(List<String> pinnedChannelIds) async {
    orderCalls.add(List<String>.from(pinnedChannelIds));
    final err = orderError;
    if (err != null) throw err;
    final pinnedSet = pinnedChannelIds.toSet();
    final byKey = {for (final c in channelsToReturn) c.stableKey: c};
    channelsToReturn = [
      for (final id in pinnedChannelIds)
        if (byKey.containsKey(id)) byKey[id]!.copyWith(isPinned: true),
      for (final c in channelsToReturn)
        if (!pinnedSet.contains(c.stableKey)) c.copyWith(isPinned: false),
    ];
  }
}

void main() {
  const chA = testChannelA;
  const chB = testChannelB;
  const chC = testChannelC;
  const chD = testChannelD;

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

    testWidgets(
      'Phone places Channels next to Home, caches tab, shows NEW pills, and reloads on return',
      (tester) async {
        final proxy = _ChannelsTabProxyClient(
          channelsToReturn: sampleChannels(),
          channelVideosToReturn: sampleChannelVideos(),
        );
        final settings = AppSettingsService();
        addTearDown(proxy.dispose);
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(
              proxyClient: proxy,
              settingsService: settings,
              updateService: FakeAppUpdateService.noop(),
              isTv: false,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Verify Channels tab button is right after Home inside phone_bottom_nav.
        final nav = find.byKey(const Key('phone_bottom_nav'));
        double tabDx(String id) =>
            tester.getCenter(find.descendant(of: nav, matching: find.byKey(Key(id)))).dx;
        expect(tabDx('feed_tab_channels'), greaterThan(tabDx('feed_tab_home')));
        expect(tabDx('feed_tab_channels'), lessThan(tabDx('feed_tab_subscriptions')));

        // Open Channels tab and verify cards + badges.
        await tester.tap(find.byKey(const Key('feed_tab_channels')));
        await tester.pumpAndSettle();
        expect(proxy.channelsCalls, 1);
        expect(find.text('NEW'), findsOneWidget);
        expect(find.text('2 NEW'), findsOneWidget);

        // Switching away and back reuses cache; explicit refresh refetches.
        await tester.tap(find.byKey(const Key('feed_tab_home')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('feed_tab_channels')));
        await tester.pumpAndSettle();
        expect(proxy.channelsCalls, 1);
        await tester.tap(find.byKey(const Key('feed_refresh_button')));
        await tester.pumpAndSettle();
        expect(proxy.channelsCalls, 2);

        // Returning from ChannelScreen silently reloads Channels tab.
        proxy.channelsToReturn = sampleChannels(firstHasNew: false);
        await tester.tap(find.byKey(const Key('watched_channel_$chOne')));
        await tester.pumpAndSettle();
        expect(find.byType(ChannelScreen), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(proxy.channelsCalls, 3);
        expect(find.text('NEW'), findsNothing);
      },
    );

    testWidgets(
      'TV places Channels next to Home in rail, renders grid, and opens ChannelScreen on OK',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final proxy = _ChannelsTabProxyClient(
          channelsToReturn: sampleChannels(),
          channelVideosToReturn: sampleChannelVideos(),
        );
        final settings = AppSettingsService();
        addTearDown(proxy.dispose);
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(
              proxyClient: proxy,
              settingsService: settings,
              updateService: FakeAppUpdateService.noop(),
              isTv: true,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        final rail = find.byKey(const Key('tv_nav_rail'));
        expect(rail, findsOneWidget);
        final homeDy = tester
            .getCenter(find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_home'))))
            .dy;
        final channelsDy = tester
            .getCenter(
              find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_channels'))),
            )
            .dy;
        final subsDy = tester
            .getCenter(
              find.descendant(of: rail, matching: find.byKey(const Key('feed_tab_subscriptions'))),
            )
            .dy;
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
          find
              .descendant(
                of: find.byKey(const Key('watched_channel_$chOne')),
                matching: find.byType(Focus),
              )
              .first,
        );
        cardFocus.focusNode!.requestFocus();
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pumpAndSettle();
        expect(find.byType(ChannelScreen), findsOneWidget);
      },
    );

    testWidgets('Channels tab shows empty state and recovers from error via Retry', (tester) async {
      final proxy = _ChannelsTabProxyClient(
        channelsToReturn: const [],
        channelVideosToReturn: sampleChannelVideos(),
      )..channelsError = const ProxyHttpException(503, 'server unavailable');
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: settings,
            updateService: FakeAppUpdateService.noop(),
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

    Future<_ChannelsTabProxyClient> pumpPhoneChannelsTab(WidgetTester tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = _ChannelsTabProxyClient(channelsToReturn: sampleOrderedChannels());
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: settings,
            updateService: FakeAppUpdateService.noop(),
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return proxy;
    }

    testWidgets('Phone hides channels via button and left swipe at 360x800', (tester) async {
      final proxy = await pumpPhoneChannelsTab(tester);

      await tester.tap(find.byKey(const Key('channel_hide_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.single.channelId, chA);
      expect(find.byKey(const Key('watched_channel_$chA')), findsNothing);

      await tester.drag(find.byKey(const Key('watched_channel_$chD')), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.last.channelId, chD);
      expect(find.byKey(const Key('watched_channel_$chD')), findsNothing);
    });

    testWidgets('Phone reorders and unpins channels at 360x800', (tester) async {
      final proxy = await pumpPhoneChannelsTab(tester);

      final list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
      list.onReorder?.call(2, 0);
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chC]);
      expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);

      await tester.tap(find.byKey(const Key('channel_pin_$chC')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, isEmpty);
      expect(find.byKey(const Key('channel_pin_$chC')), findsNothing);
    });

    testWidgets('Phone rolls back reorder and hide errors with SnackBar', (tester) async {
      final proxy = await pumpPhoneChannelsTab(tester);

      proxy.orderError = const ProxyHttpException(500, 'order failed');
      final list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
      list.onReorder?.call(2, 0);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('channel_pin_$chC')), findsNothing);
      expect(find.textContaining('order failed'), findsOneWidget);
      proxy.orderError = null;

      proxy.hideError = const ProxyHttpException(500, 'disk error');
      await tester.tap(find.byKey(const Key('channel_hide_$chB')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('watched_channel_$chB')), findsOneWidget);
      expect(find.textContaining('disk error'), findsOneWidget);
    });

    testWidgets('TV manage mode pins, moves, and unpins channels at 1280x720', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final proxy = _ChannelsTabProxyClient(channelsToReturn: sampleOrderedChannels());
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: settings,
            updateService: FakeAppUpdateService.noop(),
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_channels_manage_toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_channel_pin_$chB')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB]);
      await tester.tap(find.byKey(const Key('tv_channel_pin_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB, chA]);
      await tester.tap(find.byKey(const Key('tv_channel_move_up_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chA, chB]);
      await tester.tap(find.byKey(const Key('tv_channel_move_down_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB, chA]);
      await tester.tap(find.byKey(const Key('tv_channel_pin_$chA')));
      await tester.pumpAndSettle();
      expect(proxy.orderCalls.last, [chB]);
    });

    testWidgets('TV manage mode hides channel and resets manage mode on tab switch', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final proxy = _ChannelsTabProxyClient(channelsToReturn: sampleOrderedChannels());
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: settings,
            updateService: FakeAppUpdateService.noop(),
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_channels_manage_toggle')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('tv_channel_hide_$chC')));
      await tester.pumpAndSettle();
      expect(proxy.hideCalls.last.channelId, chC);
      expect(find.byKey(const Key('watched_channel_$chC')), findsNothing);
      await tester.tap(find.byKey(const Key('feed_tab_home')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv_channel_hide_$chA')), findsNothing);
    });

    testWidgets(
      'Phone dragging 1st channel to top then 2nd right below keeps both pinned in order',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final proxy = _ChannelsTabProxyClient(channelsToReturn: sampleOrderedChannels());
        final settings = AppSettingsService();
        addTearDown(proxy.dispose);
        addTearDown(settings.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(
              proxyClient: proxy,
              settingsService: settings,
              updateService: FakeAppUpdateService.noop(),
              isTv: false,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('feed_tab_channels')));
        await tester.pumpAndSettle();

        // Drag Gamma (index 2) to top (index 0) -> pins [chC].
        var list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
        list.onReorder?.call(2, 0);
        await tester.pumpAndSettle();
        expect(proxy.orderCalls.last, [chC]);
        expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);

        // Drag Delta (index 3) right below Gamma (index 1) -> pins [chC, chD].
        list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
        list.onReorder?.call(3, 1);
        await tester.pumpAndSettle();
        expect(proxy.orderCalls.last, [chC, chD]);
        expect(find.byKey(const Key('channel_pin_$chC')), findsOneWidget);
        expect(find.byKey(const Key('channel_pin_$chD')), findsOneWidget);

        // Verify rendered order keeps both Gamma and Delta at the top.
        final gammaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chC'))).dy;
        final deltaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chD'))).dy;
        final alphaDy = tester.getTopLeft(find.byKey(const Key('watched_channel_$chA'))).dy;
        expect(gammaDy, lessThan(deltaDy));
        expect(deltaDy, lessThan(alphaDy));
      },
    );

    testWidgets('swipe-to-hide fast failure keeps row mounted cleanly and no-op drag skips POST', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final sample = [
        const WatchedChannelSummary(channelId: chA, name: 'Alpha Channel', watchCount: 20),
        const WatchedChannelSummary(channelId: chB, name: 'Beta Channel', watchCount: 10),
      ];
      final proxy = _ChannelsTabProxyClient(channelsToReturn: sample)
        ..hideError = const ProxyHttpException(500, 'swipe error');
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: proxy,
            settingsService: settings,
            updateService: FakeAppUpdateService.noop(),
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('feed_tab_channels')));
      await tester.pumpAndSettle();

      // No-op drag on item 0 must NOT pin or call POST /api/channels/order.
      final list = tester.widget<ReorderableListView>(find.byKey(const Key('phone_channels_list')));
      list.onReorder?.call(0, 0);
      list.onReorder?.call(0, 1);
      await tester.pumpAndSettle();
      expect(proxy.orderCalls, isEmpty);
      expect(find.byKey(const Key('channel_pin_$chA')), findsNothing);

      // Fast-failing swipe-to-hide animates back cleanly with zero framework exceptions.
      await tester.drag(find.byKey(const Key('watched_channel_$chA')), const Offset(-500, 0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('watched_channel_$chA')), findsOneWidget);
      expect(find.textContaining('swipe error'), findsOneWidget);
    });
  });
}
