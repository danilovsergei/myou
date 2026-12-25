import 'dart:async';
import 'dart:io';

import 'package:myou_server/python_process.dart';
import 'package:test/test.dart';

void main() {
  group('resolvePythonExecutable', () {
    test('parses script shebang and falls back to python3', () async {
      final tempDir = await Directory.systemTemp.createTemp('myou_py_resolve_');
      try {
        final scriptFile = File('${tempDir.path}/yt-dlp')
          ..writeAsStringSync('#!/usr/bin/python3.13\nimport sys\n');
        expect(resolvePythonExecutable(ytdlpPath: scriptFile.path), '/usr/bin/python3.13');

        final envScript = File('${tempDir.path}/yt-dlp-env')
          ..writeAsStringSync('#!/usr/bin/env python3\nimport sys\n');
        expect(resolvePythonExecutable(ytdlpPath: envScript.path), 'python3');

        final binaryFile = File('${tempDir.path}/yt-dlp-bin')
          ..writeAsBytesSync([0x7f, 0x45, 0x4c, 0x46, 0x02, 0x01]);
        expect(resolvePythonExecutable(ytdlpPath: binaryFile.path), 'python3');

        expect(
          resolvePythonExecutable(pythonPath: '/custom/python3', ytdlpPath: scriptFile.path),
          '/custom/python3',
        );
      } finally {
        await tempDir.delete(recursive: true);
      }
    });
  });

  group('runProcessWithTimeout', () {
    test('stdout overflow fails cleanly with ProcessException and zero uncaught zone errors',
        () async {
      final uncaught = <Object>[];
      Object? caught;
      await runZonedGuarded(() async {
        try {
          await runProcessWithTimeout(
            'python3',
            [
              '-c',
              'import sys, time; sys.stdout.buffer.write(b"x" * (${maxProcessStdoutBytes + 65536})); sys.stdout.flush(); time.sleep(1)',
            ],
            timeout: const Duration(seconds: 5),
          );
        } catch (e) {
          caught = e;
        }
      }, (error, _) => uncaught.add(error));

      expect(caught, isA<ProcessException>());
      expect((caught as ProcessException).message, contains('stdout'));
      expect(uncaught, isEmpty);
    });

    test('kills hung process on timeout and returns exit code -1', () async {
      final result = await runProcessWithTimeout(
        'python3',
        ['-c', 'import time; time.sleep(10)'],
        timeout: const Duration(milliseconds: 150),
      );
      expect(result.exitCode, -1);
      expect(result.stderr.toString(), contains('timed out'));
    });
  });
}
