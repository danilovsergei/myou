import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/services/app_settings_service.dart';
import 'package:myou_client/services/device_mode_service.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/settings_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/fake_app_update_service.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

class _SettingsTestProxyClient extends FakeProxyClient {
  int fetchCalls = 0;
  String? discoverResult;
  ResolvedStreamData? resolved;

  _SettingsTestProxyClient({required super.baseUrl, required super.httpClient});

  @override
  Future<String?> discoverOnLan({
    int udpPort = ProxyClient.defaultUdpDiscoveryPort,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (discoverResult != null) {
      await setBaseUrl(discoverResult!);
    }
    return discoverResult;
  }

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({
    int limit = 30,
    bool refresh = false,
  }) async {
    fetchCalls++;
    return const [
      RecommendedVideo(
        id: 'vid1',
        title: 'Sample Video',
        channel: 'Sample Channel',
        thumbnailUrl: '',
        durationSeconds: 120,
        durationText: '2:00',
      ),
    ];
  }

  @override
  Future<ResolvedStreamData> resolveVideo(String videoId, {bool refresh = false}) async {
    return resolved!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('SettingsScreen saves & tests proxy server URL and persists max resolution', (
    tester,
  ) async {
    final proxy = _SettingsTestProxyClient(
      baseUrl: 'http://192.0.2.10:8090',
      httpClient: MockClient((req) async {
        if (req.url.path == '/health') {
          return http.Response(jsonEncode({'status': 'ok'}), 200);
        }
        return http.Response('{}', 404);
      }),
    );
    final settings = AppSettingsService();
    addTearDown(proxy.dispose);
    addTearDown(settings.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: SettingsScreen(proxyClient: proxy, settingsService: settings, isTv: false),
      ),
    );
    await tester.pumpAndSettle();

    final fieldFinder = find.byKey(const Key('settings_server_url_field'));
    expect(tester.widget<TextField>(fieldFinder).controller?.text, 'http://192.0.2.10:8090');

    await tester.enterText(fieldFinder, '192.0.2.55');
    await tester.tap(find.byKey(const Key('settings_save_server_button')));
    await tester.pumpAndSettle();

    expect(proxy.baseUrl, 'http://192.0.2.55:8090');
    expect(proxy.isConnected, isTrue);
    expect(find.textContaining('Connected to http://192.0.2.55:8090'), findsOneWidget);

    expect(find.text('Wi-Fi Video Quality'), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_best')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_2160')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_1440')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_1080')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_720')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_480')), findsOneWidget);
    expect(find.byKey(const Key('settings_resolution_360')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('settings_resolution_720')),
        matching: find.text('Default'),
      ),
      findsOneWidget,
    );

    final res1080 = find.byKey(const Key('settings_resolution_1080'));
    await tester.ensureVisible(res1080);
    await tester.pumpAndSettle();
    await tester.tap(res1080);
    await tester.pumpAndSettle();
    expect(settings.wifiMaxVideoHeight, 1080);
    expect(settings.cellularMaxVideoHeight, 480);

    await tester.scrollUntilVisible(find.byKey(const Key('settings_cellular_resolution_360')), 200);
    await tester.pumpAndSettle();
    expect(find.text('Cellular Video Quality'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('settings_cellular_resolution_480')),
        matching: find.text('Default'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('settings_cellular_resolution_360')));
    await tester.pumpAndSettle();
    expect(settings.cellularMaxVideoHeight, 360);
    expect(settings.wifiMaxVideoHeight, 1080);
  });

  testWidgets(
    'SettingsScreen surfaces health error on failed Save & Test and updates URL via Auto-Discover',
    (tester) async {
      final proxy = _SettingsTestProxyClient(
        baseUrl: 'http://192.0.2.10:8090',
        httpClient: MockClient((_) async => http.Response('{}', 503)),
      )..discoverResult = 'http://192.0.2.99:8090';
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(proxyClient: proxy, settingsService: settings, isTv: false),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('settings_save_server_button')));
      await tester.pumpAndSettle();
      expect(proxy.isConnected, isFalse);
      expect(find.textContaining('Could not reach http://192.0.2.10:8090/health'), findsOneWidget);

      await tester.tap(find.byKey(const Key('settings_discover_button')));
      await tester.pumpAndSettle();
      expect(proxy.baseUrl, 'http://192.0.2.99:8090');
      expect(find.textContaining('Found proxy at http://192.0.2.99:8090'), findsOneWidget);
    },
  );

  testWidgets(
    'SettingsScreen TV mode supports D-pad navigation with TvFocusable buttons and resolutions',
    (tester) async {
      tester.view.physicalSize = const Size(1920, 1080);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final proxy = _SettingsTestProxyClient(
        baseUrl: 'http://192.0.2.10:8090',
        httpClient: MockClient((_) async => http.Response(jsonEncode({'status': 'ok'}), 200)),
      );
      final settings = AppSettingsService();
      addTearDown(proxy.dispose);
      addTearDown(settings.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: SettingsScreen(proxyClient: proxy, settingsService: settings, isTv: true),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(TvFocusable), findsAtLeastNWidgets(9));

      // Focus should land automatically on Auto-Discover; ArrowDown enters resolution list (Best available)
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(settings.wifiMaxVideoHeight, isNull);
    },
  );

  testWidgets(
    'FeedScreen removes inline proxy IP button, opens SettingsScreen, and skips refresh when server unchanged',
    (tester) async {
      final proxy = _SettingsTestProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((req) async {
          if (req.url.path == '/health') {
            return http.Response(jsonEncode({'status': 'ok'}), 200);
          }
          return http.Response('{}', 404);
        }),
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

      expect(find.text('127.0.0.1'), findsNothing);
      expect(find.byKey(const Key('feed_settings_button')), findsOneWidget);
      expect(proxy.fetchCalls, 1);

      // Changing only resolution without changing server should NOT refresh feed on back
      await tester.tap(find.byKey(const Key('feed_settings_button')));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byType(FeedScreen), findsOneWidget);
      expect(proxy.fetchCalls, 1);

      // Changing and saving server DOES trigger feed refresh on back
      await tester.tap(find.byKey(const Key('feed_settings_button')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('settings_server_url_field')), '192.0.2.8');
      await tester.tap(find.byKey(const Key('settings_save_server_button')));
      await tester.pumpAndSettle();

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(FeedScreen), findsOneWidget);
      expect(proxy.fetchCalls, 2);
    },
  );

  testWidgets(
    'PlayerScreen opens max 720p by default while keeping all resolutions in quality picker',
    (tester) async {
      final settings = AppSettingsService(initialMaxVideoHeight: 720);
      const resolved = ResolvedStreamData(
        youtubeId: 'vid123',
        isLive: false,
        durationSeconds: 120,
        videoStreams: [
          VideoStreamOption(
            height: 1080,
            formatId: '137',
            url: 'http://proxy/stream/vid123?itag=137',
          ),
          VideoStreamOption(
            height: 720,
            formatId: '136',
            url: 'http://proxy/stream/vid123?itag=136',
          ),
          VideoStreamOption(
            height: 480,
            formatId: '135',
            url: 'http://proxy/stream/vid123?itag=135',
          ),
        ],
        audioUrl: 'http://proxy/stream/vid123?itag=140',
      );
      final proxy = _SettingsTestProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      )..resolved = resolved;
      final backend = FakePlayerBackend();
      addTearDown(settings.dispose);
      addTearDown(proxy.dispose);
      addTearDown(backend.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: PlayerEnvironment(
            backendFactory: () => backend,
            mediaServiceBridge: NoopMediaServiceBridge(),
            child: PlayerScreen(
              video: const RecommendedVideo(
                id: 'vid123',
                title: 'Resolution Test',
                channel: 'Ch',
                thumbnailUrl: '',
                durationSeconds: 120,
                durationText: '2:00',
              ),
              proxyClient: proxy,
              settingsService: settings,
              isTv: false,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(backend.openUrls, ['http://proxy/stream/vid123?itag=136']);
      expect(find.text('720p'), findsOneWidget);

      await tester.tap(find.byKey(const Key('player_quality_button')));
      await tester.pumpAndSettle();

      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('480p'), findsOneWidget);

      await tester.tap(find.text('1080p'));
      await tester.pumpAndSettle();

      expect(backend.openUrls.last, 'http://proxy/stream/vid123?itag=137');
      expect(settings.wifiMaxVideoHeight, 720);
    },
  );

  testWidgets('PlayerScreen picks 480p on Cellular while keeping 720p/1080p in quality picker', (
    tester,
  ) async {
    final settings = AppSettingsService(
      networkTransportDetector: () async => NetworkTransport.cellular,
    );
    const resolved = ResolvedStreamData(
      youtubeId: 'vidCell',
      isLive: false,
      durationSeconds: 120,
      videoStreams: [
        VideoStreamOption(
          height: 1080,
          formatId: '137',
          url: 'http://proxy/stream/vidCell?itag=137',
        ),
        VideoStreamOption(
          height: 720,
          formatId: '136',
          url: 'http://proxy/stream/vidCell?itag=136',
        ),
        VideoStreamOption(
          height: 480,
          formatId: '135',
          url: 'http://proxy/stream/vidCell?itag=135',
        ),
      ],
      audioUrl: 'http://proxy/stream/vidCell?itag=140',
    );
    final proxy = _SettingsTestProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((_) async => http.Response('{}', 200)),
    )..resolved = resolved;
    final backend = FakePlayerBackend();
    addTearDown(settings.dispose);
    addTearDown(proxy.dispose);
    addTearDown(backend.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(
            video: const RecommendedVideo(
              id: 'vidCell',
              title: 'Cellular Quality Test',
              channel: 'Ch',
              thumbnailUrl: '',
              durationSeconds: 120,
              durationText: '2:00',
            ),
            proxyClient: proxy,
            settingsService: settings,
            isTv: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(backend.openUrls, ['http://proxy/stream/vidCell?itag=135']);
    expect(find.text('480p'), findsOneWidget);

    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();

    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
  });

  group('SettingsScreen showPlayerDiagnostics', () {
    testWidgets('SettingsScreen toggles on-screen diagnostics on phone and TV', (tester) async {
      for (final isTv in [false, true]) {
        final settings = AppSettingsService();
        addTearDown(settings.dispose);
        final proxy = FakeProxyClient();
        addTearDown(proxy.dispose);
        await tester.pumpWidget(
          MaterialApp(
            home: SettingsScreen(
              key: ValueKey(isTv),
              proxyClient: proxy,
              settingsService: settings,
              isTv: isTv,
            ),
          ),
        );
        await tester.pumpAndSettle();

        final toggle = find.byKey(const Key('settings_show_diagnostics_toggle'));
        await tester.scrollUntilVisible(toggle, 200, scrollable: find.byType(Scrollable).first);
        await tester.pumpAndSettle();
        expect(settings.showPlayerDiagnostics, isFalse);

        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(settings.showPlayerDiagnostics, isTrue);
      }
    });
  });
}
