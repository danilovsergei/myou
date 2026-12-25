import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'http_client_utils.dart';

class VoiceTranscribeException implements Exception {
  final int statusCode;
  final String message;

  const VoiceTranscribeException(this.statusCode, this.message);

  @override
  String toString() => 'VoiceTranscribeException($statusCode): $message';
}

abstract class VoiceTranscriber {
  bool get isConfigured;
  String get providerName;

  Future<String> transcribe(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
  });

  void close() {}
}

abstract interface class VocabularyAwareVoiceTranscriber implements VoiceTranscriber {
  Future<String> transcribeWithVocabulary(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    List<String> customVocabulary = const [],
  });
}

/// Transcribes short voice-search audio clips using the Gemini API.
class GeminiVoiceTranscriber implements VocabularyAwareVoiceTranscriber {
  static const String defaultModel = 'gemini-transcribe-1';
  static const String defaultBaseUrl = 'https://generativelanguage.googleapis.com';
  static const Duration defaultTimeout = Duration(seconds: 20);
  static const int maxCustomVocabularyTerms = 1000;
  static const int _maxVocabularyTermLength = 100;
  static const int _maxResponseBytes = 1 * 1024 * 1024;
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  /// Normalizes, deduplicates case-insensitively, drops overly short/long entries,
  /// and caps a list of custom vocabulary terms preserving first-seen order/casing.
  static List<String> sanitizeCustomVocabulary(
    Iterable<String> raw, {
    int maxTerms = maxCustomVocabularyTerms,
  }) {
    if (maxTerms <= 0) return const [];
    final seen = <String>{};
    final out = <String>[];
    for (final entry in raw) {
      if (out.length >= maxTerms) break;
      final normalized = entry.replaceAll(_whitespaceRegex, ' ').trim();
      if (normalized.length < 2 || normalized.length > _maxVocabularyTermLength) {
        continue;
      }
      if (seen.add(normalized.toLowerCase())) {
        out.add(normalized);
      }
    }
    return out;
  }

  final String _apiKey;
  final String model;
  final String baseUrl;
  final Duration timeout;
  final void Function(String) _logger;
  final HttpClient _httpClient = HttpClient()..connectionTimeout = const Duration(seconds: 5);

  GeminiVoiceTranscriber({
    required String apiKey,
    String? model,
    String? baseUrl,
    this.timeout = defaultTimeout,
    void Function(String)? logger,
  })  : _apiKey = apiKey.trim(),
        model = (model != null && model.trim().isNotEmpty) ? model.trim() : defaultModel,
        baseUrl = _validateBaseUrl(
          (baseUrl != null && baseUrl.trim().isNotEmpty) ? baseUrl.trim() : defaultBaseUrl,
        ),
        _logger = logger ?? _defaultLogger;

  static void _defaultLogger(String message) => stderr.writeln(message);

  static String _validateBaseUrl(String raw) {
    final stripped = _stripTrailingSlash(raw);
    final uri = Uri.tryParse(stripped);
    if (uri == null ||
        (uri.scheme != 'https' && uri.scheme != 'http') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError.value(
          raw, 'baseUrl', 'must be an HTTP(S) base URL without query/fragment');
    }
    return stripped;
  }

  static String _stripTrailingSlash(String url) {
    var result = url;
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  @override
  bool get isConfigured => _apiKey.isNotEmpty;

  @override
  String get providerName => 'gemini';

  @override
  Future<String> transcribe(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
  }) =>
      transcribeWithVocabulary(audioBytes, mimeType: mimeType);

  @override
  Future<String> transcribeWithVocabulary(
    Uint8List audioBytes, {
    String mimeType = 'audio/wav',
    List<String> customVocabulary = const [],
  }) async {
    if (!isConfigured) {
      throw const VoiceTranscribeException(
        HttpStatus.serviceUnavailable,
        'Voice transcription is not configured on this server.',
      );
    }
    if (audioBytes.isEmpty) {
      throw const VoiceTranscribeException(
        HttpStatus.badRequest,
        'Audio payload is empty.',
      );
    }

    final deadline = DateTime.now().add(timeout);
    final encodedAudio = base64Encode(audioBytes);
    final sanitizedVocab = sanitizeCustomVocabulary(customVocabulary);
    if (sanitizedVocab.isEmpty) {
      return _transcribeViaGenerateContent(
        encodedAudio,
        mimeType: mimeType,
        deadline: deadline,
      );
    }

    return _transcribeViaInteractions(
      encodedAudio,
      mimeType: mimeType,
      customVocabulary: sanitizedVocab,
      deadline: deadline,
    );
  }

  Future<({int statusCode, String body})> _postJson(
    Uri uri,
    String payload, {
    required DateTime deadline,
  }) async {
    final encodedBody = utf8.encode(payload);
    final resp = await sendHttpRequestWithTimeout(
      _httpClient,
      'POST',
      uri,
      timeout: remainingUntil(
        deadline,
        message: 'Gemini voice transcription timed out',
        totalTimeout: timeout,
      ),
      timeoutMessage: 'Gemini voice transcription timed out',
      configure: (req) {
        req.followRedirects = false;
        req.headers.contentType = ContentType.json;
        req.headers.set('x-goog-api-key', _apiKey);
        req.contentLength = encodedBody.length;
        req.add(encodedBody);
      },
    );
    final body = await readUtf8StreamWithTimeout(
      resp,
      timeout,
      deadline: deadline,
      timeoutMessage: 'Gemini voice transcription timed out',
      maxBytes: _maxResponseBytes,
    );
    return (statusCode: resp.statusCode, body: body);
  }

  Future<T> _runWithErrorMapping<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on VoiceTranscribeException {
      rethrow;
    } on TimeoutException {
      throw const VoiceTranscribeException(
        HttpStatus.badGateway,
        'Gemini voice transcription timed out.',
      );
    } on IOException catch (e) {
      throw VoiceTranscribeException(
        HttpStatus.badGateway,
        _redactSecret('Gemini voice transcription network error: $e'),
      );
    } on FormatException {
      throw const VoiceTranscribeException(
        HttpStatus.badGateway,
        'Invalid response from Gemini voice transcription API.',
      );
    }
  }

  Future<String> _transcribeViaInteractions(
    String encodedAudio, {
    required String mimeType,
    required List<String> customVocabulary,
    required DateTime deadline,
  }) async {
    final uri = Uri.parse('$baseUrl/v1beta/interactions');
    final payload = jsonEncode({
      'model': model,
      'store': false,
      'input': [
        {
          'type': 'audio',
          'data': encodedAudio,
          'mime_type': mimeType,
        },
      ],
      'generation_config': {
        'transcription_config': {
          'custom_vocabulary': customVocabulary,
        },
      },
    });

    final outcome = await _runWithErrorMapping<({String? text, bool fallback})>(() async {
      final res = await _postJson(uri, payload, deadline: deadline);
      if (res.statusCode == HttpStatus.badRequest || res.statusCode == HttpStatus.notFound) {
        final detail = _redactSecret(_extractUpstreamError(res.body, res.statusCode));
        _logger(
          '[MYOU_SERVER] [VOICE] /v1beta/interactions returned HTTP ${res.statusCode} '
          '($detail); falling back to :generateContent without custom_vocabulary',
        );
        return (text: null, fallback: true);
      }
      _throwIfErrorResponse(res.statusCode, res.body);
      return (text: _parseInteractionTranscript(res.body), fallback: false);
    });
    if (outcome.fallback) {
      return _transcribeViaGenerateContent(
        encodedAudio,
        mimeType: mimeType,
        deadline: deadline,
      );
    }
    return outcome.text ?? '';
  }

  Future<String> _transcribeViaGenerateContent(
    String encodedAudio, {
    required String mimeType,
    required DateTime deadline,
  }) {
    final uri = Uri.parse('$baseUrl/v1beta/models/${Uri.encodeComponent(model)}:generateContent');
    final payload = jsonEncode({
      'contents': [
        {
          'parts': [
            {
              'inline_data': {
                'mime_type': mimeType,
                'data': encodedAudio,
              },
            },
          ],
        },
      ],
    });

    return _runWithErrorMapping<String>(() async {
      final resp = await _postJson(uri, payload, deadline: deadline);
      _throwIfErrorResponse(resp.statusCode, resp.body);
      return _parseTranscript(resp.body);
    });
  }

  void _throwIfErrorResponse(int statusCode, String body) {
    if (statusCode == HttpStatus.tooManyRequests) {
      throw const VoiceTranscribeException(
        HttpStatus.tooManyRequests,
        'Gemini voice transcription quota exceeded. Try again shortly.',
      );
    }
    if (statusCode < 200 || statusCode >= 300) {
      final detail = _extractUpstreamError(body, statusCode);
      throw VoiceTranscribeException(
        HttpStatus.badGateway,
        _redactSecret(detail),
      );
    }
  }

  String _parseInteractionTranscript(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return '';

    final buffer = StringBuffer();
    final steps = decoded['steps'];
    if (steps is List) {
      for (final step in steps) {
        if (step is! Map) continue;
        final type = step['type'];
        if (type != null && type != 'model_output') continue;
        final content = step['content'];
        if (content is! List) continue;
        final stepBuf = StringBuffer();
        for (final item in content) {
          if (item is Map && item['text'] is String) {
            stepBuf.write(item['text'] as String);
          }
        }
        final stepText = stepBuf.toString().trim();
        if (stepText.isNotEmpty) {
          if (buffer.isNotEmpty) buffer.write(' ');
          buffer.write(stepText);
        }
      }
    }

    if (buffer.isEmpty) {
      final outputs = decoded['outputs'];
      if (outputs is List) {
        for (final item in outputs) {
          if (item is Map && item['text'] is String) {
            final text = (item['text'] as String).trim();
            if (text.isNotEmpty) {
              if (buffer.isNotEmpty) buffer.write(' ');
              buffer.write(text);
            }
          }
        }
      }
    }

    return _normalizeTranscript(buffer.toString());
  }

  String _parseTranscript(String body) {
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) return '';
    final candidates = decoded['candidates'];
    if (candidates is! List || candidates.isEmpty) return '';
    final first = candidates.first;
    if (first is! Map<String, dynamic>) return '';
    final content = first['content'];
    if (content is! Map<String, dynamic>) return '';
    final parts = content['parts'];
    if (parts is! List || parts.isEmpty) return '';

    final buffer = StringBuffer();
    for (final part in parts) {
      if (part is Map && part['text'] is String) {
        buffer.write(part['text'] as String);
      }
    }
    return _normalizeTranscript(buffer.toString());
  }

  String _normalizeTranscript(String raw) {
    var cleaned = raw.replaceAll(_whitespaceRegex, ' ').trim();
    if (cleaned.length >= 2) {
      final first = cleaned[0];
      final last = cleaned[cleaned.length - 1];
      final inner = cleaned.substring(1, cleaned.length - 1);
      if (((first == '"' && last == '"') || (first == "'" && last == "'")) &&
          !inner.contains(first)) {
        cleaned = inner.trim();
      }
    }
    return cleaned;
  }

  String _extractUpstreamError(String body, int statusCode) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final msg = (decoded['error'] as Map)['message'];
        if (msg is String && msg.trim().isNotEmpty) {
          return 'Gemini API error (HTTP $statusCode): ${msg.trim()}';
        }
      }
    } catch (_) {
      // Non-JSON upstream error body; fall back to HTTP status code message.
    }
    return 'Gemini API error (HTTP $statusCode)';
  }

  String _redactSecret(String text) {
    if (_apiKey.isEmpty) return text;
    return text.replaceAll(_apiKey, '[REDACTED]');
  }

  @override
  void close() {
    _httpClient.close(force: true);
  }
}
