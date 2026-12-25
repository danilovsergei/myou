import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_screen.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/playlist_videos_screen.dart';
import 'package:myou_client/ui/search_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'test_helpers/noop_media_service_bridge.dart';
import 'test_helpers/fake_player_backend.dart';
import 'test_helpers/fake_proxy_client.dart';

double? _progressWidthFactor(WidgetTester tester, String videoId) {
  final barFinder = find.byKey(Key('video_progress_bar_$videoId'));
  if (barFinder.evaluate().isEmpty) return null;
  final frac = tester.widget<FractionallySizedBox>(
    find.descendant(of: barFinder, matching: find.byType(FractionallySizedBox)),
  );
  return frac.widthFactor;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('FeedScreen + PlayerScreen local watch progress sync', () {
    const staleVideo = RecommendedVideo(
      id: 'sync_vid',
      title: 'Sync Test Video',
      channel: 'Table Tennis TV',
      channelId: 'UC_1',
      thumbnailUrl: '',
      durationSeconds: 600,
      durationText: '10:00',
      watchedPercent: 10,
      resumePositionSeconds: 60,
    );

    testWidgets(
      'Home and History tabs update progress bar on back and resume from updated position',
      (tester) async {
        final defaultResolved = const ResolvedStreamData(
          youtubeId: 'sync_vid',
          isLive: false,
          durationSeconds: 600,
          videoStreams: [
            VideoStreamOption(
              height: 720,
              formatId: '22',
              url: 'http://proxy/stream/sync_vid?itag=22',
              hasAudio: true,
            ),
          ],
          audioUrl: '',
        );
        final proxy = FakeProxyClient(
          onRecommendations: (_, _) async => const [staleVideo],
          onHistory: (_, _) async => const [staleVideo],
          onResolve: (_, _) async => defaultResolved,
        );
        addTearDown(proxy.dispose);

        final openStarts = <Duration?>[];
        final createdBackends = <FakePlayerBackend>[];
        addTearDown(() async {
          for (final b in createdBackends) {
            await b.dispose();
          }
        });
        late FakePlayerBackend activeBackend;
        final navKey = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            home: FeedScreen(
              proxyClient: proxy,
              isTv: false,
              onSelectVideo: (video) {
                activeBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 600))
                  ..onOpen = (_, start) async => openStarts.add(start);
                createdBackends.add(activeBackend);
                navKey.currentState!.push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerEnvironment(
                      backendFactory: () => activeBackend,
                      mediaServiceBridge: NoopMediaServiceBridge(),
                      child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Initially 10% (60s / 600s)
        expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

        // Switch to History first so it is also loaded with the stale 60s entry
        await tester.tap(find.byKey(const Key('feed_tab_history')));
        await tester.pumpAndSettle();
        expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

        // Switch back to Home and open video
        await tester.tap(find.byKey(const Key('feed_tab_home')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Sync Test Video'));
        await tester.pumpAndSettle();

        expect(openStarts, [const Duration(seconds: 60)]);

        // Play to 300s (50%) and press Back
        activeBackend.emitPosition(const Duration(seconds: 300));
        await tester.pump();
        await tester.tap(find.byKey(const Key('player_back_button')));
        await tester.pumpAndSettle();

        // Home tab immediately displays 50%
        expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.50, 0.001));

        // History tab (already loaded with stale entry) also displays 50%
        await tester.tap(find.byKey(const Key('feed_tab_history')));
        await tester.pumpAndSettle();
        expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.50, 0.001));

        // Re-opening from History resumes at 300s
        await tester.tap(find.text('Sync Test Video'));
        await tester.pumpAndSettle();
        expect(openStarts.last, const Duration(seconds: 300));
      },
    );

    testWidgets('Backing out while loading does not overwrite existing watch progress', (
      tester,
    ) async {
      final pending = Completer<ResolvedStreamData>();
      final proxy = FakeProxyClient(
        onRecommendations: (_, _) async => const [staleVideo],
        onResolve: (_, _) => pending.future,
      );
      addTearDown(proxy.dispose);
      final createdBackends = <FakePlayerBackend>[];
      addTearDown(() async {
        for (final b in createdBackends) {
          await b.dispose();
        }
      });

      final navKey = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navKey,
          home: FeedScreen(
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (video) {
              navKey.currentState!.push(
                MaterialPageRoute<void>(
                  builder: (_) => PlayerEnvironment(
                    backendFactory: () {
                      final backend = FakePlayerBackend(
                        currentDuration: const Duration(seconds: 600),
                      );
                      createdBackends.add(backend);
                      return backend;
                    },
                    mediaServiceBridge: NoopMediaServiceBridge(),
                    child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
                  ),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));

      await tester.tap(find.text('Sync Test Video'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      // Press back while resolveVideo is still pending
      await tester.tap(find.byKey(const Key('player_back_button')));
      await tester.pumpAndSettle();

      // Progress remains untouched at 10%
      expect(proxy.watchProgress.progressFor('sync_vid'), isNull);
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));
    });

    testWidgets(
      'Programmatic Navigator.pop disposes PlayerScreen safely without locked-tree exception and updates feed',
      (tester) async {
        final proxy = FakeProxyClient(
          onRecommendations: (_, _) async => const [staleVideo],
          onResolve: (_, _) async => const ResolvedStreamData(
            youtubeId: 'sync_vid',
            isLive: false,
            durationSeconds: 600,
            videoStreams: [
              VideoStreamOption(
                height: 720,
                formatId: '22',
                url: 'http://proxy/stream/sync_vid?itag=22',
                hasAudio: true,
              ),
            ],
            audioUrl: '',
          ),
        );
        addTearDown(proxy.dispose);

        final createdBackends = <FakePlayerBackend>[];
        addTearDown(() async {
          for (final b in createdBackends) {
            await b.dispose();
          }
        });
        late FakePlayerBackend activeBackend;
        final navKey = GlobalKey<NavigatorState>();

        await tester.pumpWidget(
          MaterialApp(
            navigatorKey: navKey,
            home: FeedScreen(
              proxyClient: proxy,
              isTv: false,
              onSelectVideo: (video) {
                activeBackend = FakePlayerBackend(currentDuration: const Duration(seconds: 600));
                createdBackends.add(activeBackend);
                navKey.currentState!.push(
                  MaterialPageRoute<void>(
                    builder: (_) => PlayerEnvironment(
                      backendFactory: () => activeBackend,
                      mediaServiceBridge: NoopMediaServiceBridge(),
                      child: PlayerScreen(video: video, proxyClient: proxy, isTv: false),
                    ),
                  ),
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Sync Test Video'));
        await tester.pumpAndSettle();
        activeBackend.emitPosition(const Duration(seconds: 480));
        await tester.pump();

        // Pop directly (bypasses _handleExit so dispose() fallback runs while tree is locked)
        navKey.currentState!.pop();
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.80, 0.001));
      },
    );

    testWidgets('PlaylistVideosScreen reacts to watchProgress updates and forwards updated video', (
      tester,
    ) async {
      final proxy = FakeProxyClient(
        onPlaylistVideos: (_, _, _) async =>
            const PlaylistVideosData(playlistId: 'PL1', title: 'My Playlist', videos: [staleVideo]),
      );
      addTearDown(proxy.dispose);
      RecommendedVideo? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: PlaylistVideosScreen(
            playlist: const PlaylistSummary(id: 'PL1', title: 'My Playlist'),
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.10, 0.001));
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 420),
        duration: const Duration(seconds: 600),
      );
      await tester.pump();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.resumePositionSeconds, 420);
    });

    testWidgets('SearchScreen reacts to watchProgress updates and forwards updated video', (
      tester,
    ) async {
      final proxy = FakeProxyClient(
        onSearch: (_, _, _) async => const SearchResults(videos: [staleVideo]),
      );
      addTearDown(proxy.dispose);
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 420),
        duration: const Duration(seconds: 600),
      );
      RecommendedVideo? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: SearchScreen(proxyClient: proxy, isTv: false, onSelectVideo: (v) => selected = v),
        ),
      );
      await tester.enterText(find.byKey(const Key('search_query_field')), 'sync');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.resumePositionSeconds, 420);
    });

    testWidgets('ChannelScreen reacts to watchProgress updates and forwards updated video', (
      tester,
    ) async {
      final proxy = FakeProxyClient(
        onChannelVideos: (_, _, _) async => const ChannelVideosData(
          channelId: 'UC_1',
          channelName: 'Table Tennis TV',
          avatarUrl: '',
          videos: [staleVideo],
        ),
      );
      addTearDown(proxy.dispose);
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 420),
        duration: const Duration(seconds: 600),
      );
      RecommendedVideo? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: ChannelScreen(
            channelId: 'UC_1',
            initialChannelName: 'Table Tennis TV',
            proxyClient: proxy,
            isTv: false,
            onSelectVideo: (v) => selected = v,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(0.70, 0.001));
      proxy.watchProgress.record(
        videoId: 'sync_vid',
        position: const Duration(seconds: 598),
        duration: const Duration(seconds: 600),
      );
      await tester.pump();
      expect(_progressWidthFactor(tester, 'sync_vid'), closeTo(1.0, 0.001));
      await tester.ensureVisible(find.text('Sync Test Video'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Sync Test Video'));
      expect(selected?.watchedPercent, 100);
      expect(selected?.effectiveResumePosition, isNull);
    });
  });
}
