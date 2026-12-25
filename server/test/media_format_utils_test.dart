import 'package:myou_server/media_format_utils.dart';
import 'package:test/test.dart';

void main() {
  group('MediaFormatUtils', () {
    test('formatDurationSeconds handles negative, short, minute, and hour values', () {
      expect(formatDurationSeconds(-5), '0:00');
      expect(formatDurationSeconds(0), '0:00');
      expect(formatDurationSeconds(65), '1:05');
      expect(formatDurationSeconds(3661), '1:01:01');
    });

    test('parseTimestampSeconds validates seconds and minutes bounds strictly', () {
      expect(parseTimestampSeconds('1:05'), 65);
      expect(parseTimestampSeconds('95:10'), 5710);
      expect(parseTimestampSeconds('1:02:03'), 3723);
      expect(parseTimestampSeconds('1:60'), isNull);
      expect(parseTimestampSeconds('1:60:00'), isNull);
      expect(parseTimestampSeconds('1:00:60'), isNull);
      expect(parseTimestampSeconds('bad'), isNull);
      expect(parseTimestampSeconds(''), isNull);
    });

    test('pickLargestThumbnail normalizes protocol-relative URLs and supports fallback', () {
      final url = pickLargestThumbnail([
        {'url': '//i.ytimg.com/small.jpg', 'width': 120},
        {'url': '//i.ytimg.com/large.jpg', 'width': 640},
      ]);
      expect(url, 'https://i.ytimg.com/large.jpg');
      expect(
        pickLargestThumbnail(const [], fallbackVideoId: 'vid99'),
        'https://i.ytimg.com/vi/vid99/hqdefault.jpg',
      );
      expect(pickLargestThumbnail(const []), '');
    });
  });
}
