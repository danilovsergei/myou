import 'dart:io';

import 'package:test/test.dart';

void main() {
  final serverDir = Directory.current.resolveSymbolicLinksSync();
  final scriptPath = '$serverDir/install_systemd_service.sh';

  group('install_systemd_service.sh', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('myou_systemd_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('passes bash -n syntax check', () async {
      final result = await Process.run('bash', ['-n', scriptPath]);
      expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
    });

    test('renders default unit file with resolved paths and no leftover placeholders', () async {
      final result = await Process.run(
        scriptPath,
        ['--no-start', '--target-dir', tempDir.path],
      );
      expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');

      final unitFile = File('${tempDir.path}/myou-proxy.service');
      expect(unitFile.existsSync(), isTrue);

      final content = unitFile.readAsStringSync();
      expect(content, contains('WorkingDirectory=$serverDir'));
      expect(
        content,
        contains(
            'ExecStart="$serverDir/start_server.sh" --port 8090 --udp-port 8091 --browser chrome'),
      );
      expect(content, contains('Restart=always'));
      expect(content, contains('WantedBy=default.target'));
      expect(content, isNot(contains('__SERVER_DIR__')));
      expect(content, isNot(contains('__PORT__')));
      expect(content, isNot(contains('__UDP_PORT__')));
      expect(content, isNot(contains('__BROWSER__')));
    });

    test('applies custom port, udp-port, browser, and service-name overrides', () async {
      final result = await Process.run(
        scriptPath,
        [
          '--port',
          '9090',
          '--udp-port',
          '9091',
          '--browser',
          'firefox',
          '--service-name',
          'myou-custom',
          '--no-start',
          '--target-dir',
          tempDir.path,
        ],
      );
      expect(result.exitCode, 0, reason: 'stdout: ${result.stdout}\nstderr: ${result.stderr}');

      final unitFile = File('${tempDir.path}/myou-custom.service');
      expect(unitFile.existsSync(), isTrue);

      final content = unitFile.readAsStringSync();
      expect(content, contains('WorkingDirectory=$serverDir'));
      expect(
        content,
        contains(
            'ExecStart="$serverDir/start_server.sh" --port 9090 --udp-port 9091 --browser firefox'),
      );
    });

    test('rejects invalid port and browser values without writing a unit file', () async {
      final badPortAlpha = await Process.run(
        scriptPath,
        ['--port', 'abc', '--no-start', '--target-dir', tempDir.path],
      );
      expect(badPortAlpha.exitCode, isNot(0));

      final badPortRange = await Process.run(
        scriptPath,
        ['--port', '70000', '--no-start', '--target-dir', tempDir.path],
      );
      expect(badPortRange.exitCode, isNot(0));

      final badBrowser = await Process.run(
        scriptPath,
        ['--browser', 'chrome;id', '--no-start', '--target-dir', tempDir.path],
      );
      expect(badBrowser.exitCode, isNot(0));

      expect(tempDir.listSync(), isEmpty);
    });

    test('rejects leading-zero, octal, boundary, and overflow ports with stderr error', () async {
      for (final badPort in ['0', '08', '65536', '18446744073709551617']) {
        final res = await Process.run(
          scriptPath,
          ['--port', badPort, '--no-start', '--target-dir', tempDir.path],
        );
        expect(res.exitCode, isNot(0), reason: 'port=$badPort should fail');
        expect(res.stderr.toString(), contains('invalid port'), reason: 'port=$badPort stderr');
      }
      expect(tempDir.listSync(), isEmpty);
    });

    test('rejects leading-dash tokens and empty target-dir with stderr error', () async {
      final badName = await Process.run(
        scriptPath,
        ['--service-name', '--bad', '--no-start', '--target-dir', tempDir.path],
      );
      expect(badName.exitCode, isNot(0));
      expect(badName.stderr.toString(), contains('invalid service-name'));

      final badBrowser = await Process.run(
        scriptPath,
        ['--browser', '-bad', '--no-start', '--target-dir', tempDir.path],
      );
      expect(badBrowser.exitCode, isNot(0));
      expect(badBrowser.stderr.toString(), contains('invalid browser'));

      final emptyTarget = await Process.run(
        scriptPath,
        ['--no-start', '--target-dir', ''],
      );
      expect(emptyTarget.exitCode, isNot(0));
      expect(emptyTarget.stderr.toString(), contains('target-dir'));
    });

    test('renders full template fields, quoted ExecStart, and leaves no temp files on overwrite',
        () async {
      final first = await Process.run(
        scriptPath,
        ['--service-name', 'myou-proxy.service', '--no-start', '--target-dir', tempDir.path],
      );
      expect(first.exitCode, 0, reason: 'stderr: ${first.stderr}');
      final second = await Process.run(
        scriptPath,
        ['--service-name', 'myou-proxy', '--no-start', '--target-dir', tempDir.path],
      );
      expect(second.exitCode, 0, reason: 'stderr: ${second.stderr}');

      final entries = tempDir.listSync();
      expect(entries.length, 3);
      expect(File('${tempDir.path}/myou-proxy.service').existsSync(), isTrue);
      expect(File('${tempDir.path}/myou-proxy-ytdlp-update.service').existsSync(), isTrue);
      expect(File('${tempDir.path}/myou-proxy-ytdlp-update.timer').existsSync(), isTrue);
      final content = File('${tempDir.path}/myou-proxy.service').readAsStringSync();
      expect(content, contains('RestartSec=5'));
      expect(content, contains('Environment=PATH=%h/bin:%h/.local/bin:'));
      expect(content, contains('StandardOutput=journal'));
      expect(content, contains('StandardError=journal'));
      expect(
        content,
        contains(
            'ExecStart="$serverDir/start_server.sh" --port 8090 --udp-port 8091 --browser chrome'),
      );
      final updateService =
          File('${tempDir.path}/myou-proxy-ytdlp-update.service').readAsStringSync();
      expect(updateService, contains('Type=oneshot'));
      expect(updateService, contains('ExecStart="$serverDir/update_ytdlp.sh"'));
      final updateTimer = File('${tempDir.path}/myou-proxy-ytdlp-update.timer').readAsStringSync();
      expect(updateTimer, contains('OnCalendar=hourly'));
      expect(updateTimer, contains('RandomizedDelaySec=5m'));
      expect(updateTimer, contains('Unit=myou-proxy-ytdlp-update.service'));
      expect(updateTimer, isNot(contains('__UPDATE_SERVICE_NAME__')));
    });

    test('invokes systemctl daemon-reload, enable --, and restart -- when starting', () async {
      final stubBinDir = await Directory.systemTemp.createTemp('myou_systemctl_stub_');
      final logFile = File('${stubBinDir.path}/calls.log');
      final stubSystemctl = File('${stubBinDir.path}/systemctl')
        ..writeAsStringSync('#!/usr/bin/env bash\necho "\$*" >> "${logFile.path}"\n');
      await Process.run('chmod', ['+x', stubSystemctl.path]);

      try {
        final env = Map<String, String>.from(Platform.environment);
        env['PATH'] = '${stubBinDir.path}:${env['PATH'] ?? ''}';
        final result = await Process.run(
          scriptPath,
          ['--skip-ytdlp-download', '--target-dir', tempDir.path],
          environment: env,
        );
        expect(result.exitCode, 0, reason: 'stderr: ${result.stderr}');
        final lines = logFile.readAsLinesSync();
        expect(lines, [
          '--user daemon-reload',
          '--user enable -- myou-proxy.service',
          '--user restart -- myou-proxy.service',
          '--user enable --now -- myou-proxy-ytdlp-update.timer',
        ]);
      } finally {
        await stubBinDir.delete(recursive: true);
      }
    });
  });
}
