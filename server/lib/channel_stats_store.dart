import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

class _ChannelRecord {
  String channelId;
  String name;
  String avatarUrl;
  bool isSubscribed;
  int watchCount;
  DateTime? lastWatchedAt;
  int subscribedOrder;
  int passiveOrder;

  _ChannelRecord({
    this.channelId = '',
    required this.name,
    this.avatarUrl = '',
  })  : isSubscribed = false,
        watchCount = 0,
        lastWatchedAt = null,
        subscribedOrder = ChannelStatsStore._unsetOrder,
        passiveOrder = 0;

  ChannelSummary toSummary() => ChannelSummary(
        channelId: channelId,
        name: name,
        avatarUrl: avatarUrl,
        isSubscribed: isSubscribed,
        watchCount: watchCount,
        lastWatchedAt: lastWatchedAt,
      );

  Map<String, dynamic> toJson() => {
        'channelId': channelId,
        'name': name,
        'avatarUrl': avatarUrl,
        'isSubscribed': isSubscribed,
        'watchCount': watchCount,
        'lastWatchedAt': lastWatchedAt?.toUtc().toIso8601String(),
        'subscribedOrder': subscribedOrder == ChannelStatsStore._unsetOrder ? null : subscribedOrder,
        'passiveOrder': passiveOrder,
      };
}

/// Persistent store aggregating per-channel watch counts, subscription state,
/// and avatar metadata across server restarts and periodic YouTube history scans.
class ChannelStatsStore {
  static const int maxSeenVideoIds = 3000;
  static const int maxPassiveChannels = 200;
  static const int schemaVersion = 1;
  static const int _unsetOrder = 1 << 30;
  static final RegExp _whitespaceRegex = RegExp(r'\s+');

  final String? storagePath;
  final void Function(String) _logger;

  bool historyBackfillCompleted = false;
  DateTime? updatedAt;

  final List<_ChannelRecord> _records = [];
  final Map<String, _ChannelRecord> _byChannelId = {};
  final Map<String, _ChannelRecord> _byLowerName = {};
  final LinkedHashSet<String> _seenVideoIds = LinkedHashSet<String>();
  int _passiveOrderCounter = 0;

  ChannelStatsStore({
    this.storagePath,
    void Function(String)? logger,
  }) : _logger = logger ?? print;

  /// Resolves the default XDG persistence path for server channel statistics.
  static String? defaultStoragePath({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final xdg = env['XDG_DATA_HOME']?.trim() ?? '';
    if (xdg.isNotEmpty) {
      return '$xdg/myou/channel_stats.json';
    }
    final home = env['HOME']?.trim() ?? '';
    if (home.isNotEmpty) {
      return '$home/.local/share/myou/channel_stats.json';
    }
    return null;
  }

  bool get isEmpty => _records.isEmpty;
  int get length => _records.length;

  /// Loads persisted channel stats from disk, starting empty if missing or corrupt.
  void load() {
    final path = storagePath;
    if (path == null || path.isEmpty) return;

    final file = File(path);
    if (!file.existsSync()) return;

    try {
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map<String, dynamic>) {
        _logger('[VOICE_CTX] Ignoring invalid channel stats root in $path');
        return;
      }

      _records.clear();
      _byChannelId.clear();
      _byLowerName.clear();
      _seenVideoIds.clear();
      _passiveOrderCounter = 0;

      historyBackfillCompleted = decoded['historyBackfillCompleted'] == true;
      final updatedRaw = decoded['updatedAt'];
      updatedAt = updatedRaw is String ? DateTime.tryParse(updatedRaw) : null;

      final seenRaw = decoded['seenVideoIds'];
      if (seenRaw is List) {
        for (final id in seenRaw) {
          if (id is String && id.isNotEmpty) {
            _addSeenVideoId(id);
          }
        }
      }

      final channelsRaw = decoded['channels'];
      if (channelsRaw is List) {
        for (final entry in channelsRaw) {
          if (entry is! Map) continue;
          final rawName = (entry['name'] ?? '').toString();
          final name = _sanitizeName(rawName);
          if (name == null) continue;
          final channelId = (entry['channelId'] ?? '').toString().trim();
          final avatarUrl = (entry['avatarUrl'] ?? '').toString().trim();
          final isSubscribed = entry['isSubscribed'] == true;
          final watchCount = (entry['watchCount'] as num?)?.toInt() ?? 0;
          final lastRaw = entry['lastWatchedAt'];
          final lastWatchedAt = lastRaw is String ? DateTime.tryParse(lastRaw) : null;
          final subOrder = (entry['subscribedOrder'] as num?)?.toInt() ?? _unsetOrder;
          final passiveOrder = (entry['passiveOrder'] as num?)?.toInt() ?? 0;
          if (passiveOrder > _passiveOrderCounter) {
            _passiveOrderCounter = passiveOrder;
          }

          final record = _upsertRecord(
            channelId: channelId,
            name: name,
            avatarUrl: avatarUrl,
          );
          record.isSubscribed = record.isSubscribed || isSubscribed;
          if (watchCount > record.watchCount) {
            record.watchCount = watchCount;
          }
          if (lastWatchedAt != null &&
              (record.lastWatchedAt == null || lastWatchedAt.isAfter(record.lastWatchedAt!))) {
            record.lastWatchedAt = lastWatchedAt;
          }
          if (subOrder < record.subscribedOrder) {
            record.subscribedOrder = subOrder;
          }
          if (passiveOrder > record.passiveOrder) {
            record.passiveOrder = passiveOrder;
          }
        }
      }
      _evictPassiveOverflow();
    } catch (e) {
      _records.clear();
      _byChannelId.clear();
      _byLowerName.clear();
      _seenVideoIds.clear();
      _passiveOrderCounter = 0;
      historyBackfillCompleted = false;
      updatedAt = null;
      _logger('[VOICE_CTX] Failed to load channel stats from $path ($e); starting fresh');
    }
  }

  /// Atomically persists current channel statistics to disk via temp file + rename.
  void save() {
    final path = storagePath;
    if (path == null || path.isEmpty) return;

    final tmpFile = File('$path.tmp');
    try {
      final file = File(path);
      file.parent.createSync(recursive: true);
      final payload = jsonEncode({
        'version': schemaVersion,
        'historyBackfillCompleted': historyBackfillCompleted,
        'updatedAt': updatedAt?.toUtc().toIso8601String(),
        'seenVideoIds': _seenVideoIds.toList(),
        'channels': _records.map((r) => r.toJson()).toList(),
      });
      tmpFile.writeAsStringSync(payload, encoding: utf8, flush: true);
      tmpFile.renameSync(path);
    } catch (e) {
      try {
        if (tmpFile.existsSync()) tmpFile.deleteSync();
      } catch (_) {}
      _logger('[VOICE_CTX] Failed to save channel stats to $path ($e)');
    }
  }

  /// Updates subscription flags and metadata from a fresh `FEchannels` scan.
  /// No-op on empty input so transient fetch failures never clear subscriptions.
  void recordSubscribedChannels(List<ChannelSummary> channels, {DateTime? now}) {
    if (channels.isEmpty) return;

    final seenSubscribed = <_ChannelRecord>{};
    for (var i = 0; i < channels.length; i++) {
      final ch = channels[i];
      final name = _sanitizeName(ch.name);
      if (name == null) continue;
      final record = _upsertRecord(
        channelId: ch.channelId.trim(),
        name: name,
        avatarUrl: ch.avatarUrl.trim(),
      );
      record.isSubscribed = true;
      record.subscribedOrder = i;
      seenSubscribed.add(record);
    }

    if (seenSubscribed.isEmpty) return;
    for (final record in _records) {
      if (!seenSubscribed.contains(record)) {
        record.isSubscribed = false;
        record.subscribedOrder = _unsetOrder;
      }
    }
    updatedAt = now ?? DateTime.now().toUtc();
  }

  /// Records videos from `FEhistory` (newest-first), incrementing each channel's
  /// `watchCount` only once per distinct `video.id`.
  void recordWatchHistory(
    List<RecommendedVideo> videos, {
    bool markBackfillCompleted = false,
    DateTime? now,
  }) {
    if (videos.isEmpty) return;
    final baseTime = now ?? DateTime.now().toUtc();
    var recordedAny = false;

    // Process oldest-to-newest so LinkedHashSet insertion order keeps the newest
    // video IDs at the tail when evicting oldest entries at maxSeenVideoIds.
    for (var i = videos.length - 1; i >= 0; i--) {
      final v = videos[i];
      final name = _sanitizeName(v.channel);
      if (name == null) continue;
      recordedAny = true;
      final record = _upsertRecord(
        channelId: v.channelId.trim(),
        name: name,
        avatarUrl: '',
      );

      final videoId = v.id.trim();
      if (videoId.isEmpty) continue;
      if (_seenVideoIds.contains(videoId)) {
        // Refresh LRU position so re-watched videos stay at the tail.
        _seenVideoIds.remove(videoId);
        _seenVideoIds.add(videoId);
        continue;
      }
      _addSeenVideoId(videoId);
      record.watchCount++;
      final watchedAt = baseTime.subtract(Duration(milliseconds: i));
      if (record.lastWatchedAt == null || watchedAt.isAfter(record.lastWatchedAt!)) {
        record.lastWatchedAt = watchedAt;
      }
    }

    if (!recordedAny) return;
    if (markBackfillCompleted) {
      historyBackfillCompleted = true;
    }
    updatedAt = baseTime;
  }

  /// Folds passively browsed channels (Home / channel pages) into metadata & LRU order.
  void recordPassiveChannels(
    Iterable<({String channelId, String name, String avatarUrl})> channels,
  ) {
    for (final ch in channels) {
      final name = _sanitizeName(ch.name);
      if (name == null) continue;
      final record = _upsertRecord(
        channelId: ch.channelId.trim(),
        name: name,
        avatarUrl: ch.avatarUrl.trim(),
      );
      record.passiveOrder = ++_passiveOrderCounter;
    }
    _evictPassiveOverflow();
  }

  /// Returns channels ordered for both `GET /api/channels` and Gemini voice search:
  /// watchCount desc -> lastWatchedAt desc -> isSubscribed -> subscribedOrder asc /
  /// passiveOrder desc -> lowercase name asc.
  List<ChannelSummary> orderedChannels({int? limit}) {
    final sorted = List<_ChannelRecord>.from(_records)..sort(_compareRecords);
    final sliced = (limit != null && limit < sorted.length)
        ? sorted.sublist(0, limit < 0 ? 0 : limit)
        : sorted;
    return List.unmodifiable(sliced.map((r) => r.toSummary()));
  }

  static int _compareRecords(_ChannelRecord a, _ChannelRecord b) {
    final countCmp = b.watchCount.compareTo(a.watchCount);
    if (countCmp != 0) return countCmp;

    final aLast = a.lastWatchedAt;
    final bLast = b.lastWatchedAt;
    if (aLast != null && bLast != null) {
      final dateCmp = bLast.compareTo(aLast);
      if (dateCmp != 0) return dateCmp;
    } else if (aLast != null) {
      return -1;
    } else if (bLast != null) {
      return 1;
    }

    if (a.isSubscribed != b.isSubscribed) {
      return a.isSubscribed ? -1 : 1;
    }

    if (a.isSubscribed && b.isSubscribed) {
      final subCmp = a.subscribedOrder.compareTo(b.subscribedOrder);
      if (subCmp != 0) return subCmp;
    } else if (!a.isSubscribed && a.watchCount == 0 && b.watchCount == 0) {
      final passiveCmp = b.passiveOrder.compareTo(a.passiveOrder);
      if (passiveCmp != 0) return passiveCmp;
    }

    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  }

  void _addSeenVideoId(String videoId) {
    _seenVideoIds.remove(videoId);
    _seenVideoIds.add(videoId);
    if (_seenVideoIds.length > maxSeenVideoIds) {
      _seenVideoIds.remove(_seenVideoIds.first);
    }
  }

  String? _sanitizeName(String raw) {
    final normalized = raw.replaceAll(_whitespaceRegex, ' ').trim();
    return normalized.isEmpty ? null : normalized;
  }

  _ChannelRecord _upsertRecord({
    required String channelId,
    required String name,
    required String avatarUrl,
  }) {
    final lowerName = name.toLowerCase();
    final byId = channelId.isNotEmpty ? _byChannelId[channelId] : null;
    final byName = _byLowerName[lowerName];

    _ChannelRecord record;
    if (byId != null) {
      record = byId;
      if (byName != null && !identical(byName, byId) && byName.channelId.isEmpty) {
        _mergeInto(target: byId, source: byName);
      }
      final oldLower = record.name.toLowerCase();
      if (oldLower != lowerName) {
        if (identical(_byLowerName[oldLower], record)) {
          _byLowerName.remove(oldLower);
        }
        _byLowerName[lowerName] = record;
      }
      record.name = name;
    } else if (byName != null && (channelId.isEmpty || byName.channelId.isEmpty)) {
      record = byName;
      if (channelId.isNotEmpty && record.channelId.isEmpty) {
        record.channelId = channelId;
        _byChannelId[channelId] = record;
      }
    } else {
      record = _ChannelRecord(
        channelId: channelId,
        name: name,
        avatarUrl: avatarUrl,
      );
      _records.add(record);
      if (channelId.isNotEmpty) {
        _byChannelId[channelId] = record;
      }
      _byLowerName[lowerName] = record;
    }

    if (avatarUrl.isNotEmpty) {
      record.avatarUrl = avatarUrl;
    }
    return record;
  }

  void _mergeInto({required _ChannelRecord target, required _ChannelRecord source}) {
    target.watchCount += source.watchCount;
    if (source.lastWatchedAt != null &&
        (target.lastWatchedAt == null || source.lastWatchedAt!.isAfter(target.lastWatchedAt!))) {
      target.lastWatchedAt = source.lastWatchedAt;
    }
    target.isSubscribed = target.isSubscribed || source.isSubscribed;
    if (source.subscribedOrder < target.subscribedOrder) {
      target.subscribedOrder = source.subscribedOrder;
    }
    if (source.passiveOrder > target.passiveOrder) {
      target.passiveOrder = source.passiveOrder;
    }
    if (target.avatarUrl.isEmpty && source.avatarUrl.isNotEmpty) {
      target.avatarUrl = source.avatarUrl;
    }
    _records.remove(source);
    final lower = source.name.toLowerCase();
    if (identical(_byLowerName[lower], source)) {
      _byLowerName[lower] = target;
    }
  }

  void _evictPassiveOverflow() {
    final passiveOnly = _records
        .where((r) => !r.isSubscribed && r.watchCount == 0)
        .toList()
      ..sort((a, b) => a.passiveOrder.compareTo(b.passiveOrder));
    final excess = passiveOnly.length - maxPassiveChannels;
    if (excess <= 0) return;

    for (var i = 0; i < excess; i++) {
      final victim = passiveOnly[i];
      _records.remove(victim);
      if (victim.channelId.isNotEmpty && identical(_byChannelId[victim.channelId], victim)) {
        _byChannelId.remove(victim.channelId);
      }
      final lower = victim.name.toLowerCase();
      if (identical(_byLowerName[lower], victim)) {
        _byLowerName.remove(lower);
      }
    }
  }
}
