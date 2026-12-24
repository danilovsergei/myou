import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/models/video_models.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/tv_focusable.dart';
import 'package:myou_client/ui/update_screen.dart';
import 'package:myou_client/services/app_update_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

ResolvedStreamData _resolved({bool isLive = false}) => ResolvedStreamData(
      youtubeId: 'v1',
      title: 'TV Parity Video',
      channel: 'Test Channel',
      channelId: 'UCtest',
      durationSeconds: isLive ? null : 120,
      isLive: isLive,
      videoStreams: const [
        VideoStreamOption(
          height: 1080,
          formatId: '137',
          url: 'http://proxy/stream/v1?itag=137',
        ),
        VideoStreamOption(
          height: 720,
          formatId: '136',
          url: 'http://proxy/stream/v1?itag=136',
        ),
      ],
      audioUrl: 'http://proxy/stream/v1?itag=140',
      audioTracks: const [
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

  testWidgets('TV player D-pad reaches Quality button, opens dialog, cancels, and selects 720p',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => _resolved());

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: _video(),
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(tester.widget(find.byKey(const Key('player_quality_button'))), isA<TvFocusable>());

    // Navigate from play -> logs -> audio -> speed -> quality
    final playBtn = tester.widget<TvFocusable>(find.byKey(const Key('player_play_pause_button')));
    playBtn.focusNode!.requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_quality_button');

    // Open dialog, cancel restores focus
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tv_quality_dialog')), findsOneWidget);
    expect(find.byKey(const Key('tv_quality_item_1080p')), findsOneWidget);
    expect(find.byKey(const Key('tv_quality_item_720p')), findsOneWidget);

    Navigator.of(tester.element(find.byKey(const Key('tv_quality_dialog')))).pop();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_quality_button');

    // Re-open and pick the other resolution
    final currently1080 = find
        .descendant(
          of: find.byKey(const Key('player_quality_button')),
          matching: find.text('1080p'),
        )
        .evaluate()
        .isNotEmpty;
    final target = currently1080 ? '720p' : '1080p';
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key('tv_quality_item_$target')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: find.byKey(const Key('player_quality_button')), matching: find.text(target)),
      findsOneWidget,
    );
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'player_quality_button');
  });

  testWidgets('Phone quality and audio menus re-selecting active item still auto-hide controls',
      (tester) async {
    final backend = FakePlayerBackend();
    addTearDown(backend.dispose);
    final proxy = FakeProxyClient(onResolve: (_, _) async => _resolved());

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: _video(),
          proxyClient: proxy,
          isTv: false,
          playerBackend: backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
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

    await tester.pumpWidget(
      MaterialApp(
        home: PlayerScreen(
          video: _video(),
          proxyClient: proxy,
          isTv: true,
          playerBackend: backend,
          mediaServiceBridge: NoopMediaServiceBridge(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.widget(find.byKey(const Key('player_error_back_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('player_error_logs_button'))), isA<TvFocusable>());
    expect(tester.widget(find.byKey(const Key('player_error_retry_button'))), isA<TvFocusable>());
  });

  testWidgets('ChannelScreen, PlaylistVideosScreen, and UpdateScreen use TvFocusable on TV',
      (tester) async {
    final failProxy = FakeProxyClient(
      onChannelVideos: (_, _, _) async => throw Exception('channel error'),
      onPlaylistVideos: (_, _, _) async => throw Exception('playlist error'),
    );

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

    await tester.pumpWidget(
      MaterialApp(
        home: UpdateScreen(
          proxyClient: failProxy,
          updateService: AppUpdateService(),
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
}
