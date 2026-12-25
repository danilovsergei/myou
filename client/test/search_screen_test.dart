import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/services/voice_input_service.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/fake_voice_platform_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FeedScreen top search button & SearchScreen inline search field', () {
    testWidgets(
      'FeedScreen displays top search button cleanly on narrow 360x800 phone width and opens SearchScreen without Dialog',
      (tester) async {
        tester.view.physicalSize = const Size(360, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        final client = FakeProxyClient(
          onRecommendations: (_, _) async => [
            const RecommendedVideo(
              id: 'feed1',
              title: 'Home Feed Video',
              channel: 'Home Channel',
              thumbnailUrl: '',
              durationSeconds: 120,
              durationText: '2:00',
            ),
          ],
        );
        addTearDown(client.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(find.byKey(const Key('feed_search_button')), findsOneWidget);

        await tester.tap(find.byKey(const Key('feed_search_button')));
        await tester.pumpAndSettle();

        expect(find.byType(SearchScreen), findsOneWidget);
        expect(find.byKey(const Key('search_query_field')), findsOneWidget);
        expect(find.byType(Dialog), findsNothing);
        expect(find.byType(AlertDialog), findsNothing);

        final field = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
        expect(field.autofocus, isTrue);
        expect(field.focusNode?.hasFocus, isTrue);
      },
    );

    testWidgets('SearchScreen submits query, renders results with dates, and calls onSelectVideo', (
      tester,
    ) async {
      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      String? searchedQuery;
      RecommendedVideo? selected;

      final client = FakeProxyClient(
        onSearch: (query, limit, refresh) async {
          searchedQuery = query;
          return SearchResults(
            videos: [
              RecommendedVideo(
                id: 's1',
                title: 'Flutter Search Result',
                channel: 'Flutter Channel',
                channelId: 'UC_F',
                thumbnailUrl: '',
                durationSeconds: 300,
                durationText: '5:00',
                uploadTimestamp: twoDaysAgo,
              ),
            ],
          );
        },
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: false, onSelectVideo: (v) => selected = v),
        ),
      );
      expect(find.textContaining('Search YouTube'), findsWidgets);

      await tester.enterText(find.byKey(const Key('search_query_field')), 'flutter animation');
      await tester.pump();
      expect(find.byKey(const Key('search_clear_button')), findsOneWidget);

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(searchedQuery, 'flutter animation');
      expect(find.text('Flutter Search Result'), findsOneWidget);
      expect(find.text('Flutter Channel'), findsOneWidget);
      expect(find.text(' • 2 days ago'), findsOneWidget);

      await tester.tap(find.text('Flutter Search Result'));
      await tester.pump();
      expect(selected?.id, 's1');
    });

    testWidgets('SearchScreen clear button resets input and blank submit is a no-op', (
      tester,
    ) async {
      var searchCalls = 0;
      final client = FakeProxyClient(
        onSearch: (_, _, _) async {
          searchCalls++;
          return const SearchResults(videos: []);
        },
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.enterText(find.byKey(const Key('search_query_field')), 'flutter animation');
      await tester.pump();

      await tester.tap(find.byKey(const Key('search_clear_button')));
      await tester.pump();
      final textField = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
      expect(textField.controller?.text ?? '', '');

      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(searchCalls, 0);
    });

    testWidgets('SearchScreen drops stale out-of-order search responses', (tester) async {
      final firstCompleter = Completer<SearchResults>();
      final secondCompleter = Completer<SearchResults>();
      int call = 0;

      final client = FakeProxyClient(
        onSearch: (query, _, _) => ++call == 1 ? firstCompleter.future : secondCompleter.future,
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'first query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await tester.enterText(find.byKey(const Key('search_query_field')), 'second query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      secondCompleter.complete(
        const SearchResults(
          videos: [
            RecommendedVideo(
              id: 'newer',
              title: 'Newer Search Video',
              channel: 'Chan 2',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      firstCompleter.complete(
        const SearchResults(
          videos: [
            RecommendedVideo(
              id: 'stale',
              title: 'Stale Search Video',
              channel: 'Chan 1',
              thumbnailUrl: '',
              durationSeconds: 60,
              durationText: '1:00',
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Newer Search Video'), findsOneWidget);
      expect(find.text('Stale Search Video'), findsNothing);
    });

    testWidgets('SearchScreen shows error, recovers via retry, and displays empty message', (
      tester,
    ) async {
      var call = 0;
      final client = FakeProxyClient(
        onSearch: (_, _, _) => ++call == 1
            ? Future.error(Exception('Temporary proxy outage'))
            : Future.value(const SearchResults()),
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'no results query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.textContaining('Temporary proxy outage'), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_retry_button')));
      await tester.pumpAndSettle();
      expect(find.text('No results found for "no results query".'), findsOneWidget);
    });

    testWidgets('SearchScreen keeps existing results and shows SnackBar if refresh fails', (
      tester,
    ) async {
      int attempt = 0;
      final client = FakeProxyClient(
        onSearch: (_, _, _) async {
          attempt++;
          if (attempt == 1) {
            return const SearchResults(
              videos: [
                RecommendedVideo(
                  id: 'existing_1',
                  title: 'Loaded Video',
                  channel: 'Creator',
                  thumbnailUrl: '',
                  durationSeconds: 90,
                  durationText: '1:30',
                ),
              ],
            );
          }
          throw Exception('Refresh failed');
        },
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'keep results');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Loaded Video'), findsOneWidget);

      unawaited(tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show());
      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }

      expect(attempt, 2);
      expect(find.text('Loaded Video'), findsOneWidget);
      expect(find.textContaining('Refresh failed'), findsOneWidget);
    });

    testWidgets('SearchScreen TV mode at 960x540 renders search_tv_grid without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      final client = FakeProxyClient(
        onSearch: (_, _, _) async => SearchResults(
          videos: [
            RecommendedVideo(
              id: 'tv_s1',
              title: 'Two Line Search Video Title Verified At Standard 960x540 Android TV Viewport',
              channel: 'TV Creator',
              thumbnailUrl: '',
              durationSeconds: 180,
              durationText: '3:00',
              uploadTimestamp: twoDaysAgo,
            ),
          ],
        ),
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: client, isTv: true, onSelectVideo: (_) {}),
        ),
      );

      await tester.tap(find.byKey(const Key('search_query_button')));
      await tester.pump();
      await tester.enterText(find.byKey(const Key('search_query_field')), 'tv test');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('search_tv_grid')), findsOneWidget);
      expect(find.text('TV Creator'), findsOneWidget);
      expect(find.text(' • 2 days ago'), findsOneWidget);
    });

    testWidgets('backgrounded SearchScreen ignores voice key press while obscured', (tester) async {
      final client = FakeProxyClient();
      final bridge = FakeVoicePlatformBridge();
      final voiceService = VoiceInputService(proxyClient: client, bridge: bridge);
      addTearDown(client.dispose);
      addTearDown(voiceService.dispose);
      final navKey = GlobalKey<NavigatorState>();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: SearchScreen(
            proxyClient: client,
            voiceInputService: voiceService,
            isTv: true,
            onSelectVideo: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      unawaited(
        navKey.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => const Scaffold(body: Text('Overlay'))),
        ),
      );
      await tester.pumpAndSettle();
      expect(bridge.voiceKeyEnabledCalls.last, isFalse);

      bridge.onVoiceKeyPressed?.call();
      await tester.pump();
      expect(bridge.startCalls, 0);

      navKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(bridge.voiceKeyEnabledCalls.last, isTrue);
    });
  });
}
