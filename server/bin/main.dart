import 'dart:io';
import 'package:args/args.dart';
import 'package:myou_server/channel_stats_store.dart';
import 'package:myou_server/myou_proxy_server.dart';
import 'package:myou_server/voice_transcriber.dart';
import 'package:myou_server/ytdlp_runner.dart';

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('port', abbr: 'p', defaultsTo: '8090', help: 'HTTP proxy listen port')
    ..addOption('udp-port', defaultsTo: '8091', help: 'UDP discovery port')
    ..addOption('browser', defaultsTo: 'chrome', help: 'Browser for recommendation cookies')
    ..addOption('limit', defaultsTo: '30', help: 'Default recommendations playlist limit')
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show usage');

  final results = parser.parse(arguments);
  if (results['help'] as bool) {
    print(parser.usage);
    return;
  }

  final port = int.parse(results['port'] as String);
  final udpPort = int.parse(results['udp-port'] as String);
  final browser = results['browser'] as String;
  final limit = int.parse(results['limit'] as String);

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
    httpPort: port,
    udpPort: udpPort,
    defaultRecommendationsLimit: limit,
    runner: ProcessYtDlpRunner(browser: browser),
    voiceTranscriber: voiceTranscriber,
    channelStatsPath: ChannelStatsStore.defaultStoragePath(),
  );

  await server.start();

  Future<void> shutdown(ProcessSignal signal) async {
    print('\n[MYOU_SERVER] Received $signal, shutting down...');
    await server.stop();
    voiceTranscriber?.close();
    exit(0);
  }

  ProcessSignal.sigint.watch().listen(shutdown);
  ProcessSignal.sigterm.watch().listen(shutdown);
}
