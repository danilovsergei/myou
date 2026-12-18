import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('ProxyClient.normalizeBaseUrl', () {
    test('normalizes bare host, host:port, and trailing slashes', () {
      expect(ProxyClient.normalizeBaseUrl('192.168.31.49'), 'http://192.168.31.49:8090');
      expect(ProxyClient.normalizeBaseUrl('192.168.31.49:8095/'), 'http://192.168.31.49:8095');
      expect(ProxyClient.normalizeBaseUrl('https://myou.local/'), 'https://myou.local');
      expect(ProxyClient.normalizeBaseUrl('  http://10.0.0.2:8090/  '), 'http://10.0.0.2:8090');
    });
  });

  group('ProxyClient API calls', () {
    test('fetchRecommendations parses videos JSON', () async {
      final mockHttp = MockClient((req) async {
        expect(req.url.path, '/api/recommendations');
        expect(req.url.queryParameters['limit'], '30');
        return http.Response(
          jsonEncode({
            'videos': [
              {
                'id': 'Inip__dqm5Q',
                'title': 'Sample Video',
                'channel': 'Channel A',
                'thumbnailUrl': 'https://i.ytimg.com/vi/Inip__dqm5Q/hqdefault.jpg',
                'durationSeconds': 49,
                'durationText': '0:49',
                'isLive': false,
              },
            ],
          }),
          200,
        );
      });

      final client = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: mockHttp,
      );
      final videos = await client.fetchRecommendations();

      expect(videos.length, 1);
      expect(videos.first.id, 'Inip__dqm5Q');
      expect(videos.first.title, 'Sample Video');
      expect(videos.first.channel, 'Channel A');
      expect(videos.first.durationText, '0:49');
    });

    test('resolveVideo parses videoStreams and audioUrl', () async {
      final mockHttp = MockClient((req) async {
        expect(req.url.path, '/api/resolve/abc123');
        return http.Response(
          jsonEncode({
            'youtubeId': 'abc123',
            'isLive': false,
            'durationSeconds': 125,
            'videoStreams': [
              {'height': 1080, 'formatId': '137', 'url': 'http://192.168.31.49:8090/stream/abc123?itag=137'},
              {'height': 720, 'formatId': '136', 'url': 'http://192.168.31.49:8090/stream/abc123?itag=136'},
            ],
            'audioUrl': 'http://192.168.31.49:8090/stream/abc123?itag=140',
          }),
          200,
        );
      });

      final client = ProxyClient(
        baseUrl: 'http://192.168.31.49:8090',
        httpClient: mockHttp,
      );
      final resolved = await client.resolveVideo('abc123');

      expect(resolved.youtubeId, 'abc123');
      expect(resolved.isLive, isFalse);
      expect(resolved.durationSeconds, 125);
      expect(resolved.videoStreams.length, 2);
      expect(resolved.videoStreams.first.height, 1080);
      expect(resolved.audioUrl, 'http://192.168.31.49:8090/stream/abc123?itag=140');
    });

    test('throws descriptive ProxyHttpException including status code on error', () async {
      final mockHttp = MockClient((req) async => http.Response('{"error":"boom"}', 502));
      final client = ProxyClient(baseUrl: 'http://192.168.31.49:8090', httpClient: mockHttp);

      expect(
        () => client.fetchRecommendations(),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 502)),
      );
    });

    test('persists and loads custom server URL via SharedPreferences', () async {
      final client1 = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      await client1.setBaseUrl('10.0.0.55:8092');
      expect(client1.baseUrl, 'http://10.0.0.55:8092');

      final client2 = ProxyClient(httpClient: MockClient((_) async => http.Response('{}', 200)));
      await client2.loadSavedBaseUrl();
      expect(client2.baseUrl, 'http://10.0.0.55:8092');
    });
  });
}
