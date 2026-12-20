import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_client/services/proxy_client.dart';

void main() {
  test('fetchRelatedVideos requests /api/related/<id> with limit and refresh and parses videos', () async {
    http.Request? captured;
    final client = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((req) async {
        captured = req;
        return http.Response(
          jsonEncode({
            'videoId': 'vid123',
            'videos': [
              {
                'id': 'rel1',
                'title': 'Related Video 1',
                'channel': 'Rel Chan',
                'channelId': 'UC_REL',
                'thumbnailUrl': 'https://i.ytimg.com/vi/rel1/hqdefault.jpg',
                'durationSeconds': 185,
                'durationText': '3:05',
                'isLive': false,
                'uploadDate': '2d ago',
              },
            ],
            'cached': false,
          }),
          200,
        );
      }),
    );

    final videos = await client.fetchRelatedVideos('vid123', limit: 15, refresh: true);
    expect(captured, isNotNull);
    expect(captured!.method, 'GET');
    expect(
      captured!.url.toString(),
      'http://127.0.0.1:8090/api/related/vid123?limit=15&refresh=1',
    );
    expect(videos.length, 1);
    expect(videos.single.id, 'rel1');
    expect(videos.single.title, 'Related Video 1');
    expect(videos.single.durationSeconds, 185);
    expect(videos.single.uploadDate, '2d ago');

    client.dispose();
  });

  test('fetchRelatedVideos throws ProxyHttpException preserving server error text on non-200', () async {
    final client = ProxyClient(
      baseUrl: 'http://127.0.0.1:8090',
      httpClient: MockClient((_) async {
        return http.Response(jsonEncode({'error': 'upstream failed'}), 502);
      }),
    );

    await expectLater(
      client.fetchRelatedVideos('vid123'),
      throwsA(
        isA<ProxyHttpException>()
            .having((e) => e.statusCode, 'statusCode', 502)
            .having((e) => e.message, 'message', 'upstream failed'),
      ),
    );
    client.dispose();
  });
}
