import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:myou_client/ui/update_screen.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_app_update_service.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';
import 'test_helpers/noop_media_service_bridge.dart';

RecommendedVideo _video() => const RecommendedVideo(
  id: 'v1',
  title: 'TV Parity Video',
  channel: 'Test Channel',
  channelId: 'UCtest',
  thumbnailUrl: '',
  durationSeconds: 120,
  durationText: '2:00',
);

ResolvedStreamData _resolved() => const ResolvedStreamData(
  youtubeId: 'v1',
  title: 'TV Parity Video',
  channel: 'Test Channel',
  channelId: 'UCtest',
  durationSeconds: 120,
  isLive: false,
  videoStreams: [
    VideoStreamOption(height: 1080, formatId: '137', url: 'http://proxy/stream/v1?itag=137'),
    VideoStreamOption(height: 720, formatId: '136', url: 'http://proxy/stream/v1?itag=136'),
  ],
  audioUrl: 'http://proxy/stream/v1?itag=140',
  audioTracks: [
    AudioTrackOption(
      formatId: '140-en',
      language: 'en',
      label: 'English (Original)',
      url: 'http://proxy/stream/v1?itag=140-en',
      isOriginal: true,
    ),
    AudioTrackOption(
      formatId: '140-es',
      language: 'es',
      label: 'Spanish',
      url: 'http://proxy/stream/v1?itag=140-es',
      isOriginal: false,
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('TV player D-pad reaches Quality button and restores focus on cancel', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => _resolved());
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: _video(), proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final playBtn = tester.widget<TvFocusable>(find.byKey(const Key('player_play_pause_button')));
    playBtn.focusNode!.requestFocus();
    await tester.pump();
    for (final key in [
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowRight,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_quality_button');

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tv_quality_dialog')), findsOneWidget);
    Navigator.of(tester.element(find.byKey(const Key('tv_quality_dialog')))).pop();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_quality_button');
  });

  testWidgets('TV player quality dialog switches from 1080p to 720p', (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => _resolved());
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: _video(), proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('tv_quality_item_720p')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const Key('player_quality_button')),
        matching: find.text('720p'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('Phone quality and audio menus re-selecting active item still auto-hide controls', (
    tester,
  ) async {
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => _resolved());
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: _video(), proxyClient: proxy, isTv: false),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Quality menu: re-select active option -> controls auto-hide
    final qText = tester.widget<Text>(
      find.descendant(
        of: find.byKey(const Key('player_quality_button')),
        matching: find.byType(Text),
      ),
    );
    await tester.tap(find.byKey(const Key('player_quality_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(qText.data!).last);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const Key('player_quality_button')), findsNothing);

    // Re-open controls by tapping the viewport, then re-select active audio track -> controls auto-hide
    await tester.tap(find.byKey(const Key('android_video_aspect_ratio')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('player_audio_track_button')), findsOneWidget);
    await tester.tap(find.byKey(const Key('player_audio_track_button')));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(PopupMenuItem<AudioTrackOption>).first);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    expect(find.byKey(const Key('player_audio_track_button')), findsNothing);
  });

  testWidgets('Player error overlay uses TvFocusable buttons with Retry on TV', (tester) async {
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => throw Exception('boom'));
    addTearDown(proxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerEnvironment(
          backendFactory: () => backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
          child: PlayerScreen(video: _video(), proxyClient: proxy, isTv: true),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.widget(find.byKey(const Key('player_error_back_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('player_error_logs_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('player_error_retry_button'))), isA<TvFocusable>());
  });

  testWidgets('ChannelScreen uses TvFocusable on TV', (tester) async {
    final failProxy = FakeProxyClient(
      onChannelVideos: (_, _, _) async => throw Exception('channel error'),
    );
    addTearDown(failProxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: ChannelScreen(
          channelId: 'UCtest',
          initialChannelName: 'Test Channel',
          proxyClient: failProxy,
          isTv: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget(find.byKey(const Key('channel_refresh_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('channel_retry_button'))), isA<TvFocusable>());
  });

  testWidgets('PlaylistVideosScreen uses TvFocusable on TV', (tester) async {
    final failProxy = FakeProxyClient(
      onPlaylistVideos: (_, _, _) async => throw Exception('playlist error'),
    );
    addTearDown(failProxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: PlaylistVideosScreen(
          playlist: const PlaylistSummary(id: 'PL1', title: 'My Playlist'),
          proxyClient: failProxy,
          isTv: true,
          onSelectVideo: (_) {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget(find.byKey(const Key('playlist_refresh_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('playlist_retry_button'))), isA<TvFocusable>());
  });

  testWidgets('UpdateScreen uses TvFocusable on TV', (tester) async {
    final failProxy = FakeProxyClient();
    addTearDown(failProxy.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: UpdateScreen(
          proxyClient: failProxy,
          updateService: FakeAppUpdateService.noop(),
          initialUpdateInfo: const AppUpdateInfo(
            currentDetails: AppVersionDetails(
              versionName: '1.0.0',
              buildNumber: '100',
              formattedBuildTime: '',
            ),
            latestVersionDisplay: 'v1.0.0',
            latestBuildNumber: '100',
            apkName: 'myou-tv.apk',
            sizeBytes: 1024,
            hasUpdate: false,
            downloadUrl: 'http://127.0.0.1:8090/download/myou-tv.apk',
          ),
          isTv: true,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget(find.byKey(const Key('update_refresh_button'))), isA<TvFocusable>());
  });

  testWidgets('disabled TvFocusable inside TvLongPressActionScope refuses focus by default', (
    tester,
  ) async {
    final disabledNode = FocusNode(debugLabel: 'disabled_btn');
    addTearDown(disabledNode.dispose);
    final enabledNode = FocusNode(debugLabel: 'enabled_btn');
    addTearDown(enabledNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: TvLongPressActionScope(
          onLongPress: () {},
          child: Scaffold(
            body: Column(
              children: [
                TvFocusable(focusNode: disabledNode, onTap: null, child: const Text('Disabled')),
                TvFocusable(focusNode: enabledNode, onTap: () {}, child: const Text('Enabled')),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(disabledNode.canRequestFocus, isFalse);
    expect(enabledNode.canRequestFocus, isTrue);
  });
}
