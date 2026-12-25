import 'dart:convert';
import 'dart:io';

import 'package:myou_server/format_selector.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

void main() {
  group('FormatSelector non-video entry filtering', () {
    test('skips YoutubeTab channel/playlist entries, bare UC channel IDs, and keeps real videos',
        () {
      final ndjson = [
        // Exact Pongfinity channel entry observed in live yt-dlp search output
        jsonEncode({
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          '_type': 'url',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity',
        }),
        // Handle, custom, user, playlist, and feed non-video entries
        jsonEncode({
          'id': '@pongfinity',
          '_type': 'url',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/@pongfinity',
          'title': 'Pongfinity Handle',
        }),
        jsonEncode({
          'id': 'pongfinity_custom',
          'url': 'https://www.youtube.com/c/Pongfinity',
          'title': 'Pongfinity Custom',
        }),
        jsonEncode({
          'id': 'pongfinity_user',
          'url': 'https://www.youtube.com/user/Pongfinity',
          'title': 'Pongfinity User',
        }),
        jsonEncode({
          'id': 'PL1234567890abcdef',
          '_type': 'playlist',
          'ie_key': 'YoutubePlaylist',
          'url': 'https://www.youtube.com/playlist?list=PL1234567890abcdef',
          'title': 'Best of Pongfinity',
        }),
        jsonEncode({
          'id': 'feed_subs',
          'url': 'https://www.youtube.com/feed/subscriptions',
          'title': 'Subscriptions Feed',
        }),
        // Bare 24-char UC channel ID with no ie_key or url
        jsonEncode({
          'id': 'UC_368FANcHhkhZ7oVqkW86A',
          'title': 'TableTennisDaily',
        }),
        // Real playable videos (with ie_key/url, minimal, and shorts)
        jsonEncode({
          'id': 'MhiTtP20I8Q',
          '_type': 'url',
          'ie_key': 'Youtube',
          'url': 'https://www.youtube.com/watch?v=MhiTtP20I8Q',
          'title': 'Watch this before buying your first racket',
          'channel': 'Pongfinity',
          'duration': 612,
        }),
        jsonEncode({
          'id': '1xipg02Wu8s',
          'title': 'Minimal valid video entry',
          'channel': 'Fireship',
        }),
        jsonEncode({
          'id': 'abc123XYZ_-',
          'ie_key': 'Youtube',
          'url': 'https://www.youtube.com/shorts/abc123XYZ_-',
          'title': 'Short trick shot',
          'channel': 'Pongfinity',
        }),
      ].join('\n');

      final videos = FormatSelector.parseRecommendationsNdjson(ndjson);
      expect(videos.map((v) => v.id).toList(), [
        'MhiTtP20I8Q',
        '1xipg02Wu8s',
        'abc123XYZ_-',
      ]);
    });

    test('ProcessYtDlpRunner.searchVideos filters out channel entries from yt-dlp output',
        () async {
      final ndjson = [
        jsonEncode({
          'id': 'UCcILXXthGExGeKAQLAIUaFQ',
          '_type': 'url',
          'ie_key': 'YoutubeTab',
          'url': 'https://www.youtube.com/channel/UCcILXXthGExGeKAQLAIUaFQ',
          'title': 'Pongfinity',
        }),
        jsonEncode({
          'id': '-IHzsbRSabE',
          '_type': 'url',
          'ie_key': 'Youtube',
          'url': 'https://www.youtube.com/watch?v=-IHzsbRSabE',
          'title': "World's Easiest Trickshots",
          'channel': 'Pongfinity',
          'duration': 480,
        }),
      ].join('\n');

      final runner = ProcessYtDlpRunner(
        processRunner: (_, __) async => ProcessResult(0, 0, ndjson, ''),
      );

      final videos = await runner.searchVideos('Pongfinity', limit: 5);
      expect(videos.map((v) => v.id).toList(), ['-IHzsbRSabE']);
    });

    test('ProcessYtDlpRunner.searchAll redacts query in fallback logs and ProcessException',
        () async {
      const secretQuery = 'secret_fallback_tok';
      final logs = <String>[];
      final runner = ProcessYtDlpRunner(
        logger: logs.add,
        processRunner: (_, __) async => ProcessResult(0, 1, '', 'Sign in to confirm'),
      );

      ProcessException? caught;
      try {
        await runner.searchAll(secretQuery, limit: 5);
      } on ProcessException catch (e) {
        caught = e;
      }

      expect(caught, isNotNull);
      expect(caught!.arguments, ['search', 'queryLen=${secretQuery.length}']);
      expect(caught.toString(), isNot(contains(secretQuery)));
      expect(logs, hasLength(1));
      expect(logs.single, contains('queryLen=${secretQuery.length}'));
      expect(logs.single, isNot(contains(secretQuery)));
    });
  });
}
