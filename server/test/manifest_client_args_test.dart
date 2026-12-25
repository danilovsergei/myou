import 'dart:convert';
import 'dart:io';

import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

void main() {
  group('ProcessYtDlpRunner visionos manifest extraction', () {
    test('buildManifestArgs uses player_client=visionos when cookieless', () {
      final args = ProcessYtDlpRunner.buildManifestArgs(
        'VCxpnTqtHOk',
        denoPath: '/usr/local/bin/deno',
      );
      expect(args.any((a) => a.contains('cookie')), isFalse);
      expect(args, containsAllInOrder(['--extractor-args', 'youtube:player_client=visionos']));
      expect(args.last, 'https://www.youtube.com/watch?v=VCxpnTqtHOk');
    });

    test('buildManifestArgs omits visionos when browserForCookies is provided', () {
      final args = ProcessYtDlpRunner.buildManifestArgs(
        'VCxpnTqtHOk',
        denoPath: '/usr/local/bin/deno',
        browserForCookies: 'chrome',
      );
      expect(args, containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(args.any((a) => a.contains('player_client=')), isFalse);
      expect(args.last, 'https://www.youtube.com/watch?v=VCxpnTqtHOk');
    });

    test('buildManifestArgs honors explicit playerClient override including empty string', () {
      final explicit = ProcessYtDlpRunner.buildManifestArgs(
        'abc',
        playerClient: 'tv',
      );
      expect(explicit, containsAllInOrder(['--extractor-args', 'youtube:player_client=tv']));

      final omitted = ProcessYtDlpRunner.buildManifestArgs(
        'abc',
        playerClient: '',
      );
      expect(omitted.any((a) => a.contains('extractor-args')), isFalse);
    });

    test('extractVideoManifest succeeds in one call with cookieless visionos client', () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (exe, args) async {
          calls.add(args);
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': 'VCxpnTqtHOk',
              'formats': [
                {
                  'format_id': '136',
                  'ext': 'mp4',
                  'protocol': 'https',
                  'height': 720,
                  'url': 'https://example.com/v'
                },
              ],
            }),
            '',
          );
        },
      );

      final manifest = await runner.extractVideoManifest('VCxpnTqtHOk');
      expect(manifest['id'], 'VCxpnTqtHOk');
      expect(calls, hasLength(1));
      expect(
          calls.single, containsAllInOrder(['--extractor-args', 'youtube:player_client=visionos']));
      expect(calls.single.any((a) => a.contains('cookie')), isFalse);
    });

    test('extractVideoManifest falls back to default chrome cookies when visionos exits non-zero',
        () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (exe, args) async {
          calls.add(args);
          if (calls.length == 1) {
            return ProcessResult(0, 1, '', 'ERROR: video requires sign-in');
          }
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': 'age_vid',
              'formats': [
                {
                  'format_id': '18',
                  'ext': 'mp4',
                  'protocol': 'https',
                  'height': 360,
                  'url': 'https://example.com/v'
                },
              ],
            }),
            '',
          );
        },
      );

      final manifest = await runner.extractVideoManifest('age_vid');
      expect(manifest['id'], 'age_vid');
      expect(calls, hasLength(2));
      expect(calls[0], containsAllInOrder(['--extractor-args', 'youtube:player_client=visionos']));
      expect(calls[1], containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(calls[1].any((a) => a.contains('player_client=')), isFalse);
    });

    test('extractVideoManifest sanitizes signed URLs in stderr on failure', () async {
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (_, __) async => ProcessResult(
          0,
          1,
          '',
          'ERROR: HTTP error for https://rr1.googlevideo.com/videoplayback?sig=TOP_SECRET&token=XYZ',
        ),
      );

      await expectLater(
        () => runner.extractVideoManifest('secret_vid'),
        throwsA(
          isA<ProcessException>().having(
            (e) => e.message,
            'message',
            allOf(
              contains('https://rr1.googlevideo.com/videoplayback?[redacted]'),
              isNot(contains('TOP_SECRET')),
              isNot(contains('token=XYZ')),
            ),
          ),
        ),
      );
    });

    test(
        'extractVideoManifest falls back to chrome cookies when visionos returns storyboard-only mhtml',
        () async {
      final calls = <List<String>>[];
      final runner = ProcessYtDlpRunner(
        browser: 'chrome',
        ytdlpPath: '/usr/bin/yt-dlp',
        denoPath: '/usr/bin/deno',
        processRunner: (exe, args) async {
          calls.add(args);
          if (calls.length == 1) {
            return ProcessResult(
              0,
              0,
              jsonEncode({
                'id': 'sb_vid',
                'formats': [
                  {
                    'format_id': 'sb0',
                    'ext': 'mhtml',
                    'protocol': 'mhtml',
                    'url': 'https://example.com/sb'
                  },
                ],
              }),
              '',
            );
          }
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'id': 'sb_vid',
              'formats': [
                {
                  'format_id': '136',
                  'ext': 'mp4',
                  'protocol': 'https',
                  'height': 720,
                  'url': 'https://example.com/v'
                },
              ],
            }),
            '',
          );
        },
      );

      final manifest = await runner.extractVideoManifest('sb_vid');
      expect((manifest['formats'] as List).single['format_id'], '136');
      expect(calls, hasLength(2));
      expect(calls[1], containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(calls[1].any((a) => a.contains('player_client=')), isFalse);
    });
  });

  group('ProcessYtDlpRunner args', () {
    test('buildRecommendationArgs passes browser cookies and skips download', () {
      final args = ProcessYtDlpRunner.buildRecommendationArgs(
        limit: 25,
        browser: 'chrome',
        denoPath: '/usr/local/bin/deno',
      );
      expect(args, containsAllInOrder(['--cookies-from-browser', 'chrome']));
      expect(args, containsAllInOrder(['--playlist-end', '25']));
      expect(args, contains('--flat-playlist'));
      expect(args, contains('--dump-json'));
      expect(args, containsAllInOrder(['--js-runtimes', 'deno:/usr/local/bin/deno']));
      expect(args.last, 'https://www.youtube.com');
    });
  });
}
