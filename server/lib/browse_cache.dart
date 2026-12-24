/// Timestamped cache entry with expiration metadata.
class CachedEntry<T> {
  final T value;
  final DateTime expiresAt;
  final DateTime createdAt;

  CachedEntry._(this.value, this.createdAt, this.expiresAt);

  factory CachedEntry(T value, Duration ttl) {
    final now = DateTime.now();
    return CachedEntry._(value, now, now.add(ttl));
  }

  bool get isExpired => DateTime.now().isAfter(expiresAt);
}

/// TTL cache with in-flight request coalescing and epoch-based invalidation
/// so stale requests that finish after a refresh or mutation do not overwrite
/// newer entries.
class EpochTtlCache<K, V> {
  final Duration defaultTtl;
  final int maxEntries;

  final Map<K, CachedEntry<V>> _entries = {};
  final Map<K, Future<V>> _inFlight = {};
  final Map<K, int> _epochs = {};
  int _globalEpoch = 0;

  EpochTtlCache({
    required this.defaultTtl,
    this.maxEntries = 32,
  });

  Iterable<MapEntry<K, CachedEntry<V>>> get entries => _entries.entries;
  Iterable<CachedEntry<V>> get values => _entries.values;

  CachedEntry<V>? getFresh(K key) {
    final entry = _entries[key];
    if (entry != null && !entry.isExpired) return entry;
    return null;
  }

  void putEntry(K key, CachedEntry<V> entry) {
    _entries[key] = entry;
  }

  void remove(K key) {
    _entries.remove(key);
  }

  void clearInFlight() {
    _inFlight.clear();
  }

  void bumpEpoch([K? key]) {
    if (key == null) {
      _globalEpoch++;
    } else {
      _epochs[key] = (_epochs[key] ?? 0) + 1;
    }
  }

  void invalidateKey(K key) {
    _entries.remove(key);
    _inFlight.remove(key);
    _epochs[key] = (_epochs[key] ?? 0) + 1;
  }

  void invalidateAll({bool bumpKeyEpochs = true, bool clearPending = true}) {
    _globalEpoch++;
    if (bumpKeyEpochs) {
      final keys = <K>{..._entries.keys, ..._inFlight.keys};
      for (final key in keys) {
        _epochs[key] = (_epochs[key] ?? 0) + 1;
      }
    }
    _entries.clear();
    if (clearPending) {
      _inFlight.clear();
    }
  }

  /// Returns a fresh cached entry or coalesces onto an in-flight fetch.
  ///
  /// When [forceRefresh] is true, the existing entry and in-flight future for
  /// [key] are dropped and the key's epoch is incremented before fetching.
  Future<({CachedEntry<V> entry, bool cached})> getOrFetch({
    required K key,
    required bool forceRefresh,
    required Future<V> Function() fetch,
    Duration? ttl,
    bool Function(V value)? shouldCache,
    int Function()? externalEpoch,
  }) async {
    if (forceRefresh) {
      invalidateKey(key);
    } else {
      final existing = getFresh(key);
      if (existing != null) {
        return (entry: existing, cached: true);
      }
    }

    var isCreator = false;
    late final Future<V> future;
    future = _inFlight.putIfAbsent(key, () {
      isCreator = true;
      return fetch().whenComplete(() {
        if (identical(_inFlight[key], future)) {
          _inFlight.remove(key);
        }
      });
    });
    final expectedEpoch = _epochs[key] ?? 0;
    final expectedGlobalEpoch = _globalEpoch;
    final expectedExternalEpoch = externalEpoch?.call();

    final value = await future;
    final entry = CachedEntry(value, ttl ?? defaultTtl);
    final externalValid =
        externalEpoch == null || externalEpoch() == expectedExternalEpoch;
    final cacheable = shouldCache == null || shouldCache(value);
    if (cacheable &&
        isCreator &&
        (_epochs[key] ?? 0) == expectedEpoch &&
        _globalEpoch == expectedGlobalEpoch &&
        externalValid) {
      if (_entries.length >= maxEntries && !_entries.containsKey(key)) {
        _entries.removeWhere((_, v) => v.isExpired);
        if (_entries.length >= maxEntries) {
          final oldestKey = _entries.keys.first;
          _entries.remove(oldestKey);
          if (!_inFlight.containsKey(oldestKey)) {
            _epochs.remove(oldestKey);
          }
        }
      }
      _entries[key] = entry;
    }
    return (entry: entry, cached: false);
  }
}
