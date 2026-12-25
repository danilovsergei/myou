import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/channel_feed_checker.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/innertube_auth.dart';
import 'package:myou_server/innertube_client.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/voice_context_coordinator.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_cookie_provider.dart';
import 'test_helpers/fake_voice_transcriber.dart';
import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

RecommendedVideo _vid(String id, String channel) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      durationSeconds: 300,
      durationText: '5:00',
      thumbnailUrl: 'https://example.com/$id.jpg',
    );

void main() {
  group('InnertubeClient subscribed channels (FEchannels)', () {
    Map<String, dynamic> buildPage0() {
      final page0Items = List<Map<String, dynamic>>.generate(
        105,
        (i) => {
          'channelRenderer': {
            'title': i.isEven
                ? {'simpleText': 'Sub Channel $i'}
                : {
                    'runs': [
                      {'text': 'Sub '},
                      {'text': 'Channel $i'},
                    ],
                  },
          },
        },
      )..add({
          'channelRenderer': {
            'title': {'simpleText': 'sub channel 0'},
          },
        });
      return browseSectionResponse([
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'shelfRenderer': {
                  'content': {
                    'expandedShelfContentsRenderer': {'items': page0Items},
                  },
                },
              },
            ],
          },
        },
        continuationItem('PAGE_1_TOKEN'),
      ], sectionHeader: {
        'chipBarViewModel': {
          'chips': [
            {
              'chipViewModel': {
                'tapCommand': {
                  'innertubeCommand': {
                    'continuationCommand': {'token': 'WRONG_SORT_TOKEN'},
                  },
                },
              },
            },
          ],
        },
      });
    }

    Map<String, dynamic> buildPage1() => {
          'onResponseReceivedActions': [
            {
              'appendContinuationItemsAction': {
                'continuationItems': [
                  ...List<Map<String, dynamic>>.generate(
                    10,
                    (i) => {
                      'channelRenderer': {
                        'title': {'simpleText': 'Sub Channel ${105 + i}'},
                      },
                    },
                  ),
                  {
                    'shelfRenderer': {
                      'content': {
                        'gridRenderer': {
                          'items': List<Map<String, dynamic>>.generate(
                            5,
                            (i) => {
                              'gridChannelRenderer': {
                                'title': {'simpleText': 'Grid Channel $i'},
                              },
                            },
                          ),
                        },
                      },
                    },
                  },
                  {
                    'channelRenderer': {
                      'title': {'simpleText': 'SUB CHANNEL 1'},
                    },
                  },
                ],
              },
            },
          ],
        };

    test('parseBrowseSubscribedChannelsResponse ignores chip tokens, dedups, and respects limit',
        () {
      final page0 = buildPage0();
      final parsed0 = InnertubeParsers.parseBrowseSubscribedChannelsResponse(page0);
      expect(parsed0.channels, hasLength(105));
      expect(parsed0.continuationToken, 'PAGE_1_TOKEN');

      final truncated = InnertubeParsers.parseBrowseSubscribedChannelsResponse(page0, limit: 10);
      expect(truncated.channels, hasLength(10));
      expect(truncated.continuationToken, 'PAGE_1_TOKEN');
    });

    test(
        'fetchSubscribedChannels follows continuations, deduplicates >100 channels, and respects limit',
        () async {
      final page0 = buildPage0();
      final page1 = buildPage1();
      final calls = <Map<String, dynamic>>[];
      final fetcher = InnertubeClient(
        cookieProvider: FakeRefreshableCookieProvider(
          current: YouTubeCookieSnapshot(cookieHeader: 'SID=1', sapisid: 'abc'),
          refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=2', sapisid: 'def'),
        ),
        transport: (uri, headers, body) async {
          final payload = jsonDecode(body) as Map<String, dynamic>;
          calls.add(payload);
          if (payload['browseId'] == 'FEchannels') {
            return (statusCode: HttpStatus.ok, body: jsonEncode(page0));
          }
          if (payload['continuation'] == 'PAGE_1_TOKEN') {
            return (statusCode: HttpStatus.ok, body: jsonEncode(page1));
          }
          return (statusCode: HttpStatus.badRequest, body: '{}');
        },
      );
      addTearDown(fetcher.close);

      final channels = await fetcher.browse.fetchSubscribedChannels(limit: 500);
      expect(channels, hasLength(120));
      expect(channels.first, 'Sub Channel 0');
      expect(channels.last, 'Grid Channel 4');
      expect(calls, hasLength(2));
      expect(calls[0]['browseId'], 'FEchannels');
      expect(calls[1]['continuation'], 'PAGE_1_TOKEN');

      final limited = await fetcher.browse.fetchSubscribedChannels(limit: 5);
      expect(limited, hasLength(5));
    });

    test('retries once on stale cookie (401/logged_in=0)', () async {
      final cookieProvider = FakeRefreshableCookieProvider(
        current: YouTubeCookieSnapshot(cookieHeader: 'SID=old', sapisid: 'old'),
        refreshed: YouTubeCookieSnapshot(cookieHeader: 'SID=new', sapisid: 'new'),
      );
      var attempt = 0;
      final fetcher = InnertubeClient(
        cookieProvider: cookieProvider,
        transport: (uri, headers, body) async {
          attempt++;
          if (attempt == 1) {
            return (
              statusCode: HttpStatus.ok,
              body: jsonEncode(loggedInResponseContext('0')),
            );
          }
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(browseSectionResponse([
              {
                'channelRenderer': {
                  'title': {'simpleText': 'Refreshed Sub'},
                },
              },
            ])),
          );
        },
      );
      addTearDown(fetcher.close);

      final channels = await fetcher.browse.fetchSubscribedChannels();
      expect(channels, ['Refreshed Sub']);
      expect(cookieProvider.refreshCalls, 1);
    });
  });

  group('MyouProxyServer voice context collector', () {
    test(
        'warms up on startup, prioritizes subscribed > history > passive, reports /health count, and passes vocabulary to /api/transcribe',
        () async {
      final transcriber = FakeVoiceTranscriber();
      final subDone = Completer<void>();
      final historyDone = Completer<void>();

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
        ),
        deps: MyouServerDeps(
          runner: FakeChannelVideosRunner(
            recommendations: const [
              RecommendedVideo(
                id: 'rec1',
                title: 'Rec Video',
                channel: 'Home Rec Channel',
                durationSeconds: 600,
                durationText: '10:00',
                thumbnailUrl: 'https://example.com/1.jpg',
              ),
            ],
            onFetchChannelVideos: (channelId, limit) async => ChannelVideosData(
              channelId: channelId,
              channelName: 'Browsed Channel Name',
              avatarUrl: '',
              videos: const [],
            ),
          ),
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(subscribedChannels: ({required int limit}) async {
            try {
              return ['Sub Alpha', 'Sub Beta'];
            } finally {
              if (!subDone.isCompleted) subDone.complete();
            }
          }, history: ({required int limit}) async {
            try {
              return [_vid('h1', 'sub alpha'), _vid('h2', 'History One')];
            } finally {
              if (!historyDone.isCompleted) historyDone.complete();
            }
          }),
        ),
      );
      await server.start();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await Future.wait([subDone.future, historyDone.future]);
        await server.refreshVoiceContext(refreshChannelFeeds: false);

        // Passive harvest from /api/recommendations and /api/channel/<id>/videos
        await requestJson('GET', Uri.parse('$base/api/recommendations?limit=5'));
        await requestJson('GET', Uri.parse('$base/api/channel/UC123456/videos'));

        final health = await requestJson('GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 5);

        final transcribe = await requestJson(
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([82, 73, 70, 70, 1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcribe.statusCode, HttpStatus.ok);
        expect(transcriber.vocabCallCount, 1);
        expect(transcriber.plainCallCount, 0);
        expect(transcriber.lastVocabulary, [
          'Sub Alpha',
          'History One',
          'Sub Beta',
          'Browsed Channel Name',
          'Home Rec Channel',
        ]);
      } finally {
        await server.stop();
      }
    });

    test('falls back to subscriptionsFetcher when subscribedChannelsFetcher throws', () async {
      final transcriber = FakeVoiceTranscriber();
      final subsDone = Completer<void>();
      final historyDone = Completer<void>();

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
        ),
        deps: MyouServerDeps(
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(subscribedChannels: ({required int limit}) async {
            throw StateError('FEchannels unavailable');
          }, subscriptions: ({required int limit}) async {
            try {
              return [_vid('s1', 'Fallback Sub Creator')];
            } finally {
              if (!subsDone.isCompleted) subsDone.complete();
            }
          }, history: ({required int limit}) async {
            try {
              return [_vid('h1', 'Watched Creator')];
            } finally {
              if (!historyDone.isCompleted) historyDone.complete();
            }
          }),
        ),
      );
      await server.start();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await Future.wait([subsDone.future, historyDone.future]);
        await server.refreshVoiceContext(refreshChannelFeeds: false);
        final health = await requestJson('GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 2);

        await requestJson(
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Watched Creator', 'Fallback Sub Creator']);
      } finally {
        await server.stop();
      }
    });

    test('falls back to subscriptionsFetcher when subscribedChannelsFetcher returns empty',
        () async {
      final transcriber = FakeVoiceTranscriber();
      final subsDone = Completer<void>();
      final historyDone = Completer<void>();

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
        ),
        deps: MyouServerDeps(
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(
              subscribedChannels: ({required int limit}) async => const [],
              subscriptions: ({required int limit}) async {
                try {
                  return [_vid('s1', 'Empty Fallback Sub')];
                } finally {
                  if (!subsDone.isCompleted) subsDone.complete();
                }
              },
              history: ({required int limit}) async {
                try {
                  return [_vid('h1', 'Watched Creator')];
                } finally {
                  if (!historyDone.isCompleted) historyDone.complete();
                }
              }),
        ),
      );
      await server.start();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await Future.wait([subsDone.future, historyDone.future]);
        await server.refreshVoiceContext(refreshChannelFeeds: false);
        final health = await requestJson('GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 2);

        await requestJson(
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Watched Creator', 'Empty Fallback Sub']);
      } finally {
        await server.stop();
      }
    });

    test('caps combined server voice vocabulary at 500 terms', () async {
      final transcriber = FakeVoiceTranscriber();

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
        ),
        deps: MyouServerDeps(
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(
              subscribedChannels: ({required int limit}) async =>
                  List<String>.generate(480, (i) => 'Sub Creator $i'),
              history: ({required int limit}) async =>
                  List<RecommendedVideo>.generate(50, (i) => _vid('h$i', 'Hist Creator $i'))),
        ),
      );
      await server.start();
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      try {
        await server.refreshVoiceContext();
        final health = await requestJson('GET', Uri.parse('$base/health'));
        expect(health.json['voice_vocabulary_count'], 500);

        await requestJson(
          'POST',
          Uri.parse('$base/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, hasLength(500));
        expect(transcriber.lastVocabulary!.first, 'Hist Creator 0');
        expect(transcriber.lastVocabulary!.last, 'Sub Creator 449');
      } finally {
        await server.stop();
      }
    });

    test('preserves previous vocabulary on failed refresh and picks up new watched channels',
        () async {
      final transcriber = FakeVoiceTranscriber();
      var shouldFailHistory = false;
      List<RecommendedVideo> historyItems = [_vid('h1', 'Initial Watched')];

      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(
            subscribedChannels: ({required int limit}) async => ['Stable Sub'],
            history: ({required int limit}) async {
              if (shouldFailHistory) throw const HttpException('temporary outage');
              return historyItems;
            },
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';
      Future<void> transcribe() => requestJson(
            'POST',
            Uri.parse('$base/api/transcribe'),
            body: Uint8List.fromList([1, 2, 3, 4]),
            contentType: 'audio/wav',
          );

      await server.refreshVoiceContext();
      await transcribe();
      expect(transcriber.lastVocabulary, ['Initial Watched', 'Stable Sub']);

      shouldFailHistory = true;
      await server.refreshVoiceContext();
      final healthDuringFail = await requestJson('GET', Uri.parse('$base/health'));
      expect(healthDuringFail.json['voice_vocabulary_count'], 2);
      await transcribe();
      expect(transcriber.lastVocabulary, ['Initial Watched', 'Stable Sub']);

      shouldFailHistory = false;
      historyItems = [_vid('h2', 'New Other Client Channel'), _vid('h1', 'Initial Watched')];
      await server.refreshVoiceContext();
      await transcribe();
      expect(transcriber.lastVocabulary, [
        'New Other Client Channel',
        'Initial Watched',
        'Stable Sub',
      ]);
    });

    test('stop() cancels the periodic voice context refresh timer', () async {
      var historyCalls = 0;
      final firstTick = Completer<void>();
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: const Duration(milliseconds: 80),
        ),
        deps: MyouServerDeps(
          voiceTranscriber: FakeVoiceTranscriber(),
          browse: MyouBrowseFetchers(
            subscribedChannels: ({required int limit}) async => ['Stable Sub'],
            history: ({required int limit}) async {
              historyCalls++;
              if (!firstTick.isCompleted) firstTick.complete();
              return [_vid('h1', 'Initial Watched')];
            },
          ),
        ),
      );
      await server.start();
      var stopped = false;
      addTearDown(() {
        if (!stopped) return server.stop();
      });
      await firstTick.future;
      await server.stop();
      stopped = true;

      final callsAfterStop = historyCalls;
      // VoiceContextCoordinator uses Timer.periodic without an injectable clock;
      // wait >2.5x the 80ms test interval to verify stop() cancelled it.
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(historyCalls, callsAfterStop);
    });
  });

  group('VoiceContextCoordinator fallbacks and coalescing', () {
    test('FEchannels fallback to subscriptions feed preserves previously subscribed channels',
        () async {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_OLD', name: 'Quiet Sub', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_NEW', name: 'Active Sub', isSubscribed: true),
      ]);
      final coordinator = VoiceContextCoordinator(
        channelStats: store,
        voiceTranscriber: FakeVoiceTranscriber(),
        refreshInterval: Duration.zero,
        subscribedChannelsFetcher: ({required int limit}) async =>
            throw const HttpException('down'),
        subscriptionsFetcher: ({required int limit}) async => [
          _vid('s1', 'Active Sub'),
        ],
        log: (_) {},
      );
      await coordinator.refresh(refreshChannelFeeds: false);
      final subIds = store.orderedChannels().where((c) => c.isSubscribed).map((c) => c.channelId);
      expect(subIds, containsAll(['UC_OLD', 'UC_NEW']));
    });

    test('name-only subscribedChannelsFetcher fallback preserves existing UC subscribed records',
        () async {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_1', name: 'Dup', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_2', name: 'Dup', isSubscribed: true),
      ]);
      final coordinator = VoiceContextCoordinator(
        channelStats: store,
        voiceTranscriber: FakeVoiceTranscriber(),
        refreshInterval: Duration.zero,
        subscribedChannelDetailsFetcher: ({required int limit}) async =>
            throw const HttpException('details down'),
        subscribedChannelsFetcher: ({required int limit}) async => ['Dup'],
        log: (_) {},
      );
      await coordinator.refresh(refreshChannelFeeds: false);
      final subIds = store.orderedChannels().where((c) => c.isSubscribed).map((c) => c.channelId);
      expect(subIds, containsAll(['UC_1', 'UC_2']));
    });

    test('refreshChannelNewVideos(forceRefresh: true) runs after in-flight non-forced refresh',
        () async {
      final gate = Completer<({int statusCode, String body})>();
      final started = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete((statusCode: 200, body: '<feed></feed>'));
      });
      var fetchCalls = 0;
      const ch = 'UC1111111111111111111111';
      final store = ChannelStatsStore(logger: (_) {})
        ..recordSubscribedChannels(const [
          WatchedChannelSummary(channelId: ch, name: 'Feed Chan', isSubscribed: true),
        ]);
      final checker = ChannelFeedChecker(
        logger: (_) {},
        getTransport: (_) {
          fetchCalls++;
          if (fetchCalls == 1) {
            if (!started.isCompleted) started.complete();
            return gate.future;
          }
          return Future.value((statusCode: 200, body: '<feed></feed>'));
        },
      );
      addTearDown(checker.close);
      final coordinator = VoiceContextCoordinator(
        channelStats: store,
        voiceTranscriber: FakeVoiceTranscriber(),
        refreshInterval: Duration.zero,
        channelFeedChecker: checker,
        log: (_) {},
      );

      final nonForced = coordinator.refreshChannelNewVideos(forceRefresh: false);
      await started.future;
      final forced = coordinator.refreshChannelNewVideos(forceRefresh: true);
      gate.complete((statusCode: 200, body: '<feed></feed>'));
      await Future.wait([nonForced, forced]);
      expect(fetchCalls, 2);
    });

    test('partial subscribedChannelDetailsFetcher preserves existing subscriptions', () async {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_OLD', name: 'Old', isSubscribed: true),
      ]);
      final coordinator = VoiceContextCoordinator(
        channelStats: store,
        voiceTranscriber: FakeVoiceTranscriber(),
        refreshInterval: Duration.zero,
        subscribedChannelDetailsFetcher: ({required int limit}) async => (
          channels: const [
            WatchedChannelSummary(channelId: 'UC_NEW', name: 'New', isSubscribed: true),
          ],
          isPartial: true,
        ),
        log: (_) {},
      );
      await coordinator.refresh(refreshChannelFeeds: false);
      final subIds = store.orderedChannels().where((c) => c.isSubscribed).map((c) => c.channelId);
      expect(subIds, containsAll(['UC_OLD', 'UC_NEW']));
    });

    test('subscribedChannelDetailsFetcher failure falls back to subscribedChannelsFetcher',
        () async {
      var detailsCalls = 0;
      var namesCalls = 0;
      final store = ChannelStatsStore(logger: (_) {});
      final coordinator = VoiceContextCoordinator(
        channelStats: store,
        voiceTranscriber: FakeVoiceTranscriber(),
        refreshInterval: Duration.zero,
        subscribedChannelDetailsFetcher: ({required int limit}) async {
          detailsCalls++;
          throw const HttpException('details failed');
        },
        subscribedChannelsFetcher: ({required int limit}) async {
          namesCalls++;
          return const ['Fallback Name'];
        },
        log: (_) {},
      );
      await coordinator.refresh(refreshChannelFeeds: false);
      expect(detailsCalls, 1);
      expect(namesCalls, 1);
      expect(store.orderedChannels().map((c) => c.name), ['Fallback Name']);
    });
  });
}
