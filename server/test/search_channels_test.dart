import 'dart:convert';
import 'dart:io';

import 'package:myou_server/format_selector.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeLegacySearchRunner implements YtDlpRunner, SearchVideosRunner {
  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async => const [
        RecommendedVideo(
          id: 'vid_legacy',
          title: 'Legacy Video',
          channel: 'Legacy Chan',
          thumbnailUrl: 'https://i.ytimg.com/vi/vid_legacy/hqdefault.jpg',
          durationSeconds: 120,
          durationText: '2:00',
        ),
      ];
}

class _FakeRichSearchRunner implements YtDlpRunner, RichSearchRunner {
  int richCalls = 0;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async => const {};

  @override
  Future<List<RecommendedVideo>> searchVideos(String query, {int limit = 30}) async =>
      (await searchAll(query, limit: limit)).videos;

  @override
  Future<SearchResultsData> searchAll(String query, {int limit = 30}) async {
    richCalls++;
    return const SearchResultsData(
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
    );
  }
}

Future<({int statusCode, Map<String, dynamic> body})> _getJson(int port, String pathAndQuery) async {
  final client = HttpClient();
  try {
    final req = await client.getUrl(Uri.parse('http://127.0.0.1:$port$pathAndQuery'));
    final resp = await req.close();
    final raw = await utf8.decoder.bind(resp).join();
    return (
      statusCode: resp.statusCode,
      body: jsonDecode(raw) as Map<String, dynamic>,
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('FormatSelector.parseSearchNdjson', () {
    test('extracts channels (normalizing // avatar URLs) and videos while skipping playlists/feeds', () {
      final ndjson = [
        // Exact Pongfinity channel entry from live yt-dlp search output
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
        // Duplicate of Pongfinity should be deduplicated
        jsonEncode({
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'channel_id': 'UCcILXXthGExGeKAQLAIUaFQ',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity Duplicate',
        }),
        // Handle channel entry
        jsonEncode({
          'id': '@TableTennisDaily',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@TableTennisDaily',
          'title': 'TableTennisDaily',
          'uploader_id': '@TableTennisDaily',
        }),
        // Duplicate of UC Pongfinity via @handle entry must also be deduplicated
        jsonEncode({
          'id': '@Pongfinity',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@Pongfinity',
          'title': 'Pongfinity Handle Duplicate',
          'uploader_id': '@Pongfinity',
        }),
        // c: and user: URL extraction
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
        // Invalid channel IDs (bare @, dot-only, non-ASCII percent-encoded) and empty name must be rejected without leaking to videos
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
        // Playlist and feed entries must be skipped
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
        // Real playable video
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
        processRunnerOverride: (_, __) async => ProcessResult(0, 0, ndjson, ''),
      );

      final results = await runner.searchAll('Pongfinity', limit: 5);
      expect(results.channels.map((c) => c.channelId).toList(), ['UCcILXXthGExGeKAQLAIUaFQ']);
      expect(results.videos.map((v) => v.id).toList(), ['-IHzsbRSabE']);
    });
  });

  group('MyouProxyServer GET /api/search channels support', () {
    test('returns both channels and videos, caches both, and refreshes on refresh=1', () async {
      final runner = _FakeRichSearchRunner();
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: runner);
      await server.start();
      try {
        final first = await _getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5');
        expect(first.statusCode, HttpStatus.ok);
        expect(first.body['cached'], isFalse);
        expect((first.body['channels'] as List), hasLength(1));
        expect((first.body['channels'] as List).first['channelId'], 'UCcILXXthGExGeKAQLAIUaFQ');
        expect((first.body['channels'] as List).first['name'], 'Pongfinity');
        expect((first.body['channels'] as List).first['handle'], '@Pongfinity');
        expect((first.body['channels'] as List).first['subscriberCount'], 4770000);
        expect((first.body['videos'] as List), hasLength(1));
        expect(runner.richCalls, 1);

        final cached = await _getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5');
        expect(cached.body['cached'], isTrue);
        expect((cached.body['channels'] as List), hasLength(1));
        expect(runner.richCalls, 1);

        final refreshed =
            await _getJson(server.boundHttpPort, '/api/search?q=Pongfinity&limit=5&refresh=1');
        expect(refreshed.body['cached'], isFalse);
        expect(runner.richCalls, 2);
      } finally {
        await server.stop();
      }
    });

    test('legacy SearchVideosRunner returns empty channels array', () async {
      final server = MyouProxyServer(httpPort: 0, udpPort: 0, runner: _FakeLegacySearchRunner());
      await server.start();
      try {
        final resp = await _getJson(server.boundHttpPort, '/api/search?q=legacy');
        expect(resp.statusCode, HttpStatus.ok);
        expect(resp.body['channels'], isEmpty);
        expect((resp.body['videos'] as List).single['id'], 'vid_legacy');
      } finally {
        await server.stop();
      }
    });
  });
}
