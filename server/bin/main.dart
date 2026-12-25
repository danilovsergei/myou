import 'dart:io';
import 'package:args/args.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/voice_transcriber.dart';

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('port', abbr: 'p', defaultsTo: '8090', help: 'HTTP proxy listen port')
    ..addOption('udp-port', defaultsTo: '8091', help: 'UDP discovery port')
    ..addOption('browser', defaultsTo: 'chrome', help: 'Browser for recommendation cookies')
    ..addOption('limit', defaultsTo: '30', help: 'Default recommendations playlist limit')
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage');

  final ArgResults results;
  try {
    results = parser.parse(arguments);
  } on FormatException catch (e) {
    stderr.writeln('Error: ${e.message}');
    stderr.writeln(parser.usage);
    exitCode = 64;
    return;
  }
  if (results['help'] as bool) {
    print(parser.usage);
    return;
  }

  int? parseIntOption(String name, {required int min, int? max}) {
    final raw = results[name] as String;
    final parsed = int.tryParse(raw);
    if (parsed == null || parsed < min || (max != null && parsed > max)) {
      final range = max != null ? '$min..$max' : '>= $min';
      stderr.writeln('Invalid integer for --$name (expected $range): "$raw"');
      exitCode = 64;
      return null;
    }
    return parsed;
  }

  final port = parseIntOption('port', min: 0, max: 65535);
  final udpPort = parseIntOption('udp-port', min: 0, max: 65535);
  final limit = parseIntOption('limit', min: 1);
  if (port == null || udpPort == null || limit == null) {
    return;
  }
  final browser = results['browser'] as String;

  final geminiApiKey = Platform.environment['GEMINI_API_KEY']?.trim() ?? '';
  final geminiModel = Platform.environment['GEMINI_TRANSCRIBE_MODEL']?.trim() ?? '';
  final voiceTranscriber = geminiApiKey.isNotEmpty
      ? GeminiVoiceTranscriber(
          apiKey: geminiApiKey,
          model: geminiModel.isNotEmpty ? geminiModel : GeminiVoiceTranscriber.defaultModel,
        )
      : null;
  if (voiceTranscriber != null) {
    print('[MYOU_SERVER] Gemini voice transcription enabled (model=${voiceTranscriber.model})');
  } else {
    print('[MYOU_SERVER] Gemini voice transcription disabled (GEMINI_API_KEY not set)');
  }

  final server = MyouProxyServer(
    config: MyouServerConfig(
      httpPort: port,
      udpPort: udpPort,
      defaultRecommendationsLimit: limit,
      channelStatsPath: ChannelStatsStore.defaultStoragePath(),
    ),
    browser: browser,
    voiceTranscriber: voiceTranscriber,
  );

  try {
    await server.start();
  } catch (_) {
    voiceTranscriber?.close();
    rethrow;
  }

  var shuttingDown = false;
  Future<void> shutdown(ProcessSignal signal) async {
    if (shuttingDown) return;
    shuttingDown = true;
    print('\n[MYOU_SERVER] Received $signal, shutting down...');
    var exitCode = 0;
    try {
      await server.stop();
    } catch (e, st) {
      stderr.writeln('[MYOU_SERVER] Error during shutdown: $e\n$st');
      exitCode = 1;
    } finally {
      voiceTranscriber?.close();
    }
    exit(exitCode);
  }

  ProcessSignal.sigint.watch().listen(shutdown);
  ProcessSignal.sigterm.watch().listen(shutdown);
}
