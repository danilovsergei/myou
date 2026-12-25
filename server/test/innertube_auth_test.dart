import 'dart:convert';
import 'dart:io';

import 'package:myou_server/innertube_auth.dart';
import 'package:test/test.dart';

void main() {
  group('SHA-1 and SAPISIDHASH', () {
    test('sha1Hex matches standard RFC 3174 vectors', () {
      expect(sha1Hex(''), 'da39a3ee5e6b4b0d3255bfef95601890afd80709');
      expect(sha1Hex('abc'), 'a9993e364706816aba3e25717850c26c9cd0d89d');
      expect(
        sha1Hex('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        '84983e441c3bd26ebaae4aa1f95129e5e54670f1',
      );
    });

    test('buildSapisidHash formats timestamp and SHA-1 digest correctly', () {
      const sapisid = 'test_sapisid';
      const ts = 1700000000;
      const origin = 'https://www.youtube.com';
      final expectedDigest = sha1Hex('$ts $sapisid $origin');
      expect(
        buildSapisidHash(sapisid, timestampSec: ts, origin: origin),
        'SAPISIDHASH ${ts}_$expectedDigest',
      );
    });
  });

  group('ProcessYouTubeCookieProvider', () {
    test(
        'caches snapshot within TTL, passes positional args, and does not log cookies on parse error',
        () async {
      final calls = <List<String>>[];
      final logs = <String>[];
      final provider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        ytdlpPath: '/opt/myou/server/bin/yt-dlp',
        pythonPath: 'python3',
        logger: logs.add,
        processRunner: (exe, args) async {
          calls.add(args);
          return ProcessResult(
            0,
            0,
            jsonEncode({
              'cookieHeader': 'SID=secret_val; SAPISID=sapi_val',
              'sapisid': 'sapi_val',
              'userAgent': 'CustomUA/2.0',
            }),
            '',
          );
        },
      );

      final s1 = await provider.getCookies();
      final s2 = await provider.getCookies();
      expect(calls.length, 1);
      expect(calls.single.length, 4);
      expect(calls.single[0], '-c');
      expect(calls.single[2], 'chrome');
      expect(calls.single[3], '/opt/myou/server/bin/yt-dlp');
      expect(s1?.sapisid, 'sapi_val');
      expect(s2?.cookieHeader, 'SID=secret_val; SAPISID=sapi_val');

      final badProvider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        pythonPath: 'python3',
        logger: logs.add,
        processRunner: (exe, args) async =>
            ProcessResult(0, 0, 'broken SID=super_secret_cookie', ''),
      );
      expect(await badProvider.getCookies(), isNull);
      expect(logs.any((l) => l.contains('super_secret_cookie')), isFalse);

      var failCalls = 0;
      final backoffProvider = ProcessYouTubeCookieProvider(
        browser: 'chrome',
        pythonPath: 'python3',
        failureCooldown: const Duration(minutes: 2),
        processRunner: (exe, args) async {
          failCalls++;
          return ProcessResult(0, 1, '', 'cookie locked');
        },
      );
      expect(await backoffProvider.getCookies(), isNull);
      expect(await backoffProvider.getCookies(), isNull);
      expect(failCalls, 1);
    });
  });
}
