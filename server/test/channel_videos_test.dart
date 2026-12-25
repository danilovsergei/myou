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
  group('Metadata extraction & channel parsing', () {
    test(
        'FormatSelector.parseChannelVideosJson strips - Videos, picks avatar over banner, and preserves order',
        () {
      final raw = jsonEncode({
        'id': 'UC_CH',
        'channel_id': 'UC_CH',
        'title': 'My Awesome Channel - Videos',
        'thumbnails': [
          {'id': 'banner_uncropped', 'url': 'https://yt3.googleusercontent.com/banner'},
          {
            'id': '7',
            'width': 900,
            'height': 900,
            'url': 'https://yt3.googleusercontent.com/sq900'
          },
          {'id': 'avatar_uncropped', 'url': 'https://yt3.googleusercontent.com/avatar_best'},
        ],
        'entries': [
          {
            'id': 'vidNew',
            'title': 'Newest Video',
            'duration': 125,
            'thumbnails': [
              {'width': 360, 'height': 202, 'url': 'https://i.ytimg.com/vi/vidNew/360.jpg'},
              {'width': 720, 'height': 404, 'url': 'https://i.ytimg.com/vi/vidNew/720.jpg'},
            ],
          },
          {
            'id': 'vidNew',
            'title': 'Duplicate Should Skip',
            'duration': 125,
          },
          {
            'id': 'vidOld',
            'title': 'Older Video',
            'duration': 60,
          },
        ],
      });

      final parsed = FormatSelector.parseChannelVideosJson(raw, fallbackChannelId: 'UC_CH');
      expect(parsed.channelId, 'UC_CH');
      expect(parsed.channelName, 'My Awesome Channel');
      expect(parsed.avatarUrl, 'https://yt3.googleusercontent.com/avatar_best');
      expect(parsed.videos.map((v) => v.id).toList(), ['vidNew', 'vidOld']);
      expect(parsed.videos.first.thumbnailUrl, 'https://i.ytimg.com/vi/vidNew/720.jpg');
      expect(parsed.videos.first.durationText, '2:05');
      expect(parsed.videos.first.channelId, 'UC_CH');
    });

    test(
        'ProcessYtDlpRunner.buildChannelVideosArgs targets /channel/<id>/videos and /@handle/videos',
        () {
      final ucArgs = ProcessYtDlpRunner.buildChannelVideosArgs(
        channelId: 'UCuAXFkgsw1L7xaCfnd5JJOw',
        limit: 20,
        denoPath: '/usr/bin/deno',
      );
      expect(ucArgs, contains('--flat-playlist'));
      expect(ucArgs, contains('--lazy-playlist'));
      expect(ucArgs, contains('--dump-single-json'));
      expect(ucArgs, containsAllInOrder(['--playlist-end', '20']));
      expect(ucArgs.last, 'https://www.youtube.com/channel/UCuAXFkgsw1L7xaCfnd5JJOw/videos');

      final handleArgs = ProcessYtDlpRunner.buildChannelVideosArgs(
        channelId: '@RickAstleyYT',
        limit: 15,
      );
      expect(handleArgs.last, 'https://www.youtube.com/@RickAstleyYT/videos');
    });

    test(
        'ProcessYtDlpRunner.fetchChannelVideos falls back to cookies on cookieless error or bad JSON and throws ProcessException if both fail',
        () async {
      final calls = <List<String>>[];
      final fallbackRunner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (exe, args) async {
          calls.add(args);
          if (calls.length == 1) {
            return ProcessResult(0, 0, 'not valid json', '');
          }
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'channel_id': 'UC_FALLBACK',
              'channel': 'Fallback Channel',
              'entries': [
                {'id': 'fb1', 'title': 'Fallback Video', 'duration': 65},
              ],
            }),
            '',
          );
        },
      );

      final parsed = await fallbackRunner.fetchChannelVideos('UC_FALLBACK', limit: 10);
      expect(calls.length, 2);
      expect(calls[0].any((a) => a.contains('cookie')), isFalse);
      expect(calls[1], containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(parsed.channelName, 'Fallback Channel');
      expect(parsed.videos.single.id, 'fb1');

      final failingRunner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (_, __) async => ProcessResult(0, 1, '', 'boom'),
      );
      await expectLater(
        () => failingRunner.fetchChannelVideos('UC_FAIL'),
        throwsA(isA<ProcessException>()),
      );
    });
  });

  group('MyouProxyServer GET /api/channel/<id>/videos', () {
    late FakeChannelVideosRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      runner = FakeChannelVideosRunner(
        onFetchChannelVideos: (channelId, limit) async => ChannelVideosData(
          channelId: channelId,
          channelName: 'Creator Channel',
          avatarUrl: 'https://yt3.googleusercontent.com/avatar=s900',
          videos: const [
            RecommendedVideo(
              id: 'newestVid',
              title: 'Newest Upload',
              channel: 'Creator Channel',
              channelId: 'UC_CREATOR_123',
              thumbnailUrl: 'https://i.ytimg.com/vi/newestVid/hq720.jpg',
              durationSeconds: 300,
              durationText: '5:00',
            ),
            RecommendedVideo(
              id: 'olderVid',
              title: 'Older Upload',
              channel: 'Creator Channel',
              channelId: 'UC_CREATOR_123',
              thumbnailUrl: 'https://i.ytimg.com/vi/olderVid/hq720.jpg',
              durationSeconds: 120,
              durationText: '2:00',
            ),
          ],
        ),
      );
      proxy = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: runner,
        ),
      );
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
    });

    test(
        'GET /api/channel/<id>/videos returns newest-to-oldest videos, caches, refreshes, and validates ID',
        () async {
      final res = await getJson(
        proxy.boundHttpPort,
        '/api/channel/UC_CREATOR_123/videos?limit=15',
        client: http,
      );
      expect(res.statusCode, HttpStatus.ok);
      expect(res.json['channelId'], 'UC_CREATOR_123');
      expect(res.json['channelName'], 'Creator Channel');
      expect(res.json['avatarUrl'], 'https://yt3.googleusercontent.com/avatar=s900');
      final videos = (res.json['videos'] as List).cast<Map<String, dynamic>>();
      expect(videos.map((v) => v['id']).toList(), ['newestVid', 'olderVid']);
      expect(runner.channelCalls, 1);
      expect(runner.lastChannelLimit, 15);

      // Cached hit
      final r2 = await getJson(
        proxy.boundHttpPort,
        '/api/channel/UC_CREATOR_123/videos?limit=15',
        client: http,
      );
      expect(r2.statusCode, HttpStatus.ok);
      expect(runner.channelCalls, 1);

      // Forced refresh
      final r3 = await getJson(
        proxy.boundHttpPort,
        '/api/channel/UC_CREATOR_123/videos?limit=15&refresh=1',
        client: http,
      );
      expect(r3.statusCode, HttpStatus.ok);
      expect(runner.channelCalls, 2);

      // URL-encoded @handle route decodes cleanly
      final rHandle = await getJson(
        proxy.boundHttpPort,
        '/api/channel/%40RickAstleyYT/videos?limit=5',
        client: http,
      );
      expect(rHandle.statusCode, HttpStatus.ok);
      expect(runner.lastChannelId, '@RickAstleyYT');
      expect(rHandle.json['channelId'], '@RickAstleyYT');

      // Invalid channelId rejected with 400
      final rBad = await getJson(proxy.boundHttpPort, '/api/channel/bad!id/videos', client: http);
      expect(rBad.statusCode, HttpStatus.badRequest);
    });
  });
}
