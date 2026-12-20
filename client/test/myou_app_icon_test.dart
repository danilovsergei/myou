import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/myou_app_icon.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeBrandIconProxyClient extends ProxyClient {
  _FakeBrandIconProxyClient()
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    return const [
      RecommendedVideo(
        id: 'v1',
        title: 'Sample Video',
        channel: 'Creator',
        thumbnailUrl: '',
        durationSeconds: 120,
        durationText: '2:00',
      ),
    ];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('MyouAppIcon renders sized CustomPaint cleanly', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: MyouAppIcon(key: Key('custom_myou_icon'), size: 40),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final box = tester.getSize(find.byKey(const Key('custom_myou_icon')));
    expect(box, const Size(40, 40));
    expect(
      find.descendant(
        of: find.byKey(const Key('custom_myou_icon')),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
  });

  testWidgets('FeedScreen uses MyouAppIcon instead of YouTube-like play_arrow badge cleanly at 360x800', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final client = _FakeBrandIconProxyClient();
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
    expect(find.byKey(const Key('feed_app_icon')), findsOneWidget);
    expect(find.byType(MyouAppIcon), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow), findsNothing);
    expect(find.text('Myou'), findsOneWidget);
  });
}
