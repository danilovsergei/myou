import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/ui/feed_formatters.dart';
import 'package:myou_client/ui/channel_screen.dart';
import 'package:myou_client/ui/feed_screen.dart';
import 'package:myou_client/ui/video_thumbnail_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_helpers/fake_proxy_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('formatRelativeUploadTime', () {
    final now = DateTime.utc(2026, 12, 18, 12, 0, 0);

    int epochForAgo(Duration ago) => now.subtract(ago).millisecondsSinceEpoch ~/ 1000;

    test('formats seconds, minutes, hours, days, months, and years', () {
      expect(
        formatRelativeUploadTime(
          uploadTimestamp: epochForAgo(const Duration(seconds: 30)),
          now: now,
        ),
        'Just now',
      );
      expect(
        formatRelativeUploadTime(
          uploadTimestamp: epochForAgo(const Duration(minutes: 1)),
          now: now,
        ),
        '1 minute ago',
      );
      expect(
        formatRelativeUploadTime(
          uploadTimestamp: epochForAgo(const Duration(minutes: 5)),
          now: now,
        ),
        '5 minutes ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(hours: 1)), now: now),
        '1 hour ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(hours: 4)), now: now),
        '4 hours ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 1)), now: now),
        '1 day ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 12)), now: now),
        '12 days ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 35)), now: now),
        '1 month ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 150)), now: now),
        '5 months ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 360)), now: now),
        '11 months ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 365)), now: now),
        '1 year ago',
      );
      expect(
        formatRelativeUploadTime(uploadTimestamp: epochForAgo(const Duration(days: 800)), now: now),
        '2 years ago',
      );
    });

    test('clamps future timestamps to Just now', () {
      final futureEpoch = now.add(const Duration(hours: 2)).millisecondsSinceEpoch ~/ 1000;
      expect(formatRelativeUploadTime(uploadTimestamp: futureEpoch, now: now), 'Just now');
    });

    test('falls back to YYYYMMDD uploadDate when uploadTimestamp is null', () {
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: '20261210', now: now),
        '8 days ago',
      );
    });

    test('returns empty string for null timestamp and empty or invalid uploadDate', () {
      expect(formatRelativeUploadTime(uploadTimestamp: null, uploadDate: '', now: now), '');
      expect(formatRelativeUploadTime(uploadTimestamp: null, uploadDate: 'invalid', now: now), '');
      expect(formatRelativeUploadTime(uploadTimestamp: null, uploadDate: '2026+101', now: now), '');
    });
  });

  group('RecommendedVideo JSON parsing', () {
    test('parses uploadTimestamp and uploadDate and defaults cleanly when absent', () {
      final withDate = RecommendedVideo.fromJson({
        'id': 'v1',
        'title': 'With Date',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 60,
        'durationText': '1:00',
        'uploadTimestamp': 1797465600,
        'uploadDate': '20261217',
      });
      expect(withDate.uploadTimestamp, 1797465600);
      expect(withDate.uploadDate, '20261217');

      final withoutDate = RecommendedVideo.fromJson({
        'id': 'v2',
        'title': 'No Date',
        'channel': 'Chan',
        'thumbnailUrl': '',
        'durationSeconds': 60,
        'durationText': '1:00',
      });
      expect(withoutDate.uploadTimestamp, isNull);
      expect(withoutDate.uploadDate, '');
    });
  });

  group('VideoThumbnailCard & FeedScreen relative upload time UI', () {
    testWidgets('showChannelRow=true shows Channel • N days ago when date exists', (tester) async {
      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      final video = RecommendedVideo(
        id: 'v1',
        title: 'Sample Video',
        channel: 'Channel Name',
        thumbnailUrl: '',
        durationSeconds: 120,
        durationText: '2:00',
        uploadTimestamp: twoDaysAgo,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: video, compact: true, showChannelRow: true),
          ),
        ),
      );

      expect(find.text('Channel Name'), findsOneWidget);
      expect(find.text(' • 2 days ago'), findsOneWidget);
    });

    testWidgets(
      'showChannelRow=true omits bullet when channel is empty and keeps upload date visible for long channel',
      (tester) async {
        final twoDaysAgo =
            DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
        final emptyChannelVideo = RecommendedVideo(
          id: 'v_empty_chan',
          title: 'Sample Video',
          channel: '',
          thumbnailUrl: '',
          durationSeconds: 120,
          durationText: '2:00',
          uploadTimestamp: twoDaysAgo,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VideoThumbnailCard(
                video: emptyChannelVideo,
                compact: true,
                showChannelRow: true,
              ),
            ),
          ),
        );
        expect(find.text('2 days ago'), findsOneWidget);
        expect(find.textContaining('•'), findsNothing);

        final longChannelVideo = RecommendedVideo(
          id: 'v_long_chan',
          title: 'Sample Video',
          channel: 'Extremely Long Channel Name That Would Overflow Single Line Without Flexible',
          thumbnailUrl: '',
          durationSeconds: 120,
          durationText: '2:00',
          uploadTimestamp: twoDaysAgo,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 320,
                child: VideoThumbnailCard(
                  video: longChannelVideo,
                  compact: true,
                  showChannelRow: true,
                ),
              ),
            ),
          ),
        );
        expect(find.text(' • 2 days ago'), findsOneWidget);
      },
    );

    testWidgets('showChannelRow=true omits bullet when missing date or live stream', (
      tester,
    ) async {
      const noDateVideo = RecommendedVideo(
        id: 'v2',
        title: 'No Date Video',
        channel: 'Channel Name',
        thumbnailUrl: '',
        durationSeconds: 60,
        durationText: '1:00',
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: noDateVideo, compact: true, showChannelRow: true),
          ),
        ),
      );
      expect(find.text('Channel Name'), findsOneWidget);
      expect(find.textContaining('•'), findsNothing);

      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      final liveVideo = RecommendedVideo(
        id: 'v3',
        title: 'Live Stream',
        channel: 'Live Channel',
        thumbnailUrl: '',
        durationSeconds: null,
        durationText: 'LIVE',
        isLive: true,
        uploadTimestamp: twoDaysAgo,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoThumbnailCard(video: liveVideo, compact: true, showChannelRow: true),
          ),
        ),
      );
      expect(find.text('Live Channel'), findsOneWidget);
      expect(find.textContaining('ago'), findsNothing);
    });

    testWidgets(
      'showChannelRow=false shows relative date under title when present and omits when missing/live',
      (tester) async {
        final twoDaysAgo =
            DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
        final channelVideo = RecommendedVideo(
          id: 'v4',
          title: 'Channel Card Video',
          channel: 'Author',
          thumbnailUrl: '',
          durationSeconds: 90,
          durationText: '1:30',
          uploadTimestamp: twoDaysAgo,
        );

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VideoThumbnailCard(video: channelVideo, compact: true, showChannelRow: false),
            ),
          ),
        );
        expect(find.text('Channel Card Video'), findsOneWidget);
        expect(find.text('2 days ago'), findsOneWidget);

        final liveChannelVideo = RecommendedVideo(
          id: 'v5',
          title: 'Live Channel Video',
          channel: 'Author',
          thumbnailUrl: '',
          durationSeconds: null,
          durationText: 'LIVE',
          isLive: true,
          uploadTimestamp: twoDaysAgo,
        );
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: VideoThumbnailCard(
                video: liveChannelVideo,
                compact: true,
                showChannelRow: false,
              ),
            ),
          ),
        );
        expect(find.text('Live Channel Video'), findsOneWidget);
        expect(find.text('2 days ago'), findsNothing);
      },
    );

    testWidgets('FeedScreen shows Tech Channel • 3 hours ago on main video list', (tester) async {
      final threeHoursAgo =
          DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 3, minutes: 5))
              .millisecondsSinceEpoch ~/
          1000;
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => [
          RecommendedVideo(
            id: 'v_feed',
            title: 'Feed Video Title',
            channel: 'Tech Channel',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
            uploadTimestamp: threeHoursAgo,
          ),
        ],
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: false, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Feed Video Title'), findsOneWidget);
      expect(find.text('Tech Channel'), findsOneWidget);
      expect(find.text(' • 3 hours ago'), findsOneWidget);
    });

    testWidgets('FeedScreen TV 960x540 grid renders 2-line titles + upload dates without overflow', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(960, 540);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final twoDaysAgo =
          DateTime.now().toUtc().subtract(const Duration(days: 2)).millisecondsSinceEpoch ~/ 1000;
      final client = FakeProxyClient(
        onRecommendations: (_, _) async => [
          RecommendedVideo(
            id: 'tv_v1',
            title:
                'A Very Long Two Line Video Title For Standard 960x540 Android TV Logical Viewport',
            channel: 'TV Channel',
            thumbnailUrl: '',
            durationSeconds: 300,
            durationText: '5:00',
            uploadTimestamp: twoDaysAgo,
          ),
        ],
      );
      addTearDown(client.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: FeedScreen(proxyClient: client, isTv: true, onSelectVideo: (_) {}),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('TV Channel'), findsOneWidget);
      expect(find.text(' • 2 days ago'), findsOneWidget);
    });

    testWidgets(
      'ChannelScreen phone list & TV 960x540 grid render relative upload dates without overflow',
      (tester) async {
        final fiveDaysAgo =
            DateTime.now().toUtc().subtract(const Duration(days: 5)).millisecondsSinceEpoch ~/ 1000;
        final client = FakeProxyClient(
          onChannelVideos: (_, _, _) async => ChannelVideosData(
            channelId: 'UC_CH',
            channelName: 'Creator Channel',
            avatarUrl: '',
            videos: [
              RecommendedVideo(
                id: 'ch_1',
                title:
                    'Channel Two Line Title Tested At Standard Android TV Logical Resolution 960x540',
                channel: 'Creator Channel',
                channelId: 'UC_CH',
                thumbnailUrl: '',
                durationSeconds: 240,
                durationText: '4:00',
                uploadTimestamp: fiveDaysAgo,
              ),
            ],
          ),
        );
        addTearDown(client.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: ChannelScreen(
              key: const ValueKey('phone_channel'),
              channelId: 'UC_CH',
              initialChannelName: 'Creator Channel',
              proxyClient: client,
              isTv: false,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('5 days ago'), findsOneWidget);

        tester.view.physicalSize = const Size(960, 540);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          MaterialApp(
            home: ChannelScreen(
              key: const ValueKey('tv_channel'),
              channelId: 'UC_CH',
              initialChannelName: 'Creator Channel',
              proxyClient: client,
              isTv: true,
              onSelectVideo: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('5 days ago'), findsOneWidget);
      },
    );
  });

  group('upload date formatters', () {
    test('formatUploadDate formats YYYYMMDD and handles empty or malformed values', () {
      expect(formatUploadDate('20091025'), 'Oct 25, 2009');
      expect(formatUploadDate('20260105'), 'Jan 5, 2026');
      expect(formatUploadDate(''), '');
      expect(formatUploadDate('invalid'), '');
    });

    test('formatRelativeUploadTime passes through Innertube relative dates', () {
      expect(
        formatRelativeUploadTime(uploadTimestamp: null, uploadDate: 'Streamed 2 days ago'),
        'Streamed 2 days ago',
      );
    });
  });
}
