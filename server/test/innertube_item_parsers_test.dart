import 'package:myou_server/innertube_item_parsers.dart';
import 'package:test/test.dart';

import 'test_helpers/innertube_fixtures.dart';

void main() {
  group('innertube_item_parsers', () {
    test('parseVideoRenderer extracts video fields and ignores missing IDs', () {
      final parsed = parseVideoRenderer(
        {
          'videoId': 'abc123def45',
          'title': {
            'runs': [
              {'text': 'Sample Title'},
            ],
          },
          'shortBylineText': {
            'runs': [
              {
                'text': 'My Channel',
                'navigationEndpoint': {
                  'browseEndpoint': {'browseId': 'UC1234567890123456789012'},
                },
              },
            ],
          },
          'lengthText': {'simpleText': '3:20'},
          'publishedTimeText': {'simpleText': '2 hours ago'},
          'thumbnail': {
            'thumbnails': [
              {'url': '//i.ytimg.com/small.jpg', 'width': 120},
              {'url': 'https://i.ytimg.com/large.jpg', 'width': 640},
            ],
          },
        },
        preferOwnerText: false,
      );

      expect(parsed, isNotNull);
      expect(parsed!.id, 'abc123def45');
      expect(parsed.title, 'Sample Title');
      expect(parsed.channel, 'My Channel');
      expect(parsed.channelId, 'UC1234567890123456789012');
      expect(parsed.durationSeconds, 200);
      expect(parsed.thumbnailUrl, 'https://i.ytimg.com/large.jpg');

      expect(parseVideoRenderer({}, preferOwnerText: false), isNull);
    });

    test('parseCompactVideoRenderer parses valid compact renderer', () {
      final item = parseCompactVideoRenderer({
        'videoId': 'cmp12345678',
        'title': {'simpleText': 'Compact Video'},
        'shortBylineText': {'simpleText': 'Artist'},
        'lengthText': {'simpleText': '3:05'},
        'thumbnail': {
          'thumbnails': [
            {'url': 'https://i.ytimg.com/cmp.jpg', 'width': 480},
          ],
        },
      });

      expect(item, isNotNull);
      expect(item!.id, 'cmp12345678');
      expect(item.title, 'Compact Video');
      expect(item.durationSeconds, 185);
    });

    test('extractContinuationToken reads token from continuationItemRenderer', () {
      final token = extractContinuationToken(continuationItem('next_tok_99'));
      expect(token, 'next_tok_99');
      expect(extractContinuationToken({}), isNull);
    });

    test('normalizeWatchProgress clamps invalid and out-of-range values', () {
      final valid = normalizeWatchProgress(
        isLive: false,
        rawPercent: 50,
        durationSeconds: 120,
      );
      expect(valid.watchedPercent, 50);
      expect(valid.resumePositionSeconds, 60);

      final empty = normalizeWatchProgress(
        isLive: false,
        rawPercent: 0,
        durationSeconds: 120,
      );
      expect(empty.watchedPercent, isNull);
      expect(empty.resumePositionSeconds, isNull);

      final live = normalizeWatchProgress(
        isLive: true,
        rawPercent: 50,
        rawStartSeconds: 30,
        durationSeconds: 120,
      );
      expect(live.watchedPercent, isNull);
      expect(live.resumePositionSeconds, isNull);

      expect(
        normalizeWatchProgress(
            isLive: false, rawPercent: -5, rawStartSeconds: -10, durationSeconds: 100),
        (watchedPercent: null, resumePositionSeconds: null),
      );
      expect(
        normalizeWatchProgress(
            isLive: false, rawPercent: 95, rawStartSeconds: 90, durationSeconds: 100),
        (watchedPercent: 95, resumePositionSeconds: null),
      );
      expect(
        normalizeWatchProgress(isLive: false, rawPercent: 120, durationSeconds: 100),
        (watchedPercent: 100, resumePositionSeconds: null),
      );
      expect(
        normalizeWatchProgress(isLive: false, rawStartSeconds: 75, durationSeconds: null),
        (watchedPercent: null, resumePositionSeconds: 75),
      );
      expect(
        normalizeWatchProgress(isLive: false, rawStartSeconds: 95, durationSeconds: 100),
        (watchedPercent: null, resumePositionSeconds: null),
      );
      expect(
        normalizeWatchProgress(isLive: false, rawStartSeconds: 3, durationSeconds: 5),
        (watchedPercent: null, resumePositionSeconds: null),
      );
    });

    test('parseVideoRenderer detects LIVE via overlay or badge when lengthText is omitted', () {
      final byOverlay = parseVideoRenderer(
        {
          'videoId': 'live_ovl',
          'title': {'simpleText': 'Overlay Live'},
          'ownerText': {
            'runs': [
              {'text': 'Live Chan'}
            ],
          },
          'thumbnailOverlays': [
            {
              'thumbnailOverlayTimeStatusRenderer': {'style': 'LIVE'},
            },
          ],
        },
        preferOwnerText: true,
      );
      expect(byOverlay?.isLive, isTrue);
      expect(byOverlay?.durationText, 'LIVE');

      final byBadge = parseVideoRenderer(
        {
          'videoId': 'live_bdg',
          'title': {'simpleText': 'Badge Live'},
          'ownerText': {
            'runs': [
              {'text': 'Live Chan'}
            ],
          },
          'badges': [
            {
              'metadataBadgeRenderer': {'style': 'BADGE_STYLE_TYPE_LIVE_NOW'},
            },
          ],
        },
        preferOwnerText: true,
      );
      expect(byBadge?.isLive, isTrue);
      expect(byBadge?.durationText, 'LIVE');
    });

    test('parseLockupViewModel ignores non-timestamp preceding badge before duration badge', () {
      final parsed = parseLockupViewModel({
        'contentId': 'lockup12345',
        'contentType': 'LOCKUP_CONTENT_TYPE_VIDEO',
        'metadata': {
          'lockupMetadataViewModel': {
            'title': {'content': 'Badge Order Video'},
            'metadata': {
              'contentMetadataViewModel': {
                'metadataRows': [
                  {
                    'metadataParts': [
                      {
                        'text': {'content': 'Alpha Channel'}
                      }
                    ],
                  },
                ],
              },
            },
          },
        },
        'contentImage': {
          'thumbnailViewModel': {
            'image': {'sources': const []},
            'overlays': [
              {
                'thumbnailBottomOverlayViewModel': {
                  'badges': [
                    {
                      'thumbnailBadgeViewModel': {'text': 'NEW', 'badgeStyle': 'DEFAULT'},
                    },
                    {
                      'thumbnailBadgeViewModel': {'text': '12:34', 'badgeStyle': 'DEFAULT'},
                    },
                  ],
                },
              },
            ],
          },
        },
      });
      expect(parsed, isNotNull);
      expect(parsed!.durationText, '12:34');
      expect(parsed.durationSeconds, 754);
    });

    test('parseVideoRenderer falls back to full byline text when firstRun text is empty', () {
      final parsed = parseVideoRenderer(
        {
          'videoId': 'emptyrun123',
          'title': {'simpleText': 'Empty First Run'},
          'shortBylineText': {
            'runs': [
              {'text': '   '},
              {'text': 'Real Channel'},
            ],
          },
        },
        preferOwnerText: false,
      );
      expect(parsed?.channel, 'Real Channel');
    });
  });
}
