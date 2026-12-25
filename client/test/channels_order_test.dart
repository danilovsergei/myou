import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/ui/feed_formatters.dart';
import 'package:myou_client/services/proxy_client.dart';
import 'test_helpers/channel_fixtures.dart';

void main() {
  const chA = testChannelA;
  const chB = testChannelB;
  const chC = testChannelC;
  const chD = testChannelD;

  group('WatchedChannelSummary', () {
    test('parses isPinned with false default and computes stableKey', () {
      final pinned = WatchedChannelSummary.fromJson({
        'channelId': chA,
        'name': 'Alpha',
        'isPinned': true,
      });
      expect(pinned.isPinned, isTrue);
      expect(pinned.stableKey, chA);

      final nameOnly = WatchedChannelSummary.fromJson({'name': 'Name Only'});
      expect(nameOnly.isPinned, isFalse);
      expect(nameOnly.stableKey, 'Name Only');
    });
  });

  group('ProxyClient watched channels API', () {
    test('requests /api/channels with limit and refresh and parses response', () async {
      final requestedUris = <Uri>[];
      final mockClient = MockClient((req) async {
        requestedUris.add(req.url);
        return http.Response(
          jsonEncode({
            'channels': [
              {
                'channelId': 'UC1234567890123456789012',
                'name': 'Adam Bobrow',
                'avatarUrl': '//yt3.ggpht.com/adam.jpg',
                'isSubscribed': true,
                'watchCount': 55,
                'hasNewVideos': true,
                'newVideoCount': 1,
                'latestUploadAt': '2026-12-22T08:00:00Z',
              },
            ],
            'total': 1,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final client = ProxyClient(baseUrl: 'http://127.0.0.1:8090', httpClient: mockClient);
      addTearDown(client.dispose);

      final channels = await client.fetchWatchedChannels(limit: 50, refresh: true);
      expect(requestedUris.single.path, '/api/channels');
      expect(requestedUris.single.queryParameters['limit'], '50');
      expect(requestedUris.single.queryParameters['refresh'], '1');
      expect(channels.single.name, 'Adam Bobrow');
      expect(channels.single.avatarUrl, 'https://yt3.ggpht.com/adam.jpg');
      expect(channels.single.hasNewVideos, isTrue);
      expect(channels.single.newVideoCount, 1);
    });

    test('throws ProxyHttpException on non-200 response', () async {
      final client = ProxyClient(
        baseUrl: 'http://127.0.0.1:8090',
        httpClient: MockClient((_) async => http.Response('{"error":"boom"}', 503)),
      );
      addTearDown(client.dispose);

      await expectLater(
        () => client.fetchWatchedChannels(),
        throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 503)),
      );
    });

    test(
      'sends POST /api/channels/hide and POST /api/channels/order and throws on error',
      () async {
        final seen = <({String path, Map<String, dynamic> body})>[];
        var statusToReturn = 200;
        final client = ProxyClient(
          baseUrl: 'http://127.0.0.1:8090',
          httpClient: MockClient((req) async {
            seen.add((path: req.url.path, body: jsonDecode(req.body) as Map<String, dynamic>));
            return http.Response(
              statusToReturn == 200 ? '{"status":"ok"}' : '{"error":"bad"}',
              statusToReturn,
            );
          }),
        );
        addTearDown(client.dispose);

        await client.hideWatchedChannel(channelId: chA, name: 'Alpha');
        await client.updatePinnedChannels([chB, chA]);

        expect(seen[0].path, '/api/channels/hide');
        expect(seen[0].body, {'channelId': chA, 'name': 'Alpha'});
        expect(seen[1].path, '/api/channels/order');
        expect(seen[1].body, {
          'pinnedChannelIds': [chB, chA],
        });

        statusToReturn = 500;
        await expectLater(
          () => client.hideWatchedChannel(channelId: chA, name: 'Alpha'),
          throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 500)),
        );
        await expectLater(
          () => client.updatePinnedChannels([chA]),
          throwsA(isA<ProxyHttpException>().having((e) => e.statusCode, 'statusCode', 500)),
        );
      },
    );
  });

  group('computeReorderedPinnedChannels', () {
    final noopSample = [
      const WatchedChannelSummary(channelId: chA, name: 'Alpha Channel', watchCount: 20),
      const WatchedChannelSummary(channelId: chB, name: 'Beta Channel', watchCount: 10),
    ];

    test(
      'pins unpinned dragged to top, inserts between pins, reorders pins, and unpins below zone',
      () {
        // Drag unpinned chC (index 2) to top (index 0) -> pins chC.
        final step1 = computeReorderedPinnedChannels(sampleOrderedChannels(), 2, 0);
        expect(step1.pinnedIds, [chC]);
        expect(step1.channels.first.channelId, chC);
        expect(step1.channels.first.isPinned, isTrue);

        // Drag unpinned chD (index 3) to top (index 0) -> pins [chD, chC].
        final step2 = computeReorderedPinnedChannels(step1.channels, 3, 0);
        expect(step2.pinnedIds, [chD, chC]);
        expect(step2.channels.take(2).map((c) => c.channelId).toList(), [chD, chC]);

        // Drag unpinned chB (index 3) between chD and chC (newIndex = 1) -> pins [chD, chB, chC].
        final step3 = computeReorderedPinnedChannels(step2.channels, 3, 1);
        expect(step3.pinnedIds, [chD, chB, chC]);

        // Reorder pinned chC (index 2) to index 0 -> pins [chC, chD, chB].
        final step4 = computeReorderedPinnedChannels(step3.channels, 2, 0);
        expect(step4.pinnedIds, [chC, chD, chB]);

        // Drag pinned chC (index 0) below pinned zone (Flutter newIndex = 4 -> adjusted 3) -> unpins chC.
        final step5 = computeReorderedPinnedChannels(step4.channels, 0, 4);
        expect(step5.pinnedIds, [chD, chB]);
        expect(step5.channels.firstWhere((c) => c.channelId == chC).isPinned, isFalse);
      },
    );

    test('pins unpinned channel dropped right below a single pinned channel', () {
      final result = computeReorderedPinnedChannels(sampleOrderedChannels(aPinned: true), 2, 1);
      expect(result.pinnedIds, [chA, chC]);
      expect(result.channels.take(2).map((c) => c.channelId).toList(), [chA, chC]);
      expect(result.channels[1].isPinned, isTrue);
    });

    test('promotes and pins unpinned channel dragged up with zero existing pins', () {
      final result = computeReorderedPinnedChannels(sampleOrderedChannels(), 3, 1);
      expect(result.pinnedIds, [chD]);
      expect(result.channels.first.channelId, chD);
      expect(result.channels.first.isPinned, isTrue);
    });

    test(
      'promotes and pins unpinned channel dragged up past unpinned neighbors below pinned zone',
      () {
        final result = computeReorderedPinnedChannels(sampleOrderedChannels(aPinned: true), 3, 2);
        expect(result.pinnedIds, [chA, chD]);
        expect(result.channels.take(2).map((c) => c.channelId).toList(), [chA, chD]);
        expect(result.channels[1].isPinned, isTrue);
      },
    );

    test('dragging an unpinned channel down leaves list unchanged', () {
      final initial = sampleOrderedChannels(aPinned: true);
      final result = computeReorderedPinnedChannels(initial, 1, 4);
      expect(identical(result.channels, initial), isTrue);
      expect(result.pinnedIds, [chA]);
    });

    test('treats no-op drag on item 0 with zero pins as unchanged', () {
      final noop0 = computeReorderedPinnedChannels(noopSample, 0, 0);
      expect(identical(noop0.channels, noopSample), isTrue);
      expect(noop0.pinnedIds, isEmpty);

      final noop1 = computeReorderedPinnedChannels(noopSample, 0, 1);
      expect(identical(noop1.channels, noopSample), isTrue);
      expect(noop1.pinnedIds, isEmpty);
    });
  });
}
