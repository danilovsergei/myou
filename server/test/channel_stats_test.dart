import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/innertube_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_voice_transcriber.dart';
import 'test_helpers/http_test_client.dart';
import 'test_helpers/innertube_fixtures.dart';

RecommendedVideo _video(String id, String channel, {String channelId = ''}) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      channelId: channelId,
      durationSeconds: 300,
      durationText: '5:00',
      thumbnailUrl: 'https://example.com/$id.jpg',
    );

void main() {
  group('ChannelStatsStore', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_channel_stats_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('counts distinct watched videos per channel without double-counting across rescans', () {
      final store = ChannelStatsStore();
      final t0 = DateTime.utc(2026, 12, 22, 10, 0, 0);
      final t1 = DateTime.utc(2026, 12, 22, 11, 0, 0);

      store.recordWatchHistory(
        [
          _video('v3', 'Beta Channel', channelId: 'UC_BETA'),
          _video('v2', 'Alpha Channel', channelId: 'UC_ALPHA'),
          _video('v1', 'Beta Channel', channelId: 'UC_BETA'),
        ],
        markBackfillCompleted: true,
        now: t0,
      );
      expect(store.historyBackfillCompleted, isTrue);

      // Rescan overlaps v3 and v2, plus one new video v4 for Alpha.
      store.recordWatchHistory(
        [
          _video('v4', 'Alpha Channel', channelId: 'UC_ALPHA'),
          _video('v3', 'Beta Channel', channelId: 'UC_BETA'),
          _video('v2', 'Alpha Channel', channelId: 'UC_ALPHA'),
        ],
        now: t1,
      );

      final ordered = store.orderedChannels();
      expect(ordered, hasLength(2));
      // Both have watchCount 2, Alpha was watched more recently (v4 at t1).
      expect(ordered[0].channelId, 'UC_ALPHA');
      expect(ordered[0].watchCount, 2);
      expect(ordered[1].channelId, 'UC_BETA');
      expect(ordered[1].watchCount, 2);
      expect(ordered[0].lastWatchedAt!.isAfter(ordered[1].lastWatchedAt!), isTrue);
    });

    test('merges subscribed channels with history by channelId and upgrades name-only records', () {
      final store = ChannelStatsStore();
      final t0 = DateTime.utc(2026, 12, 22, 12, 0, 0);

      // Name-only entry recorded first (no channelId yet).
      store.recordWatchHistory([_video('v1', 'My Favorite Creator')], now: t0);
      expect(store.length, 1);

      // Later FEchannels arrives with channelId + avatarUrl.
      store.recordSubscribedChannels([
        const WatchedChannelSummary(
          channelId: 'UC_FAV',
          name: 'My Favorite Creator',
          avatarUrl: 'https://yt3.googleusercontent.com/fav.jpg',
          isSubscribed: true,
        ),
        const WatchedChannelSummary(
          channelId: 'UC_OTHER',
          name: 'Other Sub',
          avatarUrl: 'https://yt3.googleusercontent.com/other.jpg',
          isSubscribed: true,
        ),
      ]);

      expect(store.length, 2);
      final ordered = store.orderedChannels();
      expect(ordered[0].channelId, 'UC_FAV');
      expect(ordered[0].name, 'My Favorite Creator');
      expect(ordered[0].avatarUrl, 'https://yt3.googleusercontent.com/fav.jpg');
      expect(ordered[0].isSubscribed, isTrue);
      expect(ordered[0].watchCount, 1);

      expect(ordered[1].channelId, 'UC_OTHER');
      expect(ordered[1].isSubscribed, isTrue);
      expect(ordered[1].watchCount, 0);
    });

    test('preserves watchCount on unsubscribe and preserves subscriptions on empty scan', () {
      final store = ChannelStatsStore();
      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: 'UC_A', name: 'Channel A', isSubscribed: true),
        const WatchedChannelSummary(channelId: 'UC_B', name: 'Channel B', isSubscribed: true),
      ]);
      store.recordWatchHistory([
        _video('v1', 'Channel A', channelId: 'UC_A'),
        _video('v2', 'Channel A', channelId: 'UC_A'),
      ]);

      // Transient empty subscriptions list must not clear existing flags.
      store.recordSubscribedChannels(const []);
      expect(store.orderedChannels().where((c) => c.isSubscribed), hasLength(2));

      // Real refresh where Channel A was unsubscribed preserves its watchCount.
      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: 'UC_B', name: 'Channel B', isSubscribed: true),
      ]);
      final byId = {for (final c in store.orderedChannels()) c.channelId: c};
      expect(byId['UC_A']!.isSubscribed, isFalse);
      expect(byId['UC_A']!.watchCount, 2);
      expect(byId['UC_B']!.isSubscribed, isTrue);
    });

    test('ranks watchCount desc -> lastWatchedAt desc -> isSubscribed -> feed order -> passive LRU',
        () {
      final store = ChannelStatsStore();
      final tOld = DateTime.utc(2026, 12, 20);
      final tNew = DateTime.utc(2026, 12, 22);

      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: 'UC_S1', name: 'Sub First', isSubscribed: true),
        const WatchedChannelSummary(channelId: 'UC_S2', name: 'Sub Second', isSubscribed: true),
      ]);
      store.recordWatchHistory([_video('v_old', 'Watched Old', channelId: 'UC_OLD')], now: tOld);
      store.recordWatchHistory(
        [
          _video('v_top1', 'Top Unsub', channelId: 'UC_TOP'),
          _video('v_top2', 'Top Unsub', channelId: 'UC_TOP'),
          _video('v_top3', 'Top Unsub', channelId: 'UC_TOP'),
          _video('v_new', 'Watched New', channelId: 'UC_NEW'),
        ],
        now: tNew,
      );
      store.recordPassiveChannels([
        (channelId: 'UC_P1', name: 'Passive Older', avatarUrl: ''),
        (channelId: 'UC_P2', name: 'Passive Newer', avatarUrl: ''),
      ]);

      final names = store.orderedChannels().map((c) => c.name).toList();
      expect(names, [
        'Top Unsub',
        'Watched New',
        'Watched Old',
        'Sub First',
        'Sub Second',
        'Passive Newer',
        'Passive Older',
      ]);
    });

    test(
        'bounds seen video IDs at 3000 keeping NEWEST entries (evicting oldest) and persists/reloads atomically',
        () {
      final filePath = '${tempDir.path}/nested/channel_stats.json';
      final store = ChannelStatsStore(storagePath: filePath);
      // Newest-first: vid_0 is newest (baseTime), vid_3049 is oldest (baseTime - 3049ms).
      final videos = List<RecommendedVideo>.generate(
        3050,
        (i) => _video('vid_$i', 'Creator ${i % 10}', channelId: 'UC_${i % 10}'),
      );
      store.recordWatchHistory(
        videos,
        markBackfillCompleted: true,
        now: DateTime.utc(2026, 12, 22, 15),
      );
      store.recordSubscribedChannels([
        const WatchedChannelSummary(
          channelId: 'UC_0',
          name: 'Creator 0',
          avatarUrl: 'https://yt3.googleusercontent.com/0.jpg',
          isSubscribed: true,
        ),
      ]);
      store.save();

      final rawJson = jsonDecode(File(filePath).readAsStringSync()) as Map<String, dynamic>;
      final seenIds = (rawJson['seenVideoIds'] as List).cast<String>();
      expect(seenIds.length, ChannelStatsStore.maxSeenVideoIds);
      expect(seenIds.contains('vid_0'), isTrue);
      expect(seenIds.contains('vid_3049'), isFalse);
      expect(rawJson['historyBackfillCompleted'], isTrue);

      final reloaded = ChannelStatsStore(storagePath: filePath);
      reloaded.load();
      expect(reloaded.historyBackfillCompleted, isTrue);
      expect(reloaded.length, 10);
      final creator0 = reloaded.orderedChannels().firstWhere((c) => c.channelId == 'UC_0');
      expect(creator0.watchCount, 305);
      expect(creator0.isSubscribed, isTrue);
      expect(creator0.avatarUrl, 'https://yt3.googleusercontent.com/0.jpg');

      // Rescanning vid_0 (newest, retained in seenVideoIds) must NOT double-count.
      reloaded.recordWatchHistory([_video('vid_0', 'Creator 0', channelId: 'UC_0')]);
      expect(
        reloaded.orderedChannels().firstWhere((c) => c.channelId == 'UC_0').watchCount,
        305,
      );
    });

    test(
        'merges duplicate name-only record into existing channelId record, preserves 1-char names, updates casing, and evicts passive overflow only',
        () {
      final store = ChannelStatsStore();
      // 1. Existing record with channelId + lowercase name.
      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: 'UC_X', name: 'my creator', isSubscribed: true),
        const WatchedChannelSummary(channelId: 'UC_1', name: 'X', isSubscribed: true),
      ]);
      // 2. Refresh casing via same channelId.
      store.recordSubscribedChannels([
        const WatchedChannelSummary(channelId: 'UC_X', name: 'My Creator', isSubscribed: true),
        const WatchedChannelSummary(channelId: 'UC_1', name: 'X', isSubscribed: true),
      ]);
      // 3. Name-only entry recorded first for a different channel, then channelId already exists -> _mergeInto.
      store.recordWatchHistory([_video('n1', 'Split Creator')]);
      store.recordSubscribedChannels([
        const WatchedChannelSummary(
            channelId: 'UC_SPLIT', name: 'Different Name', isSubscribed: true),
      ]);
      store.recordWatchHistory([_video('n2', 'Split Creator', channelId: 'UC_SPLIT')]);

      final byId = {for (final c in store.orderedChannels()) c.channelId: c};
      expect(byId['UC_1']!.name, 'X');
      expect(byId['UC_X']!.name, 'My Creator');
      expect(byId['UC_SPLIT']!.watchCount, 2);

      // Add 220 passive-only channels: oldest passive evicted, subscribed/watched preserved.
      store.recordPassiveChannels(
        List.generate(220, (i) => (channelId: 'UC_P_$i', name: 'Passive $i', avatarUrl: '')),
      );
      final all = store.orderedChannels();
      final passiveOnly = all.where((c) => !c.isSubscribed && c.watchCount == 0).toList();
      expect(passiveOnly, hasLength(ChannelStatsStore.maxPassiveChannels));
      expect(passiveOnly.any((c) => c.channelId == 'UC_P_0'), isFalse);
      expect(passiveOnly.any((c) => c.channelId == 'UC_P_219'), isTrue);
      expect(all.any((c) => c.channelId == 'UC_SPLIT'), isTrue);
    });

    test('handles missing and corrupt persistence files gracefully', () {
      final missingPath = '${tempDir.path}/does_not_exist.json';
      final missing = ChannelStatsStore(storagePath: missingPath);
      missing.load();
      expect(missing.isEmpty, isTrue);

      final corruptPath = '${tempDir.path}/corrupt.json';
      File(corruptPath).writeAsStringSync('{not valid json');
      final corrupt = ChannelStatsStore(storagePath: corruptPath);
      corrupt.load();
      expect(corrupt.isEmpty, isTrue);
      expect(corrupt.historyBackfillCompleted, isFalse);
    });
  });

  group('InnertubeClient channel details & deep history', () {
    test(
        'parseBrowseSubscribedChannelDetailsResponse extracts id, name, https avatar, and ignores header chip tokens',
        () {
      final data = browseSectionResponse([
        {
          'itemSectionRenderer': {
            'contents': [
              {
                'shelfRenderer': {
                  'content': {
                    'expandedShelfContentsRenderer': {
                      'items': [
                        {
                          'channelRenderer': {
                            'channelId': 'UC123',
                            'title': {'simpleText': 'Alpha Tech'},
                            'thumbnail': {
                              'thumbnails': [
                                {'url': '//yt3.googleusercontent.com/s88.jpg', 'width': 88},
                                {'url': '//yt3.googleusercontent.com/s176.jpg', 'width': 176},
                              ],
                            },
                          },
                        },
                        {
                          'channelRenderer': {
                            'channelId': 'UC123',
                            'title': {'simpleText': 'Alpha Tech Duplicate'},
                          },
                        },
                      ],
                    },
                  },
                },
              },
            ],
          },
        },
        continuationItem('NEXT_PAGE_TOK'),
      ], sectionHeader: {
        'chipBarViewModel': {
          'chips': [
            {
              'chipViewModel': {
                'tapCommand': {
                  'innertubeCommand': {
                    'continuationCommand': {'token': 'SORT_CHIP_IGNORED'},
                  },
                },
              },
            },
          ],
        },
      });

      final parsed = InnertubeParsers.parseBrowseSubscribedChannelDetailsResponse(data);
      expect(parsed.continuationToken, 'NEXT_PAGE_TOK');
      expect(parsed.channels, hasLength(1));
      expect(parsed.channels.single.channelId, 'UC123');
      expect(parsed.channels.single.name, 'Alpha Tech');
      expect(parsed.channels.single.avatarUrl, 'https://yt3.googleusercontent.com/s176.jpg');
      expect(parsed.channels.single.isSubscribed, isTrue);
    });
  });

  group('MyouProxyServer GET /api/channels and backfill persistence', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_proxy_channels_test_');
    });

    tearDown(() async {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('rejects POST with 405 and truncates /api/channels with ?limit=2', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
          channelStatsPath: '${tempDir.path}/channel_stats_limit.json',
        ),
        deps: MyouServerDeps(
          browse: MyouBrowseFetchers(
            subscribedChannelDetails: ({required int limit}) async => (
              channels: const [
                WatchedChannelSummary(
                    channelId: 'UC_SUB_QUIET', name: 'Quiet Sub', isSubscribed: true),
                WatchedChannelSummary(channelId: 'UC_SUB_FAV', name: 'Fav Sub', isSubscribed: true),
              ],
              isPartial: false,
            ),
            history: ({required int limit}) async => [
              _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'),
              _video('v2', 'Unsub Regular', channelId: 'UC_UNSUB'),
            ],
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      final base = 'http://127.0.0.1:${server.boundHttpPort}';

      await server.refreshVoiceContext();
      final methodRes = await requestJson('POST', Uri.parse('$base/api/channels'));
      expect(methodRes.statusCode, HttpStatus.methodNotAllowed);

      final limited = await requestJson('GET', Uri.parse('$base/api/channels?limit=2'));
      expect(limited.statusCode, HttpStatus.ok);
      expect((limited.json['channels'] as List), hasLength(2));
      expect(limited.json['total'], 3);
    });

    Future<MyouProxyServer> startStatsServer({
      required String statsPath,
      required FakeVoiceTranscriber transcriber,
      required List<int> historyLimits,
      required List<RecommendedVideo> historyItems,
    }) async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
          voiceContextRefreshInterval: Duration.zero,
          channelStatsPath: statsPath,
        ),
        deps: MyouServerDeps(
          voiceTranscriber: transcriber,
          browse: MyouBrowseFetchers(
            subscribedChannelDetails: ({required int limit}) async => (
              channels: const [
                WatchedChannelSummary(
                  channelId: 'UC_SUB_QUIET',
                  name: 'Quiet Sub',
                  avatarUrl: 'https://yt3.googleusercontent.com/quiet.jpg',
                  isSubscribed: true,
                ),
                WatchedChannelSummary(
                  channelId: 'UC_SUB_FAV',
                  name: 'Fav Sub',
                  avatarUrl: 'https://yt3.googleusercontent.com/fav.jpg',
                  isSubscribed: true,
                ),
              ],
              isPartial: false,
            ),
            history: ({required int limit}) async {
              historyLimits.add(limit);
              return historyItems;
            },
          ),
        ),
      );
      await server.start();
      addTearDown(server.stop);
      return server;
    }

    test('runs one-time backfill (limit 1000) and shares order with /api/transcribe', () async {
      final statsPath = '${tempDir.path}/channel_stats.json';
      final limits = <int>[];
      final transcriber = FakeVoiceTranscriber();
      final server = await startStatsServer(
        statsPath: statsPath,
        transcriber: transcriber,
        historyLimits: limits,
        historyItems: [
          _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v2', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v3', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v4', 'Unsub Regular', channelId: 'UC_UNSUB'),
          _video('v5', 'Unsub Regular', channelId: 'UC_UNSUB'),
        ],
      );
      await server.refreshVoiceContext();
      expect(limits, [1000]);
      expect(File(statsPath).existsSync(), isTrue);

      final res = await getJson(server.boundHttpPort, '/api/channels?limit=10');
      expect(res.statusCode, HttpStatus.ok);
      expect(res.json['total'], 3);
      expect(DateTime.tryParse(res.json['updatedAt'] as String), isNotNull);
      final channels = (res.json['channels'] as List).cast<Map<String, dynamic>>();
      expect(channels.map((c) => c['name']).toList(), ['Fav Sub', 'Unsub Regular', 'Quiet Sub']);
      expect(channels[0]['watchCount'], 3);
      expect(channels[0]['isSubscribed'], isTrue);
      expect(channels[0]['avatarUrl'], 'https://yt3.googleusercontent.com/fav.jpg');
      expect(channels[1]['watchCount'], 2);
      expect(channels[1]['isSubscribed'], isFalse);
      expect(channels[2]['watchCount'], 0);

      await requestJson(
        'POST',
        Uri.parse('http://127.0.0.1:${server.boundHttpPort}/api/transcribe'),
        body: Uint8List.fromList([1, 2, 3, 4]),
        contentType: 'audio/wav',
      );
      expect(transcriber.lastVocabulary, ['Fav Sub', 'Unsub Regular', 'Quiet Sub']);
    });

    test('reloads persisted stats and scans incrementally (limit 100) after restart', () async {
      final statsPath = '${tempDir.path}/channel_stats_restart.json';
      final transcriber = FakeVoiceTranscriber();
      final server1 = await startStatsServer(
        statsPath: statsPath,
        transcriber: transcriber,
        historyLimits: [],
        historyItems: [
          _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v2', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v3', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v4', 'Unsub Regular', channelId: 'UC_UNSUB'),
          _video('v5', 'Unsub Regular', channelId: 'UC_UNSUB'),
        ],
      );
      await server1.refreshVoiceContext();
      // Stop server1 explicitly before mutating the persisted stats file for server2.
      await server1.stop();

      // Backdate persisted timestamps so ordering after server2 sees v6 does not depend on wall-clock ticks.
      final persisted = jsonDecode(File(statsPath).readAsStringSync()) as Map<String, dynamic>;
      for (final ch in (persisted['channels'] as List).cast<Map<String, dynamic>>()) {
        ch['lastWatchedAt'] = '2026-01-01T00:00:00.000Z';
      }
      File(statsPath).writeAsStringSync(jsonEncode(persisted));

      final restartLimits = <int>[];
      final server2 = await startStatsServer(
        statsPath: statsPath,
        transcriber: transcriber,
        historyLimits: restartLimits,
        historyItems: [
          _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'),
          _video('v6', 'Unsub Regular', channelId: 'UC_UNSUB'),
        ],
      );
      await server2.refreshVoiceContext();
      expect(restartLimits, [100]);

      final res = await getJson(server2.boundHttpPort, '/api/channels?refresh=1');
      expect(restartLimits, [100, 100]);
      final channels = (res.json['channels'] as List).cast<Map<String, dynamic>>();
      expect(channels[0]['name'], 'Unsub Regular');
      expect(channels[0]['watchCount'], 3);
      expect(channels[1]['name'], 'Fav Sub');
      expect(channels[1]['watchCount'], 3);
    });
  });

  group('ChannelStatsStore guards and eviction', () {
    test('hideChannel by name returns false when two distinct channel IDs share the same name', () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordPassiveChannels([
        (channelId: 'UC_ID_ONE', name: 'Duplicate Name', avatarUrl: ''),
        (channelId: 'UC_ID_TWO', name: 'duplicate name', avatarUrl: ''),
      ]);

      expect(store.hideChannel(name: 'Duplicate Name'), isFalse);
      expect(store.hideChannel(channelId: 'UC_ID_ONE'), isTrue);
    });

    test('non-authoritative subscribed scan preserves existing subscriptions', () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_A', name: 'Alpha', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_B', name: 'Beta', isSubscribed: true),
      ]);
      store.recordSubscribedChannels(
        const [WatchedChannelSummary(channelId: 'UC_A', name: 'Alpha', isSubscribed: true)],
        authoritative: false,
      );
      final ids = store.orderedChannels().where((c) => c.isSubscribed).map((c) => c.channelId);
      expect(ids, containsAll(['UC_A', 'UC_B']));
    });

    test('ambiguous display names stay guarded across load, pin, and setChannelSubscribed', () {
      final tempDir = Directory.systemTemp.createTempSync('myou_stats_ambig_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final statsPath = '${tempDir.path}/ambiguous_stats.json';
      final store = ChannelStatsStore(storagePath: statsPath, logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_1', name: 'Dup Name', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_2', name: 'Dup Name', isSubscribed: true),
      ]);
      expect(store.setPinnedChannels(['Dup Name']), 0);
      store.save();

      final reloaded = ChannelStatsStore(storagePath: statsPath, logger: (_) {})..load();
      expect(reloaded.hideChannel(name: 'Dup Name'), isFalse);
      expect(reloaded.setPinnedChannels(['Dup Name']), 0);
      reloaded.setChannelSubscribed(channelId: 'UC_3', name: 'Dup Name', subscribed: false);
      expect(
        reloaded.orderedChannels().where((c) => c.isSubscribed).map((c) => c.channelId),
        containsAll(['UC_1', 'UC_2']),
      );
    });

    test('passive overflow eviction clears stale _ambiguousLowerNames entry', () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordPassiveChannels([
        (channelId: 'UC_KEEP', name: 'Echo', avatarUrl: ''),
        (channelId: 'UC_DROP', name: 'Echo', avatarUrl: ''),
      ]);
      expect(store.hideChannel(name: 'Echo'), isFalse);
      final filler = [
        for (var i = 0; i < ChannelStatsStore.maxPassiveChannels; i++)
          (channelId: 'UC_FILL_$i', name: 'Filler $i', avatarUrl: ''),
      ];
      store.recordPassiveChannels([
        ...filler,
        (channelId: 'UC_KEEP', name: 'Echo', avatarUrl: ''),
      ]);
      // Only UC_KEEP remains, so the name is no longer ambiguous.
      final keepIdList =
          store.orderedChannels().where((c) => c.name == 'Echo').map((c) => c.channelId).toList();
      expect(keepIdList, ['UC_KEEP']);
      expect(store.hideChannel(name: 'Echo'), isTrue);
    });

    test('rename with colliding name rebuilds ambiguous-name index', () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_1', name: 'Same', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_2', name: 'Same', isSubscribed: true),
      ]);
      expect(store.hideChannel(name: 'Same'), isFalse);
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_1', name: 'Renamed', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_2', name: 'Same', isSubscribed: true),
      ]);
      expect(store.hideChannel(name: 'Same'), isTrue);
    });

    test('authoritative subscription sweep evicts demoted passive channels above cap', () {
      final store = ChannelStatsStore(logger: (_) {});
      final subs = [
        for (var i = 0; i < ChannelStatsStore.maxPassiveChannels + 15; i++)
          WatchedChannelSummary(channelId: 'UC_S_$i', name: 'Sub $i', isSubscribed: true),
      ];
      store.recordSubscribedChannels(subs);
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_ONLY', name: 'Only', isSubscribed: true),
      ]);
      expect(store.length, ChannelStatsStore.maxPassiveChannels + 1);
    });

    test('recordWatchHistory skips empty videoId without upserting channel or completing backfill',
        () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordWatchHistory(
        const [
          RecommendedVideo(
            id: '   ',
            title: 'Missing ID',
            channel: 'Ghost Channel',
            channelId: 'UC_GHOST',
            thumbnailUrl: '',
            durationSeconds: 60,
            durationText: '1:00',
          ),
        ],
        markBackfillCompleted: true,
      );
      expect(store.length, 0);
      expect(store.historyBackfillCompleted, isFalse);
    });

    test('recordSubscribedChannels preserves concurrent subscribe and unsubscribe mutations', () {
      final store = ChannelStatsStore(logger: (_) {});
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_UNSUB', name: 'Unsub', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_KEEP', name: 'Keep', isSubscribed: true),
        WatchedChannelSummary(channelId: 'UC_REMOVED', name: 'Removed', isSubscribed: true),
      ]);
      final seqBeforeFetch = store.subscriptionMutationSeq;

      store.setChannelSubscribed(channelId: 'UC_SUB', name: 'Sub', subscribed: true);
      store.setChannelSubscribed(channelId: 'UC_UNSUB', subscribed: false);

      store.recordSubscribedChannels(
        const [
          WatchedChannelSummary(channelId: 'UC_UNSUB', name: 'Unsub', isSubscribed: true),
          WatchedChannelSummary(channelId: 'UC_KEEP', name: 'Keep', isSubscribed: true),
          WatchedChannelSummary(channelId: 'UC_NEW', name: 'New', isSubscribed: true),
        ],
        sinceSubscriptionMutationSeq: seqBeforeFetch,
      );

      var byId = {for (final c in store.orderedChannels()) c.channelId: c};
      expect(byId['UC_SUB']?.isSubscribed, isTrue);
      expect(byId['UC_UNSUB']?.isSubscribed, isFalse);
      expect(byId['UC_KEEP']?.isSubscribed, isTrue);
      expect(byId['UC_NEW']?.isSubscribed, isTrue);
      expect(byId['UC_REMOVED']?.isSubscribed, isFalse);

      // Clean authoritative scan without stale seq applies upstream state.
      store.recordSubscribedChannels(const [
        WatchedChannelSummary(channelId: 'UC_KEEP', name: 'Keep', isSubscribed: true),
      ]);
      byId = {for (final c in store.orderedChannels()) c.channelId: c};
      expect(byId['UC_SUB']?.isSubscribed, isFalse);
      expect(byId['UC_NEW']?.isSubscribed, isFalse);
      expect(byId['UC_KEEP']?.isSubscribed, isTrue);
    });
  });
}
