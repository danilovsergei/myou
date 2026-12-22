import 'dart:convert';
import 'dart:io';

import 'package:myou_server/format_selector.dart';
import 'package:myou_server/models.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

class _FakeYtDlpRunner implements YtDlpRunner {
  Map<String, dynamic> Function(String videoId)? manifestBuilder;

  @override
  Future<List<RecommendedVideo>> fetchRecommendations({required int limit}) async => const [];

  @override
  Future<Map<String, dynamic>> extractVideoManifest(String videoId) async =>
      manifestBuilder!(videoId);
}

void main() {
  group('FormatSelector chapters extraction', () {
    test('extracts, sorts, dedupes, filters, and fills endSeconds from structured chapters', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'vid_chapters',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'id': 'vid_chapters',
          'is_live': false,
          'duration': 300,
          'formats': [
            {'format_id': '18', 'height': 360, 'vcodec': 'avc1', 'acodec': 'mp4a', 'url': 'https://example.com/v.mp4'},
          ],
          'chapters': [
            {'start_time': 120, 'end_time': 400, 'title': 'Deep Dive'},
            {'start_time': 0, 'title': 'Intro'},
            {'start_time': 120, 'end_time': 180, 'title': 'Duplicate Start'},
            {'start_time': 60, 'end_time': 150, 'title': 'Setup'},
            {'start_time': 90, 'end_time': 110, 'title': '   '},
            {'start_time': -5, 'end_time': 10, 'title': 'Negative'},
            {'start_time': 300, 'end_time': 320, 'title': 'At Duration'},
            {'start_time': 350, 'end_time': 400, 'title': 'Past Duration'},
          ],
        },
      );

      expect(resolved.chapters.length, 3);
      expect(resolved.chapters[0].title, 'Intro');
      expect(resolved.chapters[0].startSeconds, 0);
      expect(resolved.chapters[0].endSeconds, 60);

      expect(resolved.chapters[1].title, 'Setup');
      expect(resolved.chapters[1].startSeconds, 60);
      expect(resolved.chapters[1].endSeconds, 120);

      expect(resolved.chapters[2].title, 'Deep Dive');
      expect(resolved.chapters[2].startSeconds, 120);
      expect(resolved.chapters[2].endSeconds, 300);

      final json = resolved.toJson();
      expect(json['chapters'], [
        {'title': 'Intro', 'startSeconds': 0, 'endSeconds': 60},
        {'title': 'Setup', 'startSeconds': 60, 'endSeconds': 120},
        {'title': 'Deep Dive', 'startSeconds': 120, 'endSeconds': 300},
      ]);
    });

    test('falls back to description timestamps when structured chapters are missing or invalid', () {
      const description = '''
Welcome to the tutorial!

0:00 Intro
01:23 - Topic One
[02:15] Part 2
- 1:05:10 Finale
Outro 1:12:30
Invalid 05:75 Bad Seconds
Invalid 01:60:00 Bad Minutes
See 03:45 for a bonus tip mid-sentence.
''';

      final chapters = FormatSelector.parseChaptersFromDescription(
        description,
        durationSeconds: 4500,
      );

      expect(
        chapters.map((c) => (c.title, c.startSeconds, c.endSeconds)).toList(),
        [
          ('Intro', 0, 83),
          ('Topic One', 83, 135),
          ('Part 2', 135, 3910),
          ('Finale', 3910, 4350),
          ('Outro', 4350, 4500),
        ],
      );
    });

    test('selectStreams falls back to description when manifest chapters are empty', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'vid_desc',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'id': 'vid_desc',
          'is_live': false,
          'duration': 180,
          'description': '0:00 Start\n1:00 Middle\n2:00 End',
          'chapters': [
            {'start_time': 0, 'title': '   '},
          ],
          'formats': [
            {'format_id': '18', 'height': 360, 'vcodec': 'avc1', 'acodec': 'mp4a', 'url': 'https://example.com/v.mp4'},
          ],
        },
      );

      expect(resolved.chapters.map((c) => c.title).toList(), ['Start', 'Middle', 'End']);
      expect(resolved.chapters.map((c) => c.startSeconds).toList(), [0, 60, 120]);
      expect(resolved.chapters.map((c) => c.endSeconds).toList(), [60, 120, 180]);
    });

    test('ignores single incidental timestamp in description', () {
      final chapters = FormatSelector.parseChaptersFromDescription(
        'Great clip!\n01:23 Funny moment\nSubscribe for more.',
        durationSeconds: 300,
      );
      expect(chapters, isEmpty);
    });

    test('filters out description timestamps past duration and enforces >= 2 remaining', () {
      final chapters = FormatSelector.parseChaptersFromDescription(
        '0:00 Intro\n5:00 Past End',
        durationSeconds: 200,
      );
      expect(chapters, isEmpty);
    });

    test('returns empty chapters for live streams even if manifest has chapters or timestamps', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'live_vid',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'id': 'live_vid',
          'is_live': true,
          'description': '0:00 Pre-show\n1:00 Live',
          'chapters': [
            {'start_time': 0, 'end_time': 60, 'title': 'Pre-show'},
            {'start_time': 60, 'end_time': 120, 'title': 'Live'},
          ],
          'formats': [
            {
              'format_id': '95',
              'height': 720,
              'vcodec': 'avc1',
              'acodec': 'mp4a',
              'protocol': 'm3u8_native',
              'url': 'https://example.com/live.m3u8',
            },
          ],
        },
      );

      expect(resolved.chapters, isEmpty);
      expect(resolved.toJson()['chapters'], isEmpty);
    });

    test('handles float, NaN, Infinity start/end times and single valid structured chapter', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'vid_float',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'id': 'vid_float',
          'is_live': false,
          'duration': 180,
          'description': '0:00 Fallback A\n1:00 Fallback B',
          'chapters': [
            {'start_time': double.nan, 'title': 'NaN Start'},
            {'start_time': double.infinity, 'title': 'Inf Start'},
            {'start_time': 12.9, 'end_time': double.infinity, 'title': 'Only Valid'},
          ],
          'formats': [
            {'format_id': '18', 'height': 360, 'vcodec': 'avc1', 'acodec': 'mp4a', 'url': 'https://example.com/v.mp4'},
          ],
        },
      );

      expect(resolved.chapters.length, 1);
      expect(resolved.chapters.single.title, 'Only Valid');
      expect(resolved.chapters.single.startSeconds, 12);
      expect(resolved.chapters.single.endSeconds, 180);
    });

    test('returns empty chapters when live_status is is_live', () {
      final resolved = FormatSelector.selectStreams(
        videoId: 'live_status_vid',
        baseUrl: 'http://127.0.0.1:8090',
        manifest: {
          'id': 'live_status_vid',
          'live_status': 'is_live',
          'duration': 120,
          'description': '0:00 A\n1:00 B',
          'chapters': [
            {'start_time': 0, 'end_time': 60, 'title': 'One'},
            {'start_time': 60, 'end_time': 120, 'title': 'Two'},
          ],
          'formats': [
            {
              'format_id': '95',
              'height': 720,
              'vcodec': 'avc1',
              'acodec': 'mp4a',
              'protocol': 'm3u8_native',
              'url': 'https://example.com/live.m3u8',
            },
          ],
        },
      );
      expect(resolved.isLive, isTrue);
      expect(resolved.chapters, isEmpty);
    });

    test('keeps valid chapters when durationSeconds is null and leaves last endSeconds null', () {
      final chapters = FormatSelector.parseChaptersFromDescription(
        '0:00 Intro\n1:30 Main Topic',
        durationSeconds: null,
      );
      expect(
        chapters.map((c) => (c.title, c.startSeconds, c.endSeconds)).toList(),
        [('Intro', 0, 90), ('Main Topic', 90, null)],
      );
    });

    test('rejects unseparated clock times and decimals in leading position', () {
      const badDescription = '''
12:30pm Lunch
9:00AM Call
12:34.567 Version
''';
      expect(
        FormatSelector.parseChaptersFromDescription(badDescription, durationSeconds: 3600),
        isEmpty,
      );

      expect(
        FormatSelector.parseChaptersFromDescription(
          '0:00-Intro\n1:00-Main',
          durationSeconds: 180,
        ).map((c) => (c.title, c.startSeconds)).toList(),
        [('Intro', 0), ('Main', 60)],
      );
    });
  });

  group('MyouProxyServer /api/resolve chapters payload', () {
    test('includes chapters JSON array in resolve response', () async {
      final runner = _FakeYtDlpRunner()
        ..manifestBuilder = (videoId) => {
              'id': videoId,
              'is_live': false,
              'duration': 240,
              'title': 'Chaptered Video',
              'channel': 'Demo Channel',
              'formats': [
                {
                  'format_id': '18',
                  'height': 360,
                  'vcodec': 'avc1',
                  'acodec': 'mp4a',
                  'url': 'http://127.0.0.1:1/v.mp4',
                },
              ],
              'chapters': [
                {'start_time': 0, 'end_time': 90, 'title': 'Opening'},
                {'start_time': 90, 'end_time': 240, 'title': 'Wrap Up'},
              ],
            };

      final proxy = MyouProxyServer(
        httpPort: 0,
        udpPort: 0,
        runner: runner,
        extraAllowedUpstreamHosts: {'127.0.0.1'},
      );
      await proxy.start();
      final client = HttpClient();
      try {
        final req = await client.getUrl(
          Uri.parse('http://127.0.0.1:${proxy.boundHttpPort}/api/resolve/abc123def45'),
        );
        final res = await req.close();
        final body = await utf8.decodeStream(res);
        expect(res.statusCode, HttpStatus.ok);
        final decoded = jsonDecode(body) as Map<String, dynamic>;
        expect(decoded['chapters'], [
          {'title': 'Opening', 'startSeconds': 0, 'endSeconds': 90},
          {'title': 'Wrap Up', 'startSeconds': 90, 'endSeconds': 240},
        ]);
      } finally {
        client.close(force: true);
        await proxy.stop();
      }
    });
  });
}
