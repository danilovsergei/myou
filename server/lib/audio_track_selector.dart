import 'package:myou_protocol/myou_protocol.dart';

/// Pure audio track selection, ranking, and label normalization for yt-dlp manifests.
class AudioTrackSelector {
  static const List<String> _liveAudioItags = ['234', '233'];
  static const List<String> _vodAudioItags = ['140', '251'];

  static final RegExp _descriptiveWordRe = RegExp(
    r'\(\s*descriptive\s*\)|\bdescriptive\b|\baudio\s+description\b',
    caseSensitive: false,
  );
  static final RegExp _originalWordRe = RegExp(
    r'\(\s*original\s*\)|\boriginal\b',
    caseSensitive: false,
  );
  static final RegExp _defaultTagRe = RegExp(r'\(default\)', caseSensitive: false);
  static final RegExp _langSplitRe = RegExp(r'[-_]');
  static final RegExp _multiSpaceRe = RegExp(r'\s+');

  static String _baseItag(String formatId) => formatId.split('-').first;

  static bool isHlsFormat(Map<String, dynamic> format) {
    final protocol = (format['protocol'] ?? '').toString().toLowerCase();
    final url = (format['url'] ?? '').toString().toLowerCase();
    return protocol.contains('m3u8') || url.contains('manifest.googlevideo.com');
  }

  static bool _isDescriptiveAudio(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    final track = (f['audio_track'] ?? '').toString();
    return _descriptiveWordRe.hasMatch(note) || _descriptiveWordRe.hasMatch(track);
  }

  static bool _isExplicitOriginalAudio(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    final langPref = (f['language_preference'] as num?)?.toInt();
    return _originalWordRe.hasMatch(note) || (langPref != null && langPref >= 10);
  }

  static bool _isDefaultAudioNote(Map<String, dynamic> f) {
    final note = (f['format_note'] ?? '').toString();
    return _defaultTagRe.hasMatch(note);
  }

  static bool _languageMatches(String trackLang, String videoLang) {
    final t = trackLang.trim().toLowerCase();
    final v = videoLang.trim().toLowerCase();
    if (t.isEmpty || v.isEmpty) return false;
    if (t == v) return true;
    return t.split(_langSplitRe).first == v.split(_langSplitRe).first;
  }

  static final RegExp _qualifierTokensRe = RegExp(
    r'\b(?:original|descriptive|default|ultralow|drc|tiny|dash|hls)\b'
    r'|\baudio\b(?!\s+description\b)'
    r'|\(\s*(?:low|medium|high)\s*\)'
    r'|(?<=\()\s*(?:low|medium|high)(?=\s*[,;)])'
    r'|(?<=,)\s*(?:low|medium|high)(?=\s*(?:[,;)]|$))'
    r'|(?<=;)\s*(?:low|medium|high)(?=\s*(?:[,;)]|$))'
    r'|(?<=-)\s*(?:low|medium|high)(?=\s*(?:[,;)]|$))'
    r'|^\s*(?:low|medium|high)\s*$',
    caseSensitive: false,
  );
  static final RegExp _emptyParensRe = RegExp(r'\(\s*\)');
  static final RegExp _repeatedParenCommaRe = RegExp(r'(?:[,;]\s*)+[,;]');
  static final RegExp _leadingParenPunctRe = RegExp(r'\(\s*[,;\s-]*');
  static final RegExp _trailingParenPunctRe = RegExp(r'[,;\s-]*\)');
  static final RegExp _dashBeforeParenRe = RegExp(r'\s+-\s*(?=\()');
  static final RegExp _danglingDashRe = RegExp(r'(?:^\s*-\s*|\s*-\s*$)');
  static final RegExp _commaOutsideParensRe = RegExp(r',(?![^()]*\))');

  static String _cleanAudioLabel(Map<String, dynamic> f, {required bool isDescriptive}) {
    final rawNote = (f['format_note'] ?? '').toString();
    // Strip known qualifier tokens and collapse dangling punctuation inside parentheses
    // before splitting on top-level commas so labels stay balanced.
    final stripped = rawNote
        .replaceAll(_qualifierTokensRe, '')
        .replaceAll(_repeatedParenCommaRe, ',')
        .replaceAll(_leadingParenPunctRe, '(')
        .replaceAll(_trailingParenPunctRe, ')')
        .replaceAll(_emptyParensRe, '')
        .replaceAll(_dashBeforeParenRe, ' ');
    final firstSeg = stripped
        .split(_commaOutsideParensRe)
        .map((s) => s.replaceAll(_multiSpaceRe, ' ').replaceAll(_danglingDashRe, '').trim())
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');
    final cleaned = firstSeg.trim();

    String baseLabel;
    if (cleaned.isNotEmpty) {
      baseLabel = cleaned;
    } else {
      final lang = (f['language'] ?? '').toString().trim();
      baseLabel = lang.isNotEmpty ? lang : 'Default';
    }

    if (isDescriptive && !_descriptiveWordRe.hasMatch(baseLabel)) {
      return '$baseLabel (Descriptive)';
    }
    return baseLabel;
  }

  /// Selects the best representative track per language (and descriptive variant),
  /// ordered with original tracks first and descriptive tracks last.
  static List<AudioTrackOption> selectAudioTracks(
    List<Map<String, dynamic>> formats, {
    required String videoId,
    required String baseUrl,
    required bool preferHls,
    required String manifestLanguage,
  }) {
    bool isPlayableAudio(Map<String, dynamic> f) {
      final vcodec = (f['vcodec'] ?? 'none').toString();
      final acodec = f['acodec']?.toString();
      final fId = (f['format_id'] ?? '').toString();
      final url = (f['url'] ?? '').toString();
      if (vcodec != 'none' || url.isEmpty || fId.startsWith('sb')) return false;
      final isLiveItag = _liveAudioItags.contains(_baseItag(fId));
      if (acodec == 'none' && !isLiveItag) return false;
      if (acodec == null && !isLiveItag && !isHlsFormat(f)) return false;
      return true;
    }

    final playable = formats.where(isPlayableAudio).toList();
    if (playable.isEmpty) return const [];

    final grouped = <String, List<Map<String, dynamic>>>{};
    for (final f in playable) {
      final lang = (f['language'] ?? '').toString().trim().toLowerCase();
      final isDesc = _isDescriptiveAudio(f);
      final key = '$lang${isDesc ? ':descriptive' : ''}';
      grouped.putIfAbsent(key, () => []).add(f);
    }

    int compareWithinGroup(Map<String, dynamic> a, Map<String, dynamic> b) {
      final idA = (a['format_id'] ?? '').toString();
      final idB = (b['format_id'] ?? '').toString();
      final baseA = _baseItag(idA);
      final baseB = _baseItag(idB);

      if (preferHls) {
        final liveIdxA = _liveAudioItags.indexOf(baseA);
        final liveIdxB = _liveAudioItags.indexOf(baseB);
        final liveRankA = liveIdxA == -1 ? _liveAudioItags.length : liveIdxA;
        final liveRankB = liveIdxB == -1 ? _liveAudioItags.length : liveIdxB;
        if (liveRankA != liveRankB) return liveRankA.compareTo(liveRankB);
        final hlsA = isHlsFormat(a) ? 0 : 1;
        final hlsB = isHlsFormat(b) ? 0 : 1;
        if (hlsA != hlsB) return hlsA.compareTo(hlsB);
      } else {
        final hlsA = isHlsFormat(a) ? 1 : 0;
        final hlsB = isHlsFormat(b) ? 1 : 0;
        if (hlsA != hlsB) return hlsA.compareTo(hlsB);
      }

      final origA = _isExplicitOriginalAudio(a) ? 0 : 1;
      final origB = _isExplicitOriginalAudio(b) ? 0 : 1;
      if (origA != origB) return origA.compareTo(origB);

      final idxA = _vodAudioItags.indexOf(baseA);
      final idxB = _vodAudioItags.indexOf(baseB);
      final rankA = idxA == -1 ? _vodAudioItags.length : idxA;
      final rankB = idxB == -1 ? _vodAudioItags.length : idxB;
      if (rankA != rankB) return rankA.compareTo(rankB);

      final prefA = (a['language_preference'] as num?)?.toInt() ?? 0;
      final prefB = (b['language_preference'] as num?)?.toInt() ?? 0;
      if (prefA != prefB) return prefB.compareTo(prefA);

      final defA = _isDefaultAudioNote(a) ? 0 : 1;
      final defB = _isDefaultAudioNote(b) ? 0 : 1;
      if (defA != defB) return defA.compareTo(defB);

      final abrA = (a['abr'] as num?)?.toDouble() ?? 0.0;
      final abrB = (b['abr'] as num?)?.toDouble() ?? 0.0;
      return abrB.compareTo(abrA);
    }

    final winners = <({Map<String, dynamic> format, bool isDescriptive})>[];
    for (final group in grouped.values) {
      var candidates = group.where((f) {
        final fId = (f['format_id'] ?? '').toString();
        return !fId.contains('-drc');
      }).toList();
      if (candidates.isEmpty) {
        candidates = List<Map<String, dynamic>>.from(group);
      }
      candidates.sort(compareWithinGroup);
      final winner = candidates.first;
      winners.add((format: winner, isDescriptive: _isDescriptiveAudio(winner)));
    }

    final hasExplicitOriginal = winners.any(
      (w) => !w.isDescriptive && _isExplicitOriginalAudio(w.format),
    );

    final tracks = <({AudioTrackOption track, bool isDescriptive, int langPref, bool isDefault})>[];
    for (final w in winners) {
      final f = w.format;
      final audioId = (f['format_id'] ?? '').toString();
      final language = (f['language'] ?? '').toString().trim();
      final label = _cleanAudioLabel(f, isDescriptive: w.isDescriptive);
      final isOriginal = !w.isDescriptive &&
          (hasExplicitOriginal
              ? _isExplicitOriginalAudio(f)
              : (manifestLanguage.isNotEmpty && _languageMatches(language, manifestLanguage)));
      final url = isHlsFormat(f)
          ? '$baseUrl/hls/$videoId/${Uri.encodeComponent(audioId)}.m3u8'
          : '$baseUrl/stream/$videoId?itag=${Uri.encodeComponent(audioId)}';
      final langPref = (f['language_preference'] as num?)?.toInt() ?? 0;
      tracks.add((
        track: AudioTrackOption(
          formatId: audioId,
          language: language,
          label: label,
          url: url,
          isOriginal: isOriginal,
        ),
        isDescriptive: w.isDescriptive,
        langPref: langPref,
        isDefault: _isDefaultAudioNote(f),
      ));
    }

    tracks.sort((a, b) {
      if (a.track.isOriginal != b.track.isOriginal) {
        return a.track.isOriginal ? -1 : 1;
      }
      if (a.isDescriptive != b.isDescriptive) {
        return a.isDescriptive ? 1 : -1;
      }
      if (a.langPref != b.langPref) {
        return b.langPref.compareTo(a.langPref);
      }
      if (a.isDefault != b.isDefault) {
        return a.isDefault ? -1 : 1;
      }
      return a.track.label.toLowerCase().compareTo(b.track.label.toLowerCase());
    });

    return tracks.map((t) => t.track).toList();
  }
}
