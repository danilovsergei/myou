import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const int maxProcessStdoutBytes = 16 * 1024 * 1024;
const int maxProcessStderrBytes = 256 * 1024;

typedef _CappedStreamReader = ({Future<String> future, Future<void> Function() cancel});

_CappedStreamReader _startCappedStream(
  Stream<List<int>> stream, {
  required String label,
  required int maxBytes,
  required bool failOnOverflow,
  void Function()? onOverflow,
}) {
  final iter = StreamIterator<List<int>>(stream);
  Future<void> safeCancel() async {
    try {
      await iter.cancel();
    } catch (_) {
      // Pipe may already be closed after process exit or SIGKILL.
    }
  }

  final future = () async {
    final builder = BytesBuilder(copy: false);
    var truncated = false;
    try {
      while (await iter.moveNext()) {
        final chunk = iter.current;
        final room = maxBytes - builder.length;
        if (room <= 0) {
          if (failOnOverflow) {
            onOverflow?.call();
            throw ProcessException('', const [], 'process $label exceeded $maxBytes bytes');
          }
          truncated = true;
          continue;
        }
        if (chunk.length > room) {
          if (failOnOverflow) {
            onOverflow?.call();
            throw ProcessException('', const [], 'process $label exceeded $maxBytes bytes');
          }
          builder.add(chunk.sublist(0, room));
          truncated = true;
          continue;
        }
        builder.add(chunk);
      }
      final text = utf8.decode(builder.takeBytes(), allowMalformed: true);
      return truncated ? '$text\n[$label truncated at $maxBytes bytes]' : text;
    } finally {
      await safeCancel();
    }
  }();
  return (future: future, cancel: safeCancel);
}

typedef PythonProcessRunner = Future<ProcessResult> Function(String executable, List<String> args);

String resolvePythonExecutable({String? pythonPath, String? ytdlpPath}) {
  if (pythonPath != null && pythonPath.isNotEmpty) {
    return pythonPath;
  }
  if (ytdlpPath != null && ytdlpPath.isNotEmpty) {
    final file = File(ytdlpPath);
    if (file.existsSync()) {
      try {
        final handle = file.openSync();
        final List<int> headerBytes;
        try {
          headerBytes = handle.readSync(128);
        } finally {
          handle.closeSync();
        }
        if (headerBytes.length >= 2 && headerBytes[0] == 0x23 && headerBytes[1] == 0x21) {
          final header = utf8.decode(headerBytes, allowMalformed: true);
          final firstLine = const LineSplitter().convert(header).first.substring(2).trim();
          final parts = firstLine.split(RegExp(r'\s+'));
          if (parts.isNotEmpty && parts[0].toLowerCase().contains('python')) {
            return parts[0];
          }
          if (parts.length > 1 &&
              (parts[0].endsWith('/env') || parts[0] == 'env') &&
              parts[1].toLowerCase().contains('python')) {
            return parts[1];
          }
        }
      } catch (e) {
        stderr.writeln('[PYTHON] Failed to inspect shebang in $ytdlpPath: $e');
      }
    }
  }
  return 'python3';
}

Future<ProcessResult> runProcessWithTimeout(
  String executable,
  List<String> args, {
  required Duration timeout,
  PythonProcessRunner? override,
}) async {
  if (override != null) {
    return override(executable, args);
  }
  final process = await Process.start(executable, args);
  final stdoutReader = _startCappedStream(
    process.stdout,
    label: 'stdout',
    maxBytes: maxProcessStdoutBytes,
    failOnOverflow: true,
    onOverflow: () => process.kill(ProcessSignal.sigkill),
  );
  final stderrReader = _startCappedStream(
    process.stderr,
    label: 'stderr',
    maxBytes: maxProcessStderrBytes,
    failOnOverflow: false,
  );

  Future<void> killAndDrain() async {
    process.kill(ProcessSignal.sigkill);
    await Future.wait([
      stdoutReader.future.catchError((_) => ''),
      stderrReader.future.catchError((_) => ''),
    ]).timeout(const Duration(seconds: 2), onTimeout: () => const ['', '']);
    await Future.wait([stdoutReader.cancel(), stderrReader.cancel()])
        .timeout(const Duration(seconds: 1), onTimeout: () => const [null, null]);
  }

  try {
    final results = await Future.wait<Object>(
      [stdoutReader.future, stderrReader.future, process.exitCode],
      eagerError: true,
    ).timeout(timeout);
    return ProcessResult(
      process.pid,
      results[2] as int,
      results[0] as String,
      results[1] as String,
    );
  } on TimeoutException {
    await killAndDrain();
    return ProcessResult(process.pid, -1, '', 'timed out after ${timeout.inSeconds}s');
  } catch (_) {
    await killAndDrain();
    rethrow;
  }
}
