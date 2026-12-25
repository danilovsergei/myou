import 'dart:convert';
import 'dart:io';

import 'package:myou_server/format_selector.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('FormatSelector.parseSearchNdjson', () {
    test('extracts and deduplicates channels across UC, handle, c:, and user: URLs', () {
      final ndjson = [
        jsonEncode({
          '_type': 'url',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'ie_key': 'YoutubeTab',
          'channel': 'Pongfinity',
          'uploader': 'Pongfinity',
          'channel_id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity',
          'uploader_id': '@Pongfinity',
          'channel_follower_count': 4770000,
          'description': 'Pongfinity is a Finnish content creator team.',
          'thumbnails': [
            {'url': '//yt3.googleusercontent.com/s88.jpg', 'width': 88, 'height': 88},
            {'url': '//yt3.googleusercontent.com/s176.jpg', 'width': 176, 'height': 176},
          ],
        }),
        jsonEncode({
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'channel_id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity Duplicate',
        }),
        jsonEncode({
          'id': '@TableTennisDaily',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@TableTennisDaily',
          'title': 'TableTennisDaily',
          'uploader_id': '@TableTennisDaily',
        }),
        jsonEncode({
          'id': '@Pongfinity',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@Pongfinity',
          'title': 'Pongfinity Handle Duplicate',
          'uploader_id': '@Pongfinity',
        }),
        jsonEncode({
          'id': 'custom_slug',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/c/CustomCreator',
          'title': 'Custom Creator',
        }),
        jsonEncode({
          'id': 'legacy_user',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/user/LegacyCreator',
          'title': 'Legacy Creator',
        }),
      ].join('\n');

      final results = FormatSelector.parseSearchNdjson(ndjson);
      expect(results.channels.map((c) => c.channelId).toList(), [
        'UCcILXXthGExGeKAQLAIUaFQ',
        '@TableTennisDaily',
        'c:CustomCreator',
        'user:LegacyCreator',
      ]);
      expect(results.channels[0].name, 'Pongfinity');
      expect(results.channels[0].handle, '@Pongfinity');
      expect(results.channels[0].subscriberCount, 4770000);
      expect(results.channels[0].avatarUrl, 'https://yt3.googleusercontent.com/s176.jpg');
      expect(results.channels[0].description, 'Pongfinity is a Finnish content creator team.');
      expect(results.channels[1].name, 'TableTennisDaily');
    });

    test('rejects invalid channel IDs, playlists, and feeds while keeping playable videos', () {
      final ndjson = [
        jsonEncode({
          'id': '@',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@',
          'title': 'Bare At',
        }),
        jsonEncode({
          'id': 'dots',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/c/..',
          'title': 'Dot Only',
        }),
        jsonEncode({
          'id': 'cafe',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@caf%C3%A9',
          'title': 'Non Ascii Handle',
        }),
        jsonEncode({
          'id': 'UC1234567890123456789012',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UC1234567890123456789012',
          'title': '',
        }),
        jsonEncode({
          'id': 'PL1234567890abcdef',
          '_type': 'playlist',
          'ie_key': 'YoutubePlaylist',
          'url': 'https://www.youtube.com/playlist?list=PL1234567890abcdef',
          'title': 'Best of Pongfinity',
        }),
        jsonEncode({
          'id': 'feed_subs',
          'url': 'https://www.youtube.com/feed/subscriptions',
          'title': 'Subscriptions Feed',
        }),
        jsonEncode({
          'id': 'MhiTtP20I8Q',
          '_type': 'url',
          'ie_key': 'Youtube',
          'url': 'https://www.youtube.com/watch?v=MhiTtP20I8Q',
          'title': 'Watch this before buying your first racket',
          'channel': 'Pongfinity',
          'duration': 612,
        }),
      ].join('\n');

      final results = FormatSelector.parseSearchNdjson(ndjson);
      expect(results.channels, isEmpty);
      expect(results.videos.map((v) => v.id).toList(), ['MhiTtP20I8Q']);
    });

    test('ProcessYtDlpRunner.searchAll returns both channels and videos', () async {
      final ndjson = [
        jsonEncode({
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'channel_id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity',
          'uploader_id': '@Pongfinity',
          'channel_follower_count': 4770000,
        }),
        jsonEncode({
          'id': '-IHzsbRSabE',
          '_type': 'url',
          'ie_key': 'Youtube',
          'url': 'https://www.youtube.com/watch?v=-IHzsbRSabE',
          'title': "World's Easiest Trickshots",
          'channel': 'Pongfinity',
          'duration': 480,
        }),
      ].join('\n');

      final runner = ProcessYtDlpRunner(
        processRunner: (_, __) async => ProcessResult(0, 0, ndjson, ''),
      );

      final results = await runner.searchAll('Pongfinity', limit: 5);
      expect(results.channels.map((c) => c.channelId).toList(), ['UCcILXXthGExGeKAQLAIUaFQ']);
      expect(results.videos.map((v) => v.id).toList(), ['-IHzsbRSabE']);
    });
  });

  group('MyouProxyServer GET /api/search channels support', () {
    test('returns both channels and videos, caches both, and refreshes on refresh=1', () async {
      final runner = FakeRichSearchRunner(
        results: const SearchResults(
          channels: [
            SearchChannel(
              channelId: 'UCcILXXthGExGeKAQLAIUaFQ',
              name: 'Pongfinity',
              avatarUrl: 'https://yt3.googleusercontent.com/ytc/avatar=s176.jpg',
              handle: '@Pongfinity',
              subscriberCount: 4770000,
              description: 'Table tennis entertainment.',
            ),
          ],
          videos: [
            RecommendedVideo(
              id: 'MhiTtP20I8Q',
              title: 'Watch this before buying your first racket',
              channel: 'Pongfinity',
              channelId: 'UCcILXXthGExGeKAQLAIUaFQ',
              thumbnailUrl: 'https://i.ytimg.com/vi/MhiTtP20I8Q/hqdefault.jpg',
              durationSeconds: 612,
              durationText: '10:12',
            ),
          ],
        ),
      );
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await server.start();
      try {
        final first = await getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5');
        expect(first.statusCode, HttpStatus.ok);
        expect(first.json['cached'], isFalse);
        expect((first.json['channels'] as List), hasLength(1));
        expect((first.json['channels'] as List).first['channelId'], 'UCcILXXthGExGeKAQLAIUaFQ');
        expect((first.json['channels'] as List).first['name'], 'Pongfinity');
        expect((first.json['channels'] as List).first['handle'], '@Pongfinity');
        expect((first.json['channels'] as List).first['subscriberCount'], 4770000);
        expect((first.json['videos'] as List), hasLength(1));
        expect(runner.richCalls, 1);

        final cached = await getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5');
        expect(cached.json['cached'], isTrue);
        expect((cached.json['channels'] as List), hasLength(1));
        expect(runner.richCalls, 1);

        final refreshed =
            await getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5&refresh=1');
        expect(refreshed.json['cached'], isFalse);
        expect(runner.richCalls, 2);
      } finally {
        await server.stop();
      }
    });

    test('legacy SearchVideosRunner returns empty channels array', () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: FakeSearchVideosRunner(
            onSearchVideos: (query, limit) async => const [
              RecommendedVideo(
                id: 'vid_legacy',
                title: 'Legacy Video',
                channel: 'Legacy Chan',
                thumbnailUrl: 'https://i.ytimg.com/vi/vid_legacy/hqdefault.jpg',
                durationSeconds: 120,
                durationText: '2:00',
              ),
            ],
          ),
        ),
      );
      await server.start();
      try {
        final resp = await getJson(server.boundHttpPort, '/api/search?q=legacy');
        expect(resp.statusCode, HttpStatus.ok);
        expect(resp.json['channels'], isEmpty);
        expect((resp.json['videos'] as List).single['id'], 'vid_legacy');
      } finally {
        await server.stop();
      }
    });

    test('redacts search query parameter in /api/logs while keeping encoded non-sensitive params',
        () async {
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(httpPort: 0, udpPort: 0),
        deps: MyouServerDeps(
          runner: FakeSearchVideosRunner(onSearchVideos: (q, limit) async => const []),
        ),
      );
      await server.start();
      try {
        final resp = await getJson(
          server.boundHttpPort,
          '/api/search?q=secret_tok+second_tok&limit=5%0A%5BFAKE%5D',
        );
        expect(resp.statusCode, HttpStatus.ok);

        final typoResp = await getJson(server.boundHttpPort, '/api/serach?q=typo_leak_tok');
        expect(typoResp.statusCode, HttpStatus.notFound);

        final logsResp = await getJson(server.boundHttpPort, '/api/logs');
        expect(logsResp.statusCode, HttpStatus.ok);
        final logs = (logsResp.json['logs'] as List).cast<String>();
        final searchLine = logs.firstWhere((line) => line.contains('/api/search?'));
        expect(searchLine, contains('q=[redacted]'));
        expect(searchLine, contains('limit=5%0A%5BFAKE%5D'));
        expect(searchLine, isNot(contains('\n')));
        final typoLine = logs.firstWhere((line) => line.contains('/api/serach?'));
        expect(typoLine, contains('q=[redacted]'));
        for (final line in logs) {
          expect(line, isNot(contains('secret_tok')));
          expect(line, isNot(contains('second_tok')));
          expect(line, isNot(contains('typo_leak_tok')));
        }
      } finally {
        await server.stop();
      }
    });
  });
}
