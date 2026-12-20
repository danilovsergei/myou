import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/diagnostics_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:myou_client/ui/update_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeFeedProxyClient extends ProxyClient {
  List<RecommendedVideo> videosToReturn = [];
  Object? errorToThrow;
  int fetchCalls = 0;

  _FakeFeedProxyClient() : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({int limit = 30, bool refresh = false}) async {
    fetchCalls++;
    if (errorToThrow != null) throw errorToThrow!;
    return videosToReturn;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  const sampleVideos = [
    RecommendedVideo(
      id: 'v1',
      title: 'First Video Title',
      channel: 'Channel One',
      thumbnailUrl: '',
      durationSeconds: 125,
      durationText: '2:05',
    ),
    RecommendedVideo(
      id: 'v2',
      title: 'Second Video Title',
      channel: 'Channel Two',
      thumbnailUrl: '',
      durationSeconds: 45,
      durationText: '0:45',
    ),
  ];

  testWidgets('Phone mode renders YouTube-style vertical list and calls onSelectVideo on tap', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: client,
          isTv: false,
          onSelectVideo: (v) => selected = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('phone_feed_list')), findsOneWidget);
    expect(find.byKey(const Key('tv_feed_grid')), findsNothing);
    expect(find.text('First Video Title'), findsOneWidget);
    expect(find.text('Channel One'), findsOneWidget);
    expect(find.text('2:05'), findsOneWidget);
    expect(find.text('Second Video Title'), findsOneWidget);

    await tester.tap(find.text('First Video Title'));
    await tester.pump();
    expect(selected?.id, 'v1');
  });

  testWidgets('TV mode renders focusable GridView with TvFocusable cards', (tester) async {
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
    RecommendedVideo? selected;

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: client,
          isTv: true,
          onSelectVideo: (v) => selected = v,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('tv_feed_grid')), findsOneWidget);
    expect(find.byType(TvFocusable), findsAtLeastNWidgets(2));
    expect(find.text('First Video Title'), findsOneWidget);

    await tester.tap(find.text('Second Video Title'));
    await tester.pump();
    expect(selected?.id, 'v2');
  });

  testWidgets('Error state displays Retry and Server Settings actions', (tester) async {
    final client = _FakeFeedProxyClient()..errorToThrow = Exception('Connection refused');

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

    expect(find.textContaining('Connection refused'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Server Settings'), findsOneWidget);

    client.errorToThrow = null;
    client.videosToReturn = sampleVideos;
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('First Video Title'), findsOneWidget);
  });

  testWidgets('Refresh failure when feed is already populated surfaces SnackBar error', (tester) async {
    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;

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

    client.errorToThrow = Exception('Proxy offline');
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();

    expect(find.text('First Video Title'), findsOneWidget);
    expect(find.textContaining('Proxy offline'), findsOneWidget);
  });

  testWidgets('Shows clickable update banner when update is available and opens UpdateScreen on tap', (tester) async {
    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
    final fakeUpdate = _FakeFeedUpdateService(
      AppUpdateInfo(
        currentDetails: const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1797574000',
          gitCommit: '27f0ca8',
          formattedBuildTime: 'Dec 17, 22:45',
        ),
        latestVersionDisplay: 'v1.0.0 (Built Dec 17, 23:10 • #def5678)',
        latestBuildNumber: '1797575500',
        latestCommit: 'def5678',
        apkName: 'myou-arm64.apk',
        sizeBytes: 51 * 1024 * 1024,
        hasUpdate: true,
        downloadUrl: 'http://192.168.31.49:8090/download/myou-arm64.apk',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: client,
          updateService: fakeUpdate,
          isTv: false,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('feed_update_banner')), findsOneWidget);
    expect(find.textContaining('Update available'), findsOneWidget);

    await tester.tap(find.byKey(const Key('feed_update_banner')));
    await tester.pumpAndSettle();

    expect(find.byType(UpdateScreen), findsOneWidget);
    expect(find.byKey(const Key('update_install_button')), findsOneWidget);
  });

  testWidgets('Hides update banner when up to date while AppBar Updates icon still opens UpdateScreen', (tester) async {
    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
    final fakeUpdate = _FakeFeedUpdateService(
      AppUpdateInfo(
        currentDetails: const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1797574000',
          formattedBuildTime: 'Dec 17, 22:45',
        ),
        latestVersionDisplay: 'v1.0.0 (Built Dec 17, 22:45)',
        latestBuildNumber: '1797574000',
        apkName: 'myou-arm64.apk',
        sizeBytes: 51 * 1024 * 1024,
        hasUpdate: false,
        downloadUrl: 'http://192.168.31.49:8090/download/myou-arm64.apk',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: client,
          updateService: fakeUpdate,
          isTv: false,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('feed_update_banner')), findsNothing);
    expect(find.byKey(const Key('feed_updates_button')), findsOneWidget);

    await tester.tap(find.byKey(const Key('feed_updates_button')));
    await tester.pumpAndSettle();

    expect(find.byType(UpdateScreen), findsOneWidget);
  });

  testWidgets('Clears stale update banner when subsequent silent check fails', (tester) async {
    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
    final fakeUpdate = _FakeFeedUpdateService(
      AppUpdateInfo(
        currentDetails: const AppVersionDetails(
          versionName: '1.0.0',
          buildNumber: '1797574000',
          formattedBuildTime: 'Dec 17, 22:45',
        ),
        latestVersionDisplay: 'v1.0.0 (Built Dec 17, 23:10)',
        latestBuildNumber: '1797575500',
        apkName: 'myou-arm64.apk',
        sizeBytes: 51 * 1024 * 1024,
        hasUpdate: true,
        downloadUrl: 'http://192.168.31.49:8090/download/myou-arm64.apk',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: FeedScreen(
          proxyClient: client,
          updateService: fakeUpdate,
          isTv: false,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('feed_update_banner')), findsOneWidget);

    // Simulate returning from UpdateScreen when server now 404s
    fakeUpdate.errorToThrow = const ProxyHttpException(404, 'No APK');
    await tester.tap(find.byKey(const Key('feed_updates_button')));
    await tester.pumpAndSettle();
    Navigator.of(tester.element(find.byType(UpdateScreen))).pop();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('feed_update_banner')), findsNothing);
  });

  testWidgets('FeedScreen Logs button opens DiagnosticsScreen', (tester) async {
    final client = _FakeFeedProxyClient()..videosToReturn = sampleVideos;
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

    await tester.tap(find.byKey(const Key('feed_logs_button')));
    await tester.pumpAndSettle();
    expect(find.byType(DiagnosticsScreen), findsOneWidget);
  });
}

class _FakeFeedUpdateService extends AppUpdateService {
  final AppUpdateInfo info;
  Object? errorToThrow;

  _FakeFeedUpdateService(this.info)
      : super(httpClient: MockClient((_) async => http.Response('{}', 200)));

  @override
  Future<AppUpdateInfo> checkForUpdates(String baseUrl) async {
    if (errorToThrow != null) throw errorToThrow!;
    return info;
  }
}
