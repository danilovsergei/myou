import 'dart:convert';
import 'dart:io';

import 'package:myou_server/format_selector.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeChannelAndManifestRunner implements YtDlpRunner, ChannelVideosRunner {
  int manifestCalls = 0;
  int channelCalls = 0;
  String? lastChannelId;
  int? lastLimit;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async {
    manifestCalls++;
    return {
      'id': videoId,
      'title': 'Manifest Video Title',
      'channel': 'Creator Channel',
      'channel_id': 'UC_CREATOR_123',
      'description': 'Full video description\nLine 2',
      'upload_date': '20250412',
      'is_live': false,
      'duration': 185,
      'formats': [
        {
          'format_id': '137',
          'height': 1080,
          'vcodec': 'avc1.640028',
          'acodec': 'none',
          'protocol': 'https',
          'url': 'https://rr1.googlevideo.com/v1080',
        },
        {
          'format_id': '140',
          'vcodec': 'none',
          'acodec': 'mp4a.40.2',
          'abr': 128.0,
          'protocol': 'https',
          'url': 'https://rr1.googlevideo.com/a140',
        },
      ],
    };
  }

  @override
  Future<ChannelVideosData> fetchChannelVideos(String channelId, {int limit = 30}) async {
    channelCalls++;
    lastChannelId = channelId;
    lastLimit = limit;
    return ChannelVideosData(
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
    );
  }
}

void main() {
  group('Metadata extraction & channel parsing', () {
    test('FormatSelector.selectStreams extracts title, channel, channelId, description, uploadDate', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'dQw4w9WgXcQ',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'title': 'Never Gonna Give You Up',
          'channel': 'Rick Astley',
          'channel_id': 'UCuAXFkgsw1L7xaCfnd5JJOw',
          'description': 'Official video description.',
          'upload_date': '20091025',
          'duration': 213,
          'formats': [
            {
              'format_id': '18',
              'height': 360,
              'vcodec': 'avc1.42001E',
              'acodec': 'mp4a.40.2',
              'protocol': 'https',
              'url': 'https://example.com/18',
            },
          ],
        },
      );

      expect(resolved.title, 'Never Gonna Give You Up');
      expect(resolved.channel, 'Rick Astley');
      expect(resolved.channelId, 'UCuAXFkgsw1L7xaCfnd5JJOw');
      expect(resolved.description, 'Official video description.');
      expect(resolved.uploadDate, '20091025');
    });

    test('FormatSelector.parseRecommendationsNdjson includes channelId with uploader_id fallback', () {
      final ndjson = [
        jsonEncode({
          'id': 'v1',
          'title': 'First',
          'channel': 'Ch One',
          'channel_id': 'UC_ONE',
          'duration': 60,
        }),
        jsonEncode({
          'id': 'v2',
          'title': 'Second',
          'uploader': 'Ch Two',
          'uploader_id': '@ch_two',
          'duration': 90,
        }),
      ].join('\n');

      final list = FormatSelector.parseRecommendationsNdjson(ndjson);
      expect(list.length, 2);
      expect(list[0].channelId, 'UC_ONE');
      expect(list[1].channelId, '@ch_two');
    });

    test('FormatSelector.parseChannelVideosJson strips - Videos, picks avatar over banner, and preserves order', () {
      final raw = jsonEncode({
        'id': 'UC_CH',
        'channel_id': 'UC_CH',
        'title': 'My Awesome Channel - Videos',
        'thumbnails': [
          {'id': 'banner_uncropped', 'url': 'https://yt3.googleusercontent.com/banner'},
          {'id': '7', 'width': 900, 'height': 900, 'url': 'https://yt3.googleusercontent.com/sq900'},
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

    test('ProcessYtDlpRunner.buildChannelVideosArgs targets /channel/<id>/videos and /@handle/videos', () {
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

    test('ProcessYtDlpRunner.fetchChannelVideos falls back to cookies on cookieless error or bad JSON and throws ProcessException if both fail', () async {
      final calls = <List<String>>[];
      final fallbackRunner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpOverride: '/usr/bin/yt-dlp',
        denoOverride: '/usr/bin/deno',
        processRunnerOverride: (exe, args) async {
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
        ytdlpOverride: '/usr/bin/yt-dlp',
        denoOverride: '/usr/bin/deno',
        processRunnerOverride: (_, __) async => ProcessResult(0, 1, '', 'boom'),
      );
      await expectLater(
        () => failingRunner.fetchChannelVideos('UC_FAIL'),
        throwsA(isA<ProcessException>()),
      );
    });
  });

  group('MyouProxyServer channel & resolve metadata API', () {
    late _FakeChannelAndManifestRunner runner;
    late MyouProxyServer proxy;
    late HttpClient http;

    setUp(() async {
      runner = _FakeChannelAndManifestRunner();
      proxy = MyouProxyServer(httpPort: 0, udpPort: 0, runner: runner);
      await proxy.start();
      http = HttpClient();
    });

    tearDown(() async {
      http.close(force: true);
      await proxy.stop();
    });

    Future<(int, Map<String, dynamic>)> getJson(String path) async {
      final req = await http.getUrl(Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}$path'));
      final resp = await req.close();
      final body = await utf8.decodeStream(resp);
      return (resp.statusCode, jsonDecode(body) as Map<String, dynamic>);
    }

    test('GET /api/resolve/<id> returns title, channel, channelId, description, uploadDate', () async {
      final (status, json) = await getJson('/api/resolve/vidMeta1');
      expect(status, HttpStatus.ok);
      expect(json['title'], 'Manifest Video Title');
      expect(json['channel'], 'Creator Channel');
      expect(json['channelId'], 'UC_CREATOR_123');
      expect(json['description'], 'Full video description\nLine 2');
      expect(json['uploadDate'], '20250412');
    });

    test('GET /api/channel/<id>/videos returns newest-to-oldest videos, caches, refreshes, and validates ID', () async {
      final (status, json) = await getJson('/api/channel/UC_CREATOR_123/videos?limit=15');
      expect(status, HttpStatus.ok);
      expect(json['channelId'], 'UC_CREATOR_123');
      expect(json['channelName'], 'Creator Channel');
      expect(json['avatarUrl'], 'https://yt3.googleusercontent.com/avatar=s900');
      final videos = (json['videos'] as List).cast<Map<String, dynamic>>();
      expect(videos.map((v) => v['id']).toList(), ['newestVid', 'olderVid']);
      expect(runner.channelCalls, 1);
      expect(runner.lastLimit, 15);

      // Cached hit
      final (s2, _) = await getJson('/api/channel/UC_CREATOR_123/videos?limit=15');
      expect(s2, HttpStatus.ok);
      expect(runner.channelCalls, 1);

      // Forced refresh
      final (s3, _) = await getJson('/api/channel/UC_CREATOR_123/videos?limit=15&refresh=1');
      expect(s3, HttpStatus.ok);
      expect(runner.channelCalls, 2);

      // URL-encoded @handle route decodes cleanly
      final (sHandle, handleJson) = await getJson('/api/channel/%40RickAstleyYT/videos?limit=5');
      expect(sHandle, HttpStatus.ok);
      expect(runner.lastChannelId, '@RickAstleyYT');
      expect(handleJson['channelId'], '@RickAstleyYT');

      // Invalid channelId rejected with 400
      final (sBad, _) = await getJson('/api/channel/bad!id/videos');
      expect(sBad, HttpStatus.badRequest);
    });
  });
}
