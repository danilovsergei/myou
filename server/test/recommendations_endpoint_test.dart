import 'dart:io';

import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:test/test.dart';

import 'test_helpers/fake_ytdlp_runner.dart';
import 'test_helpers/http_test_client.dart';

void main() {
  group('MyouProxyServer /api/recommendations Innertube-first with yt-dlp fallback', () {
    test('returns Innertube recommendations with watch progress fields first', () async {
      final ytdlp = FakeYtDlpRunner();
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: ytdlp,
          browse: MyouBrowseFetchers(
              recommendations: ({required int limit}) async => [
                    const RecommendedVideo(
                      id: 'it_1',
                      title: 'Innertube Video',
                      channel: 'Chan',
                      thumbnailUrl: 'https://i.ytimg.com/vi/it_1/hq720.jpg',
                      durationSeconds: 1000,
                      durationText: '16:40',
                      watchedPercent: 42,
                      resumePositionSeconds: 420,
                    ),
                  ]),
        ),
      );
      await server.start();
      addTearDown(server.stop);

      final res = await getJson(server.boundHttpPort, '/api/recommendations?limit=5');
      final videos = (res.json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(res.statusCode, HttpStatus.ok);
      expect(ytdlp.recommendationsCalls, 0);
      expect(videos, hasLength(1));
      expect(videos.first['id'], 'it_1');
      expect(videos.first['watchedPercent'], 42);
      expect(videos.first['resumePositionSeconds'], 420);
    });

    test('falls back to yt-dlp when Innertube throws', () async {
      final ytdlp = FakeYtDlpRunner()
        ..recommendations = [
          const RecommendedVideo(
            id: 'yt_1',
            title: 'Fallback Video',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
          ),
        ];
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: ytdlp,
          browse: MyouBrowseFetchers(recommendations: ({required int limit}) async {
            throw const HttpException('boom');
          }),
        ),
      );
      await server.start();
      addTearDown(server.stop);

      final res = await getJson(server.boundHttpPort, '/api/recommendations?limit=5');
      final videos = (res.json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(res.statusCode, HttpStatus.ok);
      expect(ytdlp.recommendationsCalls, 1);
      expect(videos.first['id'], 'yt_1');
    });

    test('falls back to yt-dlp when Innertube returns empty list', () async {
      final ytdlp = FakeYtDlpRunner()
        ..recommendations = [
          const RecommendedVideo(
            id: 'yt_empty_fallback',
            title: 'Fallback Video',
            channel: 'Chan',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
          ),
        ];
      final server = MyouProxyServer.forTesting(
        config: MyouServerConfig(
          httpPort: 0,
          udpPort: 0,
        ),
        deps: MyouServerDeps(
          runner: ytdlp,
          browse: MyouBrowseFetchers(recommendations: ({required int limit}) async => const []),
        ),
      );
      await server.start();
      addTearDown(server.stop);

      final res = await getJson(server.boundHttpPort, '/api/recommendations?limit=5');
      final videos = (res.json['videos'] as List<dynamic>).cast<Map<String, dynamic>>();

      expect(res.statusCode, HttpStatus.ok);
      expect(ytdlp.recommendationsCalls, 1);
      expect(videos.first['id'], 'yt_empty_fallback');
    });
  });
}
