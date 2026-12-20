import 'dart:convert';
import 'dart:io';

import 'package:myou_server/watch_progress_reporter.dart';
import 'package:myou_server/ytdlp_runner.dart';
import 'package:test/test.dart';

/// Builds a tiny valid Python zipapp with `#!/usr/bin/env python3\n` prepended
/// and returns its bytes plus lowercase SHA-256 hex digest.
Future<({List<int> bytes, String sha256})> _buildFakeZipapp(
  Directory dir, {
  required String filename,
  required String version,
  required bool includeMarkWatched,
}) async {
  final outPath = '${dir.path}/$filename';
  final pyScript = r'''
import hashlib, io, sys, zipfile
out_path, version, include_mw = sys.argv[1], sys.argv[2], sys.argv[3] == '1'
buf = io.BytesIO()
with zipfile.ZipFile(buf, 'w', compression=zipfile.ZIP_DEFLATED) as zf:
    zf.writestr('__main__.py', f"import sys\nif '--version' in sys.argv: print('{version}')\n")
    zf.writestr('yt_dlp/__init__.py', f"VERSION = '{version}'\n")
    zf.writestr('yt_dlp/extractor/__init__.py', '')
    zf.writestr('yt_dlp/extractor/youtube/__init__.py', '')
    mw_method = '    def _mark_watched(self, *a, **kw): pass\n' if include_mw else '    pass\n'
    zf.writestr('yt_dlp/extractor/youtube/_video.py', f'class YoutubeIE:\n{mw_method}')
data = b'#!/usr/bin/env python3\n' + buf.getvalue()
with open(out_path, 'wb') as f:
    f.write(data)
print(hashlib.sha256(data).hexdigest())
''';
  final res = await Process.run(
    'python3',
    ['-c', pyScript, outPath, version, includeMarkWatched ? '1' : '0'],
  );
  if (res.exitCode != 0) {
    throw StateError('failed to build fake zipapp: ${res.stderr}');
  }
  return (
    bytes: await File(outPath).readAsBytes(),
    sha256: (res.stdout as String).trim(),
  );
}

void main() {
  final serverDir = Directory.current.resolveSymbolicLinksSync();
  final updaterPath = '$serverDir/update_ytdlp.sh';

  group('update_ytdlp.sh', () {
    late Directory tempDir;
    late HttpServer httpServer;
    late List<int> servedBinary;
    late String servedChecksums;
    late int binaryRequests;
    late Uri baseUri;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_ytdlp_updater_');
      servedBinary = const [];
      servedChecksums = '';
      binaryRequests = 0;
      httpServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      baseUri = Uri.parse('http://127.0.0.1:${httpServer.port}');
      httpServer.listen((req) async {
        if (req.uri.path == '/yt-dlp') {
          binaryRequests++;
          req.response.statusCode = HttpStatus.ok;
          req.response.add(servedBinary);
          await req.response.close();
        } else if (req.uri.path == '/SHA2-256SUMS') {
          req.response.statusCode = HttpStatus.ok;
          req.response.write(servedChecksums);
          await req.response.close();
        } else {
          req.response.statusCode = HttpStatus.notFound;
          await req.response.close();
        }
      });
    });

    tearDown(() async {
      await httpServer.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('passes bash -n syntax check', () async {
      final result = await Process.run('bash', ['-n', updaterPath]);
      expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
    });

    test('downloads, verifies SHA-256, smoke-tests zipapp, installs executable, and detects up-to-date', () async {
      final app = await _buildFakeZipapp(
        tempDir,
        filename: 'source_v1',
        version: '2026.12.19.123456',
        includeMarkWatched: true,
      );
      servedBinary = app.bytes;
      servedChecksums = '${app.sha256}  yt-dlp\n';

      final installDir = Directory('${tempDir.path}/bin')..createSync();
      final target = '${installDir.path}/yt-dlp';

      final first = await Process.run(
        updaterPath,
        ['--base-url', baseUri.toString(), '--target', target],
      );
      expect(first.exitCode, 0, reason: 'stdout: ${first.stdout}\nstderr: ${first.stderr}');
      expect(first.stdout.toString(), contains('2026.12.19.123456'));
      expect(File(target).existsSync(), isTrue);
      expect(installDir.listSync().length, 1);

      final verRes = await Process.run(target, ['--version']);
      expect(verRes.exitCode, 0);
      expect((verRes.stdout as String).trim(), '2026.12.19.123456');

      final second = await Process.run(
        updaterPath,
        ['--base-url', baseUri.toString(), '--target', target],
      );
      expect(second.exitCode, 0, reason: 'stderr: ${second.stderr}');
      expect(second.stdout.toString().toLowerCase(), contains('already up to date'));
      expect(binaryRequests, 1);
      expect(installDir.listSync().length, 1);
    });

    test('rejects checksum mismatch without overwriting existing binary', () async {
      final existing = File('${tempDir.path}/yt-dlp')..writeAsStringSync('OLD_GOOD_BINARY');
      final app = await _buildFakeZipapp(
        tempDir,
        filename: 'source_bad_sum',
        version: '2026.12.20.000001',
        includeMarkWatched: true,
      );
      servedBinary = app.bytes;
      servedChecksums = '${'0' * 64}  yt-dlp\n';

      final res = await Process.run(
        updaterPath,
        ['--base-url', baseUri.toString(), '--target', existing.path],
      );
      expect(res.exitCode, isNot(0));
      expect(existing.readAsStringSync(), 'OLD_GOOD_BINARY');
    });

    test('rejects smoke-test failure (missing _mark_watched) without overwriting existing binary', () async {
      final existing = File('${tempDir.path}/yt-dlp')..writeAsStringSync('OLD_GOOD_BINARY');
      final app = await _buildFakeZipapp(
        tempDir,
        filename: 'source_broken_mw',
        version: '2026.12.20.000002',
        includeMarkWatched: false,
      );
      servedBinary = app.bytes;
      servedChecksums = '${app.sha256}  yt-dlp\n';

      final res = await Process.run(
        updaterPath,
        ['--base-url', baseUri.toString(), '--target', existing.path],
      );
      expect(res.exitCode, isNot(0));
      expect(existing.readAsStringSync(), 'OLD_GOOD_BINARY');
    });
  });

  group('ProcessYtDlpRunner.resolveDefaultYtDlpPath', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_resolve_ytdlp_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('prefers executable-sibling yt-dlp and cwd/bin/yt-dlp over HOME/bin/yt-dlp', () {
      final execDir = Directory('${tempDir.path}/exec_bin')..createSync(recursive: true);
      final execSibling = File('${execDir.path}/yt-dlp')..writeAsStringSync('exec');
      final cwdDir = Directory('${tempDir.path}/project/server')..createSync(recursive: true);
      final cwdLocal = File('${cwdDir.path}/bin/yt-dlp')
        ..createSync(recursive: true)
        ..writeAsStringSync('cwd');
      final homeDir = Directory('${tempDir.path}/home')..createSync(recursive: true);
      final homeBin = File('${homeDir.path}/bin/yt-dlp')
        ..createSync(recursive: true)
        ..writeAsStringSync('home');

      expect(
        ProcessYtDlpRunner.resolveDefaultYtDlpPath(
          resolvedExecutablePath: '${execDir.path}/myou-proxy-server',
          currentDirPath: cwdDir.path,
          homeDir: homeDir.path,
        ),
        execSibling.path,
      );

      execSibling.deleteSync();
      expect(
        ProcessYtDlpRunner.resolveDefaultYtDlpPath(
          resolvedExecutablePath: '${execDir.path}/myou-proxy-server',
          currentDirPath: cwdDir.path,
          homeDir: homeDir.path,
        ),
        cwdLocal.path,
      );

      cwdLocal.deleteSync();
      expect(
        ProcessYtDlpRunner.resolveDefaultYtDlpPath(
          resolvedExecutablePath: '${execDir.path}/myou-proxy-server',
          currentDirPath: cwdDir.path,
          homeDir: homeDir.path,
        ),
        homeBin.path,
      );

      expect(
        ProcessYtDlpRunner.resolveDefaultYtDlpPath(
          override: '/custom/yt-dlp',
          resolvedExecutablePath: '${execDir.path}/myou-proxy-server',
          currentDirPath: cwdDir.path,
          homeDir: homeDir.path,
        ),
        '/custom/yt-dlp',
      );
    });
  });

  group('ProcessWatchSessionExtractor zipapp sys.path import', () {
    test('extractorScript imports yt_dlp from zipapp passed as argv[3]', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_zipapp_import_');
      try {
        final outPath = '${tempDir.path}/yt-dlp';
        final buildScript = r'''
import io, sys, zipfile
buf = io.BytesIO()
with zipfile.ZipFile(buf, 'w') as zf:
    zf.writestr('yt_dlp/__init__.py', "from yt_dlp.extractor.youtube._video import YoutubeIE\nclass YoutubeDL:\n    def __init__(self, opts): self.params = {}; self.cookiejar = self\n    def __enter__(self): return self\n    def __exit__(self, *a): pass\n    def extract_info(self, url, download=False):\n        YoutubeIE()._mark_watched('v1', [{'playbackTracking': {'videostatsPlaybackUrl': {'baseUrl': 'https://s.youtube.com/api/stats/playback?len=60'}, 'videostatsWatchtimeUrl': {'baseUrl': 'https://s.youtube.com/api/stats/watchtime?len=60'}}}])\n    def add_cookie_header(self, req): pass\n")
    zf.writestr('yt_dlp/extractor/__init__.py', '')
    zf.writestr('yt_dlp/extractor/youtube/__init__.py', '')
    zf.writestr('yt_dlp/extractor/youtube/_video.py', "class YoutubeIE:\n    def _mark_watched(self, vid, pr): pass\n")
    zf.writestr('yt_dlp/utils/__init__.py', "def get_first(objs, keys, expected_type=None):\n    cur = objs[0]\n    for k in keys: cur = cur[k]\n    return cur\ndef url_or_none(v): return v\n")
with open(sys.argv[1], 'wb') as f:
    f.write(b'#!/usr/bin/env python3\n' + buf.getvalue())
''';
        final buildRes = await Process.run('python3', ['-c', buildScript, outPath]);
        expect(buildRes.exitCode, 0, reason: 'stderr: ${buildRes.stderr}');

        final res = await Process.run(
          'python3',
          ['-c', ProcessWatchSessionExtractor.extractorScript, 'chrome', 'vid1', outPath],
        );
        expect(res.exitCode, 0, reason: 'stdout: ${res.stdout}\nstderr: ${res.stderr}');
        final parsed = jsonDecode((res.stdout as String).trim()) as Map<String, dynamic>;
        expect(parsed['playbackUrl'], contains('s.youtube.com/api/stats/playback'));
        expect(parsed['watchtimeUrl'], contains('s.youtube.com/api/stats/watchtime'));
        expect(parsed['lengthSec'], 60.0);
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });
}
