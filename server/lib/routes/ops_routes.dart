import 'dart:convert';
import 'dart:io';

import '../http_client_utils.dart';
import '../log_uploader.dart';
import '../update_catalog.dart';
import '../voice_context_coordinator.dart';
import '../voice_transcriber.dart';
import 'server_route_context.dart';

/// Handlers for log upload, voice transcription, and APK update discovery/download.
class OpsRoutes {
  static const int _maxLogUploadBodyBytes = 1024 * 1024;
  static const int _maxTranscribeBodyBytes = 2 * 1024 * 1024;
  static const Set<String> _allowedTranscribeMimeTypes = {
    'audio/wav',
    'audio/x-wav',
    'audio/wave',
    'audio/pcm',
    'audio/mpeg',
    'audio/mp3',
    'audio/ogg',
    'audio/webm',
    'audio/flac',
    'audio/aac',
    'audio/mp4',
  };

  final ServerRouteContext ctx;
  final LogUploader logUploader;
  final VoiceTranscriber? voiceTranscriber;
  final VoiceContextCoordinator voiceContext;
  final UpdateCatalog updateCatalog;

  const OpsRoutes({
    required this.ctx,
    required this.logUploader,
    required this.voiceTranscriber,
    required this.voiceContext,
    required this.updateCatalog,
  });

  Future<void> handleLogUpload(HttpRequest req) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (await ctx.rejectCrossOrigin(req, 'cross-origin log upload not allowed')) {
      return;
    }

    final bytes = await ctx.readBoundedBytes(
      req,
      _maxLogUploadBodyBytes,
      tooLargeMessage: 'Log payload too large (max 1 MB)',
    );
    if (bytes == null) return;
    final String rawBody;
    try {
      rawBody = utf8.decode(bytes);
    } on FormatException {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'Invalid UTF-8 log payload'});
      return;
    }

    final mime = req.headers.contentType?.mimeType.trim().toLowerCase() ?? '';
    final String content;
    if (mime == 'application/json') {
      try {
        final decoded = jsonDecode(rawBody);
        if (decoded is! Map || decoded['content'] is! String) {
          await ctx.sendJson(
            req,
            HttpStatus.badRequest,
            {'error': 'JSON body must include string field "content"'},
          );
          return;
        }
        content = decoded['content'] as String;
      } on FormatException {
        await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'Malformed JSON body'});
        return;
      }
    } else {
      content = rawBody;
    }

    if (content.trim().isEmpty) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'Log content is empty'});
      return;
    }

    final sw = Stopwatch()..start();
    try {
      final url = await logUploader.upload(content);
      ctx.log('[LOGS_UPLOAD] Uploaded ${bytes.length} bytes in ${sw.elapsedMilliseconds}ms');
      await ctx.sendJson(req, HttpStatus.ok, {'url': url});
    } on LogUploadException catch (e) {
      ctx.log('[LOGS_UPLOAD] Upload failed HTTP ${e.statusCode}: ${e.message}');
      await ctx.sendJson(req, e.statusCode, {'error': e.message});
    }
  }

  Future<void> handleTranscribe(HttpRequest req) async {
    if (!await ensureHttpMethod(
      req,
      allowedMethods: const ['POST'],
      sendJson: ctx.sendJson,
    )) {
      return;
    }
    if (await ctx.rejectCrossOrigin(req, 'cross-origin transcription not allowed')) {
      return;
    }

    final transcriber = voiceTranscriber;
    if (transcriber == null || !transcriber.isConfigured) {
      await ctx.sendJson(
        req,
        HttpStatus.serviceUnavailable,
        {'error': 'Voice transcription is not configured on this server.'},
      );
      return;
    }

    final rawMime = req.headers.contentType?.mimeType.trim().toLowerCase() ?? '';
    final mimeType = rawMime == 'application/octet-stream' ? 'audio/wav' : rawMime;
    if (!_allowedTranscribeMimeTypes.contains(mimeType)) {
      await ctx.sendJson(
        req,
        HttpStatus.badRequest,
        {'error': 'Unsupported audio content type: $mimeType'},
      );
      return;
    }

    final audioBytes = await ctx.readBoundedBytes(
      req,
      _maxTranscribeBodyBytes,
      tooLargeMessage: 'Audio payload too large (max 2 MB)',
    );
    if (audioBytes == null) return;
    if (audioBytes.isEmpty) {
      await ctx.sendJson(req, HttpStatus.badRequest, {'error': 'Audio payload is empty'});
      return;
    }

    final sw = Stopwatch()..start();
    final vocabulary = voiceContext.voiceVocabulary;
    try {
      final String text;
      if (transcriber is VocabularyAwareVoiceTranscriber && vocabulary.isNotEmpty) {
        text = await transcriber.transcribeWithVocabulary(
          audioBytes,
          mimeType: mimeType,
          customVocabulary: vocabulary,
        );
      } else {
        text = await transcriber.transcribe(audioBytes, mimeType: mimeType);
      }
      ctx.log(
        '[VOICE] Transcribed ${audioBytes.length} bytes ($mimeType, vocab=${vocabulary.length}) '
        '-> ${text.length} chars in ${sw.elapsedMilliseconds}ms',
      );
      await ctx.sendJson(req, HttpStatus.ok, {
        'text': text,
        'provider': transcriber.providerName,
      });
    } on VoiceTranscribeException catch (e) {
      ctx.log('[VOICE] Transcription error HTTP ${e.statusCode}: ${e.message}');
      await ctx.sendJson(req, e.statusCode, {'error': e.message});
    }
  }

  Future<void> handleUpdatesLatest(HttpRequest req) async {
    if (!await ctx.ensureGet(req, allowHead: true)) return;
    final target = req.uri.queryParameters['target'] ?? '';
    final abi = req.uri.queryParameters['abi'] ?? '';
    final candidate = updateCatalog.selectLatest(
      baseUrl: ctx.baseUrlFor(req),
      target: target,
      abi: abi,
    );
    if (candidate == null) {
      await ctx.sendJson(req, HttpStatus.notFound, {
        'error': 'No APK builds found on this server.',
      });
      return;
    }
    await ctx.sendJson(req, HttpStatus.ok, candidate.toUpdateJson());
  }

  Future<void> handleDownload(HttpRequest req, String filename) async {
    if (!await ctx.ensureGet(req, allowHead: true)) return;
    final file = updateCatalog.resolveDownloadFile(filename);
    if (file == null) {
      await ctx.sendJson(req, HttpStatus.notFound, {
        'error': 'APK not found: $filename',
      });
      return;
    }

    final int size;
    try {
      size = await file.length();
    } on FileSystemException {
      await ctx.sendJson(req, HttpStatus.notFound, {
        'error': 'APK not found: $filename',
      });
      return;
    }
    req.response.statusCode = HttpStatus.ok;
    req.response.headers.contentType = ContentType('application', 'vnd.android.package-archive');
    req.response.headers.set(
      'Content-Disposition',
      'attachment; filename="$filename"',
    );
    req.response.headers.contentLength = size;

    if (req.method != 'HEAD') {
      try {
        await req.response.addStream(file.openRead());
      } on FileSystemException catch (e) {
        ctx.log('[DOWNLOAD] File read error for $filename: ${formatSafeUpstreamError(e)}');
      } catch (_) {
        // Client aborted APK download mid-stream.
      }
    }
    try {
      await req.response.close();
    } catch (_) {
      // Response sink may already be closed after client disconnect.
    }
  }
}
