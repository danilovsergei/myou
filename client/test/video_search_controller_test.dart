import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:myou_client/ui/video_search_controller.dart';
import 'package:myou_protocol/myou_protocol.dart';

import 'test_helpers/fake_proxy_client.dart';

void main() {
  group('VideoSearchController', () {
    const channelA = SearchChannel(channelId: 'UC1', name: 'Alpha');
    const videoA = RecommendedVideo(
      id: 'v1',
      title: 'First Video',
      channel: 'Alpha',
      thumbnailUrl: '',
      durationSeconds: 60,
      durationText: '1:00',
    );
    const videoB = RecommendedVideo(
      id: 'v2',
      title: 'Second Video',
      channel: 'Beta',
      thumbnailUrl: '',
      durationSeconds: 90,
      durationText: '1:30',
    );

    test('ignores blank query and stores channels and videos on success', () async {
      var calls = 0;
      final proxy = FakeProxyClient(
        onSearch: (query, _, _) async {
          calls++;
          return const SearchResults(channels: [channelA], videos: [videoA]);
        },
      );
      final controller = VideoSearchController(proxyClient: proxy);
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
      });

      await controller.search('   ');
      expect(calls, 0);
      expect(controller.hasSearched, isFalse);

      await controller.search('  alpha  ');
      expect(calls, 1);
      expect(controller.hasSearched, isTrue);
      expect(controller.activeQuery, 'alpha');
      expect(controller.loading, isFalse);
      expect(controller.error, isNull);
      expect(controller.channels, [channelA]);
      expect(controller.videos, [videoA]);
      expect(controller.hasResults, isTrue);
    });

    test('guards against stale overlapping search responses', () async {
      final firstGate = Completer<SearchResults>();
      final proxy = FakeProxyClient(
        onSearch: (query, _, _) {
          if (query == 'first') return firstGate.future;
          return Future.value(const SearchResults(videos: [videoB]));
        },
      );
      final controller = VideoSearchController(proxyClient: proxy);
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
      });

      final f1 = controller.search('first');
      await controller.search('second');
      firstGate.complete(const SearchResults(videos: [videoA]));
      await f1;

      expect(controller.activeQuery, 'second');
      expect(controller.videos, [videoB]);
    });

    test('preserves previous results and stores error on refresh failure', () async {
      var shouldFail = false;
      final proxy = FakeProxyClient(
        onSearch: (_, _, _) async {
          if (shouldFail) throw StateError('network down');
          return const SearchResults(videos: [videoA]);
        },
      );
      final controller = VideoSearchController(proxyClient: proxy);
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
      });

      await controller.search('alpha');
      shouldFail = true;
      await controller.search('', refresh: true);

      expect(controller.hasResults, isTrue);
      expect(controller.videos, [videoA]);
      expect(controller.error, contains('network down'));
      expect(controller.loading, isFalse);
    });

    test('records error with empty results when initial search fails', () async {
      final proxy = FakeProxyClient(onSearch: (_, _, _) async => throw StateError('offline'));
      final controller = VideoSearchController(proxyClient: proxy);
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
      });

      await controller.search('alpha');
      expect(controller.hasResults, isFalse);
      expect(controller.error, contains('offline'));
    });
  });
}
