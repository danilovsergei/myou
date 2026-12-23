import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/related_videos_fetcher.dart';
import 'package:myou_server/voice_transcriber.dart';
import 'package:test/test.dart';

RecommendedVideo _video(String id, String channel, {String channelId = ''}) => RecommendedVideo(
      id: id,
      title: 'Title $id',
      channel: channel,
      channelId: channelId,
      durationSeconds: 300,
      durationText: '5:00',
      thumbnailUrl: 'https://example.com/$id.jpg',
    );

class _FakeCookieProvider implements YouTubeCookieProvider {
  @override
  Future<YouTubeCookieSnapshot?> getCookies() async =>
      YouTubeCookieSnapshot(cookieHeader: 'SID=1', sapisid: 'abc');
}

class _CapturingTranscriber implements VocabularyAwareVoiceTranscriber {
  @override
  bool get isConfigured => true;

  @override
  String get providerName => 'gemini';

  List<String>? lastVocabulary;

  @override
  Future<String> transcribe(Uint8List audioBytes, {String mimeType = 'audio/wav'}) async => 'plain';

  @override
  Future<String> transcribeWithVocabulary(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    List<String> customVocabulary = const [],
  }) async {
    lastVocabulary = List<String>.from(customVocabulary);
    return 'ok';
  }

  @override
  void close() {}
}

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
        const ChannelSummary(
          channelId: 'UC_FAV',
          name: 'My Favorite Creator',
          avatarUrl: 'https://yt3.googleusercontent.com/fav.jpg',
          isSubscribed: true,
        ),
        const ChannelSummary(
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
        const ChannelSummary(channelId: 'UC_A', name: 'Channel A', isSubscribed: true),
        const ChannelSummary(channelId: 'UC_B', name: 'Channel B', isSubscribed: true),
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
        const ChannelSummary(channelId: 'UC_B', name: 'Channel B', isSubscribed: true),
      ]);
      final byId = {for (final c in store.orderedChannels()) c.channelId: c};
      expect(byId['UC_A']!.isSubscribed, isFalse);
      expect(byId['UC_A']!.watchCount, 2);
      expect(byId['UC_B']!.isSubscribed, isTrue);
    });

    test('ranks watchCount desc -> lastWatchedAt desc -> isSubscribed -> feed order -> passive LRU', () {
      final store = ChannelStatsStore();
      final tOld = DateTime.utc(2026, 12, 20);
      final tNew = DateTime.utc(2026, 12, 22);

      store.recordSubscribedChannels([
        const ChannelSummary(channelId: 'UC_S1', name: 'Sub First', isSubscribed: true),
        const ChannelSummary(channelId: 'UC_S2', name: 'Sub Second', isSubscribed: true),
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

    test('bounds seen video IDs at 3000 keeping NEWEST entries (evicting oldest) and persists/reloads atomically', () {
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
        const ChannelSummary(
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

    test('merges duplicate name-only record into existing channelId record, preserves 1-char names, updates casing, and evicts passive overflow only', () {
      final store = ChannelStatsStore();
      // 1. Existing record with channelId + lowercase name.
      store.recordSubscribedChannels([
        const ChannelSummary(channelId: 'UC_X', name: 'my creator', isSubscribed: true),
        const ChannelSummary(channelId: 'UC_1', name: 'X', isSubscribed: true),
      ]);
      // 2. Refresh casing via same channelId.
      store.recordSubscribedChannels([
        const ChannelSummary(channelId: 'UC_X', name: 'My Creator', isSubscribed: true),
        const ChannelSummary(channelId: 'UC_1', name: 'X', isSubscribed: true),
      ]);
      // 3. Name-only entry recorded first for a different channel, then channelId already exists -> _mergeInto.
      store.recordWatchHistory([_video('n1', 'Split Creator')]);
      store.recordSubscribedChannels([
        const ChannelSummary(channelId: 'UC_SPLIT', name: 'Different Name', isSubscribed: true),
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

  group('InnertubeRelatedVideosFetcher channel details & deep history', () {
    test('parseBrowseSubscribedChannelDetailsResponse extracts id, name, https avatar, and ignores header chip tokens', () {
      final data = {
        'contents': {
          'twoColumnBrowseResultsRenderer': {
            'tabs': [
              {
                'tabRenderer': {
                  'selected': true,
                  'content': {
                    'sectionListRenderer': {
                      'header': {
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
                      },
                      'contents': [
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
                        {
                          'continuationItemRenderer': {
                            'continuationEndpoint': {
                              'continuationCommand': {'token': 'NEXT_PAGE_TOK'},
                            },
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
      };

      final parsed = InnertubeRelatedVideosFetcher.parseBrowseSubscribedChannelDetailsResponse(data);
      expect(parsed.continuationToken, 'NEXT_PAGE_TOK');
      expect(parsed.channels, hasLength(1));
      expect(parsed.channels.single.channelId, 'UC123');
      expect(parsed.channels.single.name, 'Alpha Tech');
      expect(parsed.channels.single.avatarUrl, 'https://yt3.googleusercontent.com/s176.jpg');
      expect(parsed.channels.single.isSubscribed, isTrue);
    });

    test('fetchHistory(limit: 1000) paginates past 4 pages while limit 30 stays capped at 4 continuation pages', () async {
      Map<String, dynamic> buildHistoryPage(int page, int count, {bool hasNext = true}) {
        final items = <Map<String, dynamic>>[
          for (var i = 0; i < count; i++)
            {
              'videoRenderer': {
                'videoId': 'p${page}_v$i',
                'title': {'simpleText': 'Video $page-$i'},
                'ownerText': {
                  'runs': [
                    {
                      'text': 'Chan $page',
                      'navigationEndpoint': {
                        'browseEndpoint': {'browseId': 'UC_P$page'},
                      },
                    },
                  ],
                },
                'lengthText': {'simpleText': '5:00'},
              },
            },
          if (hasNext)
            {
              'continuationItemRenderer': {
                'continuationEndpoint': {
                  'continuationCommand': {'token': 'HIST_PAGE_${page + 1}'},
                },
              },
            },
        ];
        if (page == 0) {
          return {
            'contents': {
              'twoColumnBrowseResultsRenderer': {
                'tabs': [
                  {
                    'tabRenderer': {
                      'selected': true,
                      'content': {
                        'sectionListRenderer': {
                          'contents': [
                            {'itemSectionRenderer': {'contents': items}},
                          ],
                        },
                      },
                    },
                  },
                ],
              },
            },
          };
        }
        return {
          'onResponseReceivedActions': [
            {'appendContinuationItemsAction': {'continuationItems': items}},
          ],
        };
      }

      var deepCalls = 0;
      final fetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(),
        transportOverride: (uri, headers, body) async {
          deepCalls++;
          final payload = jsonDecode(body) as Map<String, dynamic>;
          final cont = payload['continuation'] as String?;
          final page = cont == null ? 0 : int.parse(cont.split('_').last);
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(buildHistoryPage(page, 25, hasNext: page < 6)),
          );
        },
      );
      addTearDown(fetcher.close);

      final deepVideos = await fetcher.fetchHistory(limit: 1000);
      expect(deepVideos, hasLength(175));
      expect(deepCalls, 7);

      deepCalls = 0;
      final shallowFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(),
        transportOverride: (uri, headers, body) async {
          deepCalls++;
          final payload = jsonDecode(body) as Map<String, dynamic>;
          final cont = payload['continuation'] as String?;
          final page = cont == null ? 0 : int.parse(cont.split('_').last);
          return (
            statusCode: HttpStatus.ok,
            body: jsonEncode(buildHistoryPage(page, 5, hasNext: page < 10)),
          );
        },
      );
      addTearDown(shallowFetcher.close);

      // Default limit=30 uses maxPages=4 (page 0 + 4 continuations = 5 calls, 25 items).
      final shallowVideos = await shallowFetcher.fetchHistory(limit: 30);
      expect(shallowVideos, hasLength(25));
      expect(deepCalls, 5);

      // Continuation page error marks isPartial=true instead of silently succeeding.
      final partialFetcher = InnertubeRelatedVideosFetcher(
        cookieProvider: _FakeCookieProvider(),
        transportOverride: (uri, headers, body) async {
          final payload = jsonDecode(body) as Map<String, dynamic>;
          final cont = payload['continuation'] as String?;
          if (cont == null) {
            return (statusCode: HttpStatus.ok, body: jsonEncode(buildHistoryPage(0, 5, hasNext: true)));
          }
          return (statusCode: HttpStatus.internalServerError, body: '{}');
        },
      );
      addTearDown(partialFetcher.close);
      final partial = await partialFetcher.fetchHistoryWithStatus(limit: 1000);
      expect(partial.videos, hasLength(5));
      expect(partial.isPartial, isTrue);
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

    Future<({int statusCode, Map<String, dynamic> json})> sendJson(
      HttpClient client,
      String method,
      Uri uri, {
      Uint8List? body,
      String? contentType,
    }) async {
      final req = await client.openUrl(method, uri);
      if (contentType != null) req.headers.set('content-type', contentType);
      if (body != null) req.add(body);
      final resp = await req.close();
      final text = await utf8.decodeStream(resp);
      return (statusCode: resp.statusCode, json: jsonDecode(text) as Map<String, dynamic>);
    }

    test('runs one-time backfill (limit 1000), serves ranked /api/channels, shares order with voice transcribe, and reloads incrementally on restart', () async {
      final statsPath = '${tempDir.path}/channel_stats.json';
      final historyLimits = <int>[];
      final transcriber = _CapturingTranscriber();

      final server1 = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        channelStatsPath: statsPath,
        subscribedChannelDetailsFetcher: ({required int limit}) async => const [
          ChannelSummary(
            channelId: 'UC_SUB_QUIET',
            name: 'Quiet Sub',
            avatarUrl: 'https://yt3.googleusercontent.com/quiet.jpg',
            isSubscribed: true,
          ),
          ChannelSummary(
            channelId: 'UC_SUB_FAV',
            name: 'Fav Sub',
            avatarUrl: 'https://yt3.googleusercontent.com/fav.jpg',
            isSubscribed: true,
          ),
        ],
        historyFetcher: ({required int limit}) async {
          historyLimits.add(limit);
          return [
            _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'),
            _video('v2', 'Fav Sub', channelId: 'UC_SUB_FAV'),
            _video('v3', 'Fav Sub', channelId: 'UC_SUB_FAV'),
            _video('v4', 'Unsub Regular', channelId: 'UC_UNSUB'),
            _video('v5', 'Unsub Regular', channelId: 'UC_UNSUB'),
          ];
        },
      );
      await server1.start();
      final client = HttpClient();
      final base1 = 'http://127.0.0.1:${server1.boundHttpPort}';
      try {
        await server1.refreshVoiceContext();
        expect(historyLimits, [1000]);
        expect(File(statsPath).existsSync(), isTrue);

        // POST -> 405
        final methodRes = await sendJson(client, 'POST', Uri.parse('$base1/api/channels'));
        expect(methodRes.statusCode, HttpStatus.methodNotAllowed);

        final res = await sendJson(client, 'GET', Uri.parse('$base1/api/channels?limit=10'));
        expect(res.statusCode, HttpStatus.ok);
        expect(res.json['total'], 3);
        expect(res.json['updatedAt'], isNotNull);

        final channels = (res.json['channels'] as List).cast<Map<String, dynamic>>();
        expect(channels.map((c) => c['name']).toList(), ['Fav Sub', 'Unsub Regular', 'Quiet Sub']);
        expect(channels[0]['watchCount'], 3);
        expect(channels[0]['isSubscribed'], isTrue);
        expect(channels[0]['avatarUrl'], 'https://yt3.googleusercontent.com/fav.jpg');
        expect(channels[1]['watchCount'], 2);
        expect(channels[1]['isSubscribed'], isFalse);
        expect(channels[2]['watchCount'], 0);
        expect(channels[2]['isSubscribed'], isTrue);

        // /api/channels?limit=2 truncates.
        final limited = await sendJson(client, 'GET', Uri.parse('$base1/api/channels?limit=2'));
        expect((limited.json['channels'] as List), hasLength(2));
        expect(limited.json['total'], 3);

        // /api/transcribe uses the exact same ordered list.
        await sendJson(
          client,
          'POST',
          Uri.parse('$base1/api/transcribe'),
          body: Uint8List.fromList([1, 2, 3, 4]),
          contentType: 'audio/wav',
        );
        expect(transcriber.lastVocabulary, ['Fav Sub', 'Unsub Regular', 'Quiet Sub']);
      } finally {
        await server1.stop();
      }

      // Restart with the same stats file: should skip backfill and use incremental limit=100.
      final restartLimits = <int>[];
      final server2 = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        voiceTranscriber: transcriber,
        voiceContextRefreshInterval: Duration.zero,
        channelStatsPath: statsPath,
        subscribedChannelDetailsFetcher: ({required int limit}) async => const [
          ChannelSummary(channelId: 'UC_SUB_QUIET', name: 'Quiet Sub', isSubscribed: true),
          ChannelSummary(channelId: 'UC_SUB_FAV', name: 'Fav Sub', isSubscribed: true),
        ],
        historyFetcher: ({required int limit}) async {
          restartLimits.add(limit);
          return [
            _video('v1', 'Fav Sub', channelId: 'UC_SUB_FAV'), // already seen
            _video('v6', 'Unsub Regular', channelId: 'UC_UNSUB'), // new!
          ];
        },
      );
      await server2.start();
      final base2 = 'http://127.0.0.1:${server2.boundHttpPort}';
      try {
        await server2.refreshVoiceContext();
        expect(restartLimits, [100]);

        final res = await sendJson(client, 'GET', Uri.parse('$base2/api/channels?refresh=1'));
        expect(restartLimits, [100, 100]);
        final channels = (res.json['channels'] as List).cast<Map<String, dynamic>>();
        // Fav Sub stays 3 (v1 not double-counted), Unsub Regular increments to 3 (v6 added) and is more recent!
        expect(channels[0]['name'], 'Unsub Regular');
        expect(channels[0]['watchCount'], 3);
        expect(channels[1]['name'], 'Fav Sub');
        expect(channels[1]['watchCount'], 3);
      } finally {
        client.close(force: true);
        await server2.stop();
      }
    });
  });
}
