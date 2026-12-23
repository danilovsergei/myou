import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SearchChannel model and ProxyClient.search', () {
    test('parses JSON and formats subscriber counts', () {
      final chM = SearchChannel.fromJson({
        'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
        'name': 'Pongfinity',
        'avatarUrl': '//yt3.googleusercontent.com/ytc/avatar.jpg',
        'handle': '@Pongfinity',
        'subscriberCount': 4770000,
        'description': 'Table tennis team',
      });
      expect(chM.channelId, 'UCcILXXthGExGeKAQLAIUaFQ');
      expect(chM.name, 'Pongfinity');
      expect(chM.avatarUrl, 'https://yt3.googleusercontent.com/ytc/avatar.jpg');
      expect(chM.handle, '@Pongfinity');
      expect(chM.description, 'Table tennis team');
      expect(chM.formattedSubscriberCount, '4.8M subscribers');

      expect(
        SearchChannel.fromJson({
          'channelId': 'UC_R',
          'name': 'Rounding',
          'subscriberCount': 999950,
        }).formattedSubscriberCount,
        '1M subscribers',
      );
      expect(
        SearchChannel.fromJson({
          'channelId': 'UC_1',
          'name': 'Single',
          'subscriberCount': 1,
        }).formattedSubscriberCount,
        '1 subscriber',
      );

      expect(
        SearchChannel.fromJson({
          'channelId': 'UC_K',
          'name': 'Small K',
          'subscriberCount': 12500,
        }).formattedSubscriberCount,
        '12.5K subscribers',
      );
      expect(
        SearchChannel.fromJson({
          'channelId': 'UC_S',
          'name': 'Tiny',
          'subscriberCount': 850,
        }).formattedSubscriberCount,
        '850 subscribers',
      );
      expect(
        SearchChannel.fromJson({
          'channelId': 'UC_N',
          'name': 'Unknown',
        }).formattedSubscriberCount,
        '',
      );
    });

    test('ProxyClient.search parses both channels and videos and caches channelsForSearch', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/api/search');
        return http.Response(
          jsonEncode({
            'query': 'Pongfinity',
            'channels': [
              {
                'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
                'name': 'Pongfinity',
                'avatarUrl': '',
                'handle': '@Pongfinity',
                'subscriberCount': 4770000,
              },
            ],
            'videos': [
              {
                'id': 'MhiTtP20I8Q',
                'title': 'First Racket Guide',
                'channel': 'Pongfinity',
                'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
                'thumbnailUrl': '',
                'durationSeconds': 612,
                'durationText': '10:12',
              },
            ],
          }),
          200,
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
      final results = await client.search('Pongfinity');
      expect(results.channels, hasLength(1));
      expect(results.channels.single.channelId, 'UCcILXXthGExGeKAQLAIUaFQ');
      expect(results.videos, hasLength(1));
      expect(results.videos.single.id, 'MhiTtP20I8Q');

      final cached = client.channelsForSearch('  pongfinity  ');
      expect(cached, hasLength(1));
      expect(cached.single.name, 'Pongfinity');
      expect(client.channelsForSearch('unknown'), isEmpty);

      // Blank query returns empty without hitting network.
      final blank = await client.search('   ');
      expect(blank.channels, isEmpty);
      expect(blank.videos, isEmpty);

      // 16-entry cache bound evicts oldest query.
      for (var i = 0; i < 16; i++) {
        await client.search('query_$i');
      }
      expect(client.channelsForSearch('pongfinity'), isEmpty);

      // Changing baseUrl clears cached search channels.
      await client.setBaseUrl('http://127.0.0.1:8091');
      expect(client.channelsForSearch('query_15'), isEmpty);
    });
  });

  group('SearchScreen channel cards (Phone and TV)', () {
    ProxyClient buildMockProxy({
      required List<Map<String, dynamic>> channels,
      required List<Map<String, dynamic>> videos,
      List<String>? requestedPaths,
    }) {
      return ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((request) async {
          requestedPaths?.add(request.url.path);
          if (request.url.path == '/api/search') {
            return http.Response(
              jsonEncode({'query': 'Pongfinity', 'channels': channels, 'videos': videos}),
              200,
            );
          }
          if (request.url.path == '/api/channel/UCcILXXthGExGeKAQLAIUaFQ/videos') {
            return http.Response(
              jsonEncode({
                'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
                'channelName': 'Pongfinity',
                'avatarUrl': '',
                'videos': [
                  {
                    'id': 'ch_vid_1',
                    'title': 'Channel Upload One',
                    'channel': 'Pongfinity',
                    'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
                    'thumbnailUrl': '',
                    'durationSeconds': 300,
                    'durationText': '5:00',
                  },
                ],
              }),
              200,
            );
          }
          return http.Response('{}', 200);
        }),
      );
    }

    testWidgets('Phone mode renders channel card and tapping it opens ChannelScreen without calling onSelectVideo', (tester) async {
      final requestedPaths = <String>[];
      RecommendedVideo? playedVideo;
      final proxy = buildMockProxy(
        requestedPaths: requestedPaths,
        channels: [
          {
            'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
            'name': 'Pongfinity',
            'avatarUrl': '',
            'handle': '@Pongfinity',
            'subscriberCount': 4770000,
          },
        ],
        videos: const [],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: SearchScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => playedVideo = v,
          ),
        ),
      );

      await tester.enterText(find.byKey(const Key('search_query_field')), 'Pongfinity');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      final channelCard = find.byKey(const Key('search_channel_UCcILXXthGExGeKAQLAIUaFQ'));
      expect(channelCard, findsOneWidget);
      expect(find.text('Pongfinity'), findsWidgets);
      expect(find.text('@Pongfinity • 4.8M subscribers'), findsOneWidget);
      expect(find.text('CHANNEL'), findsOneWidget);

      await tester.tap(channelCard);
      await tester.pumpAndSettle();

      expect(playedVideo, isNull);
      expect(find.byType(ChannelScreen), findsOneWidget);
      expect(find.text('Channel Upload One'), findsOneWidget);
      expect(requestedPaths, contains('/api/channel/UCcILXXthGExGeKAQLAIUaFQ/videos'));
    });

    testWidgets('TV mode focuses channel card on Down, returns to search pill on Up, and opens ChannelScreen on OK', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      RecommendedVideo? playedVideo;
      final proxy = buildMockProxy(
        channels: [
          {
            'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
            'name': 'Pongfinity',
            'avatarUrl': '',
            'handle': '@Pongfinity',
            'subscriberCount': 4770000,
          },
        ],
        videos: [
          {
            'id': 'MhiTtP20I8Q',
            'title': 'First Racket Guide',
            'channel': 'Pongfinity',
            'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
            'thumbnailUrl': '',
            'durationSeconds': 612,
            'durationText': '10:12',
          },
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: SearchScreen(
            proxyClient: proxy,
            isTv: true,
            onSelectVideo: (v) => playedVideo = v,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Short OK on search pill -> enter text -> submit
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('search_query_field')), 'Pongfinity');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();

      final channelCard = find.byKey(const Key('search_channel_UCcILXXthGExGeKAQLAIUaFQ'));
      expect(channelCard, findsOneWidget);
      expect(find.text('First Racket Guide'), findsOneWidget);

      // Down from search pill focuses channel card; Down again focuses first video card.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_first_result');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, isNot('search_first_result'));
      expect(FocusManager.instance.primaryFocus?.debugLabel, isNot('search_query_button'));

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_first_result');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');

      // Down -> short OK opens ChannelScreen
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(playedVideo, isNull);
      expect(find.byType(ChannelScreen), findsOneWidget);
      expect(find.text('Channel Upload One'), findsOneWidget);
    });

    testWidgets('TV mode switches from channels query to video-only query and keeps first-video focus handoff', (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final proxy = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((request) async {
          final q = request.url.queryParameters['q'] ?? '';
          if (q == 'Pongfinity') {
            return http.Response(
              jsonEncode({
                'query': q,
                'channels': [
                  {
                    'channelId': 'UCcILXXthGExGeKAQLAIUaFQ',
                    'name': 'Pongfinity',
                  },
                ],
                'videos': const [],
              }),
              200,
            );
          }
          return http.Response(
            jsonEncode({
              'query': q,
              'channels': const [],
              'videos': [
                {
                  'id': 'vid_only_1',
                  'title': 'Only Video Result',
                  'channel': 'Some Chan',
                  'thumbnailUrl': '',
                  'durationSeconds': 120,
                  'durationText': '2:00',
                },
              ],
            }),
            200,
          );
        }),
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: SearchScreen(proxyClient: proxy, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('search_query_field')), 'Pongfinity');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search_channel_UCcILXXthGExGeKAQLAIUaFQ')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('search_query_field')), 'just videos');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search_channel_UCcILXXthGExGeKAQLAIUaFQ')), findsNothing);
      expect(find.text('Only Video Result'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_first_result');
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'search_query_button');
    });
  });
}
