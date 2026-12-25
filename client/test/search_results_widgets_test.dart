import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/ui/search_results_widgets.dart';
import 'package:myou_client/ui/video_search_controller.dart';

import 'test_helpers/fake_proxy_client.dart';

Widget _wrapBody({
  required VideoSearchController controller,
  required FocusNode queryButtonFocusNode,
  required FocusNode firstResultFocusNode,
  required FocusNode retryFocusNode,
  required bool isTv,
  Future<void> Function({bool refresh})? onRetry,
  void Function(SearchChannel)? onOpenChannel,
  ValueChanged<RecommendedVideo>? onSelectVideo,
}) {
  return MaterialApp(
    home: Scaffold(
      body: ListenableBuilder(
        listenable: controller,
        builder: (_, _) => SearchResultsBody(
          controller: controller,
          isTv: isTv,
          queryButtonFocusNode: queryButtonFocusNode,
          firstResultFocusNode: firstResultFocusNode,
          retryFocusNode: retryFocusNode,
          onRetry: onRetry ?? ({refresh = false}) async {},
          onOpenChannel: onOpenChannel ?? (_) {},
          onSelectVideo: onSelectVideo ?? (_) {},
        ),
      ),
    ),
  );
}

void main() {
  group('SearchResultsBody', () {
    testWidgets('shows idle hint, loading spinner, error retry, and empty message', (tester) async {
      final proxy = FakeProxyClient();
      final controller = VideoSearchController(proxyClient: proxy);
      final queryNode = FocusNode();
      final firstNode = FocusNode();
      final retryNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
        queryNode.dispose();
        firstNode.dispose();
        retryNode.dispose();
      });

      await tester.pumpWidget(
        _wrapBody(
          controller: controller,
          queryButtonFocusNode: queryNode,
          firstResultFocusNode: firstNode,
          retryFocusNode: retryNode,
          isTv: false,
        ),
      );
      expect(find.text('Search YouTube videos'), findsOneWidget);

      await tester.pumpWidget(
        _wrapBody(
          controller: controller,
          queryButtonFocusNode: queryNode,
          firstResultFocusNode: firstNode,
          retryFocusNode: retryNode,
          isTv: true,
        ),
      );
      expect(find.text('Hold OK anywhere to voice search'), findsOneWidget);

      final searchGate = Completer<SearchResults>();
      proxy.onSearch = (_, _, _) => searchGate.future;
      final pending = controller.search('flutter');
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      searchGate.complete(const SearchResults());
      await pending;
      await tester.pump();
      expect(find.text('No results found for "flutter".'), findsOneWidget);

      proxy.onSearch = (_, _, _) async => throw StateError('server offline');
      await controller.search('offline');
      await tester.pump();

      var retried = false;
      await tester.pumpWidget(
        _wrapBody(
          controller: controller,
          queryButtonFocusNode: queryNode,
          firstResultFocusNode: firstNode,
          retryFocusNode: retryNode,
          isTv: false,
          onRetry: ({refresh = false}) async => retried = refresh,
        ),
      );
      expect(find.textContaining('server offline'), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_retry_button')));
      expect(retried, isTrue);
    });

    testWidgets('renders channels and videos on phone and triggers callbacks', (tester) async {
      const channel = SearchChannel(
        channelId: 'UCabc',
        name: 'Myou Lab',
        handle: '@myoulab',
        subscriberCount: 12000,
      );
      const video = RecommendedVideo(
        id: 'vid1',
        title: 'Dart Tricks',
        channel: 'Myou Lab',
        thumbnailUrl: '',
        durationSeconds: 120,
        durationText: '2:00',
      );
      final proxy = FakeProxyClient(
        onSearch: (_, _, _) async => const SearchResults(channels: [channel], videos: [video]),
      );
      final controller = VideoSearchController(proxyClient: proxy);
      final queryNode = FocusNode();
      final firstNode = FocusNode();
      final retryNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
        queryNode.dispose();
        firstNode.dispose();
        retryNode.dispose();
      });
      await controller.search('dart');

      SearchChannel? opened;
      RecommendedVideo? picked;

      await tester.pumpWidget(
        _wrapBody(
          controller: controller,
          queryButtonFocusNode: queryNode,
          firstResultFocusNode: firstNode,
          retryFocusNode: retryNode,
          isTv: false,
          onOpenChannel: (c) => opened = c,
          onSelectVideo: (v) => picked = v,
        ),
      );

      expect(find.text('CHANNEL'), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_channel_UCabc')));
      expect(opened?.channelId, 'UCabc');

      await tester.tap(find.text('Dart Tricks'));
      expect(picked?.id, 'vid1');
    });

    testWidgets('renders channels and videos in TV grid layout and handles retry', (tester) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      const channel = SearchChannel(
        channelId: 'UCtv',
        name: 'TV Lab',
        handle: '@tvlab',
        subscriberCount: 5000,
      );
      const video = RecommendedVideo(
        id: 'tv1',
        title: 'TV Video',
        channel: 'TV Lab',
        thumbnailUrl: '',
        durationSeconds: 90,
        durationText: '1:30',
      );
      final proxy = FakeProxyClient(
        onSearch: (_, _, _) async => const SearchResults(channels: [channel], videos: [video]),
      );
      final controller = VideoSearchController(proxyClient: proxy);
      final queryNode = FocusNode();
      final firstNode = FocusNode();
      final retryNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        proxy.dispose();
        queryNode.dispose();
        firstNode.dispose();
        retryNode.dispose();
      });
      await controller.search('tv');

      SearchChannel? opened;
      RecommendedVideo? picked;
      var tvRetried = false;

      await tester.pumpWidget(
        _wrapBody(
          controller: controller,
          queryButtonFocusNode: queryNode,
          firstResultFocusNode: firstNode,
          retryFocusNode: retryNode,
          isTv: true,
          onRetry: ({refresh = false}) async => tvRetried = refresh,
          onOpenChannel: (c) => opened = c,
          onSelectVideo: (v) => picked = v,
        ),
      );
      expect(find.byKey(const Key('search_tv_grid')), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_channel_UCtv')));
      expect(opened?.channelId, 'UCtv');
      await tester.tap(find.text('TV Video'));
      expect(picked?.id, 'tv1');

      proxy.onSearch = (_, _, _) async => throw StateError('tv offline');
      await controller.search('broken');
      await tester.pump();
      expect(find.textContaining('tv offline'), findsOneWidget);
      await tester.tap(find.byKey(const Key('search_retry_button')));
      expect(tvRetried, isTrue);
    });
  });
}
