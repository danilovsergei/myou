import 'package:myou_protocol/myou_protocol.dart';
import 'package:test/test.dart';

void main() {
  group('format_utils', () {
    test('formatEpochTimestamp formats valid epochs and rejects invalid ones', () {
      expect(formatEpochTimestamp(0), '');
      expect(formatEpochTimestamp(1000000000), '');
      final dt = DateTime.fromMillisecondsSinceEpoch(1798000000 * 1000).toLocal();
      const months = [
        'Jan',
        'Feb',
        'Mar',
        'Apr',
        'May',
        'Jun',
        'Jul',
        'Aug',
        'Sep',
        'Oct',
        'Nov',
        'Dec',
      ];
      final expectedMonth = months[dt.month - 1];
      final expectedHour = dt.hour.toString().padLeft(2, '0');
      final expectedMinute = dt.minute.toString().padLeft(2, '0');
      expect(formatEpochTimestamp(1798000000),
          '$expectedMonth ${dt.day}, $expectedHour:$expectedMinute');
    });

    test('formatHttpError extracts HTML titles, caps plain bodies, and handles empty bodies', () {
      expect(formatHttpError(502, ''), 'HTTP 502');
      expect(
        formatHttpError(403, '<html><head><title> Access   Denied </title></head></html>'),
        'HTTP 403 (Access Denied)',
      );
      expect(
          formatHttpError(500, '<html><body>boom</body></html>'), 'HTTP 500 (HTML error response)');
      expect(formatHttpError(400, '  bad\nrequest  '), 'HTTP 400: bad request');
      expect(formatHttpError(500, 'x' * 200), 'HTTP 500: ${'x' * 157}...');
    });

    test('parseValidHttpUrl strips quotes and rejects non-HTTP or whitespace URLs', () {
      expect(parseValidHttpUrl('  "https://dpaste.com/abc"  '), 'https://dpaste.com/abc');
      expect(parseValidHttpUrl('http://example.com/x'), 'http://example.com/x');
      expect(parseValidHttpUrl('ftp://example.com'), isNull);
      expect(parseValidHttpUrl('https://bad url/x'), isNull);
      expect(parseValidHttpUrl('https://user:pass@example.com/x'), isNull);
      expect(parseValidHttpUrl(''), isNull);
    });

    test('extractJsonErrorMessage parses error field and applies fallback policy', () {
      expect(extractJsonErrorMessage('{"error":"bad token"}'), 'bad token');
      expect(extractJsonErrorMessage('plain error'), 'plain error');
      expect(
        extractJsonErrorMessage('plain error', fallback: 'Fallback', useRawBodyOnPlainText: false),
        'Fallback',
      );
      expect(extractJsonErrorMessage('', fallback: 'Empty fallback'), 'Empty fallback');
    });

    test('formatDurationSeconds formats negative, zero, minute, and hour values', () {
      expect(formatDurationSeconds(-5), '0:00');
      expect(formatDurationSeconds(0), '0:00');
      expect(formatDurationSeconds(59), '0:59');
      expect(formatDurationSeconds(60), '1:00');
      expect(formatDurationSeconds(3661), '1:01:01');
    });
  });
}
