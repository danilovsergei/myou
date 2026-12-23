import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeSearchProxyClient extends ProxyClient {
  List<RecommendedVideo> feedVideos = const [];
  Future<List<RecommendedVideo>> Function(String query, int limit, bool refresh)? onSearch;
  Object? errorToThrow;

  _FakeSearchProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async {
    return feedVideos;
  }

  @override
  Future<List<RecommendedVideo>> searchVideos(
    String query, {
    int limit = 30,
    bool refresh = false,
  }) async {
    final handler = onSearch;
    if (handler != null) {
      return handler(query, limit, refresh);
    }
    if (errorToThrow != null) throw errorToThrow!;
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient.searchVideos', () {
    test('requests /api/search with encoded query, handles blank query, and throws on HTTP error', () async {
      final requestedUris = <Uri>[];
      final mockClient = MockClient((request) async {
        requestedUris.add(request.url);
        if (request.url.queryParameters['q'] == 'fail') {
          return http.Response(jsonEncode({'error': 'yt-dlp failed'}), 500);
        }
        return http.Response(
          jsonEncode({
            'query': 'flutter tutorial',
            'videos': [
              {
                'id': 'vid_search_1',
                'title': 'Flutter Crash Course',
                'channel': 'Fireship',
                'channelId': 'UCsBj',
                'thumbnailUrl': '',
                'durationSeconds': 600,
                'durationText': '10:00',
                'uploadTimestamp': 1797465600,
                'uploadDate': '20261217',
              },
            ],
          }),
          200,
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);

      expect(await client.searchVideos('   '), isEmpty);
      expect(requestedUris, isEmpty);

      final results = await client.searchVideos('  flutter tutorial  ', limit: 12, refresh: true);
      expect(results, hasLength(1));
      expect(results.first.id, 'vid_search_1');
      expect(results.first.uploadTimestamp, 1797465600);
      expect(requestedUris.single.path, '/api/search');
      expect(requestedUris.single.queryParameters['q'], 'flutter tutorial');
      expect(requestedUris.single.queryParameters['limit'], '12');
      expect(requestedUris.single.queryParameters['refresh'], '1');

      await expectLater(
        () => client.searchVideos('fail'),
        throwsA(
          isA<ProxyHttpException>()
              .having((e) => e.statusCode, 'statusCode', 500)
              .having((e) => e.message, 'message', 'yt-dlp failed'),
        ),
      );
    });
  });

  group('FeedScreen top search button & SearchScreen inline search field', () {
    testWidgets('FeedScreen displays top search button cleanly on narrow 360x800 phone width and opens SearchScreen without Dialog', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final client = _FakeSearchProxyClient()
        ..feedVideos = [
          const RecommendedVideo(
            id: 'feed1',
            title: 'Home Feed Video',
            channel: 'Home Channel',
            thumbnailUrl: '',
            durationSeconds: 120,
            durationText: '2:00',
          ),
        ];

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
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
    });

    testWidgets('SearchScreen searches on enter/submit, renders results + dates, clears query, and calls onSelectVideo', (tester) async {
      final twoDaysAgo = DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      String? searchedQuery;
      RecommendedVideo? selected;

      final client = _FakeSearchProxyClient()
        ..onSearch = (query, limit, refresh) async {
          searchedQuery = query;
          return [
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
          ];
        };

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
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

      await tester.tap(find.byKey(const Key('search_clear_button')));
      await tester.pump();
      final textField = tester.widget<TextField>(find.byKey(const Key('search_query_field')));
      expect(textField.controller?.text ?? '', '');

      // Submitting a blank query is a no-op.
      final callsBefore = searchedQuery;
      searchedQuery = null;
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      expect(searchedQuery, isNull);
      expect(callsBefore, 'flutter animation');
    });

    testWidgets('SearchScreen shows empty message, error + retry recovery, and drops stale responses', (tester) async {
      final firstCompleter = Completer<List<RecommendedVideo>>();
      final secondCompleter = Completer<List<RecommendedVideo>>();
      int call = 0;

      final client = _FakeSearchProxyClient()
        ..onSearch = (query, _, _) {
          call++;
          if (call == 1) return firstCompleter.future;
          if (call == 2) return secondCompleter.future;
          if (call == 3) return Future.error(Exception('Temporary proxy outage'));
          return Future.value(const []);
        };

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );

      // Race two queries: first completes AFTER second -> first must be ignored.
      await tester.enterText(find.byKey(const Key('search_query_field')), 'first query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      await tester.enterText(find.byKey(const Key('search_query_field')), 'second query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();

      secondCompleter.complete(const [
        RecommendedVideo(
          id: 'newer',
          title: 'Newer Search Video',
          channel: 'Chan 2',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      await tester.pumpAndSettle();

      firstCompleter.complete(const [
        RecommendedVideo(
          id: 'stale',
          title: 'Stale Search Video',
          channel: 'Chan 1',
          thumbnailUrl: '',
          durationSeconds: 60,
          durationText: '1:00',
        ),
      ]);
      await tester.pumpAndSettle();

      expect(find.text('Newer Search Video'), findsOneWidget);
      expect(find.text('Stale Search Video'), findsNothing);

      // Trigger error on a new query -> surfaces error & Retry leads to empty message.
      await tester.enterText(find.byKey(const Key('search_query_field')), 'no results query');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      expect(find.textContaining('Temporary proxy outage'), findsOneWidget);
      expect(find.byKey(const Key('search_retry_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('search_retry_button')));
      await tester.pumpAndSettle();

      expect(find.text('No videos found for "no results query".'), findsOneWidget);
    });

    testWidgets('SearchScreen keeps existing results and shows SnackBar if refresh fails', (tester) async {
      int attempt = 0;
      final client = _FakeSearchProxyClient()
        ..onSearch = (_, _, _) async {
          attempt++;
          if (attempt == 1) {
            return const [
              RecommendedVideo(
                id: 'existing_1',
                title: 'Loaded Video',
                channel: 'Creator',
                thumbnailUrl: '',
                durationSeconds: 90,
                durationText: '1:30',
              ),
            ];
          }
          throw Exception('Refresh failed');
        };

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: client,
            isTv: false,
            onSelectVideo: (_) {},
          ),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'keep results');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.text('Loaded Video'), findsOneWidget);

      tester.state<RefreshIndicatorState>(find.byType(RefreshIndicator)).show();
      for (int i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }

      expect(attempt, 2);
      expect(find.text('Loaded Video'), findsOneWidget);
      expect(find.textContaining('Refresh failed'), findsOneWidget);
    });

    testWidgets('SearchScreen TV mode at 960x540 renders search_tv_grid without overflow', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() => tester.view.resetPhysicalSize());

      final twoDaysAgo = DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      final client = _FakeSearchProxyClient()
        ..onSearch = (_, _, _) async => [
              RecommendedVideo(
                id: 'tv_s1',
                title: 'Two Line Search Video Title Verified At Standard 960x540 Android TV Viewport',
                channel: 'TV Creator',
                thumbnailUrl: '',
                durationSeconds: 180,
                durationText: '3:00',
                uploadTimestamp: twoDaysAgo,
              ),
            ];

      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(
            proxyClient: client,
            isTv: true,
            onSelectVideo: (_) {},
          ),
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
  });
}
