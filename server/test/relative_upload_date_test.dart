import 'dart:convert';

import 'package:myou_server/format_selector.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

void main() {
  group('ProcessYtDlpRunner approximate_date extractor args', () {
    test('buildRecommendationArgs passes youtubetab:approximate_date before URL', () {
      final args = ProcessYtDlpRunner.buildRecommendationArgs(
        limit: 20,
        browser: 'chrome',
      );

      expect(args, containsAllInOrder(['--extractor-args', 'youtubetab:approximate_date']));
      expect(args.last, 'https://www.youtube.com');
    });

    test('buildChannelVideosArgs passes youtubetab:approximate_date before targetUrl', () {
      final args = ProcessYtDlpRunner.buildChannelVideosArgs(
        channelId: 'UCabc',
        limit: 20,
      );

      expect(args, containsAllInOrder(['--extractor-args', 'youtubetab:approximate_date']));
      expect(args.last, 'https://www.youtube.com/channel/UCabc/videos');
    });
  });

  group('FormatSelector upload timestamp & upload date extraction', () {
    test(
        'parseRecommendationsNdjson extracts timestamp, release_timestamp fallback, and upload_date',
        () {
      final line1 = jsonEncode({
        'id': 'vid1',
        'title': 'Direct Timestamp Video',
        'channel': 'Chan A',
        'channel_id': 'UC_A',
        'duration': 90,
        'timestamp': 1797465600,
        'upload_date': '20261217',
      });
      final line2 = jsonEncode({
        'id': 'vid2',
        'title': 'Release Timestamp Fallback Video',
        'channel': 'Chan B',
        'channel_id': 'UC_B',
        'duration': 120,
        'timestamp': null,
        'release_timestamp': 1796515200,
        'upload_date': '20261206',
      });

      final videos = FormatSelector.parseRecommendationsNdjson('$line1\n$line2');
      expect(videos, hasLength(2));

      expect(videos[0].uploadTimestamp, 1797465600);
      expect(videos[0].uploadDate, '20261217');
      expect(videos[0].toJson()['uploadTimestamp'], 1797465600);
      expect(videos[0].toJson()['uploadDate'], '20261217');

      expect(videos[1].uploadTimestamp, 1796515200);
      expect(videos[1].uploadDate, '20261206');
    });

    test('handles fractional timestamps, missing dates, and ignores upcoming release_timestamp',
        () {
      final lineFractional = jsonEncode({
        'id': 'vidFrac',
        'title': 'Fractional Timestamp',
        'channel': 'Chan',
        'duration': 60,
        'timestamp': 1797465600.0,
      });
      final lineMissing = jsonEncode({
        'id': 'vidMissing',
        'title': 'No Date Entry',
        'channel': 'Chan',
        'duration': 60,
      });
      final lineUpcoming = jsonEncode({
        'id': 'vidUpcoming',
        'title': 'Upcoming Premiere',
        'channel': 'Chan',
        'live_status': 'is_upcoming',
        'timestamp': null,
        'release_timestamp': 1899999999,
      });

      final videos = FormatSelector.parseRecommendationsNdjson(
        '$lineFractional\n$lineMissing\n$lineUpcoming',
      );
      expect(videos, hasLength(3));
      expect(videos[0].uploadTimestamp, 1797465600);
      expect(videos[0].uploadDate, '');
      expect(videos[1].uploadTimestamp, isNull);
      expect(videos[1].uploadDate, '');
      expect(videos[2].uploadTimestamp, isNull);
    });

    test('parseChannelVideosJson preserves uploadTimestamp and uploadDate on entries', () {
      final raw = jsonEncode({
        'channel': 'Test Channel - Videos',
        'channel_id': 'UC_TEST',
        'entries': [
          {
            'id': 'ch_vid1',
            'title': 'Channel Video With Approximate Date',
            'duration': 210,
            'timestamp': 1795737600,
            'upload_date': '20261127',
          },
        ],
      });

      final data = FormatSelector.parseChannelVideosJson(raw, fallbackChannelId: 'UC_TEST');
      expect(data.videos, hasLength(1));
      expect(data.videos.first.uploadTimestamp, 1795737600);
      expect(data.videos.first.uploadDate, '20261127');
    });
  });
}
