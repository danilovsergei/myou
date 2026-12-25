/// Timestamped cache entry with expiration metadata.
class CachedEntry<T> {
  final T value;
  final DateTime expiresAt;
  final DateTime createdAt;

  CachedEntry._(this.value, this.createdAt, this.expiresAt);

  factory CachedEntry(T value, Duration ttl, {DateTime? now}) {
    final ts = now ?? DateTime.now();
    return CachedEntry._(value, ts, ts.add(ttl));
  }

  CachedEntry.withBounds(
    this.value, {
    required this.createdAt,
    required this.expiresAt,
  });

  bool isExpiredAt(DateTime now) => !now.isBefore(expiresAt);
}

/// Bounded FIFO-on-write TTL map that purges expired entries before evicting the
/// oldest inserted entry when capacity is reached.
class BoundedTtlMap<K, V> {
  final int maxEntries;
  final DateTime Function()? _clock;
  final Map<K, CachedEntry<V>> _entries = {};

  BoundedTtlMap({required this.maxEntries, DateTime Function()? clock}) : _clock = clock {
    if (maxEntries <= 0) {
      throw ArgumentError.value(maxEntries, 'maxEntries', 'must be positive');
    }
  }

  DateTime _now() => _clock?.call() ?? DateTime.now();

  int get length => _entries.length;
  Iterable<K> get keys => _entries.keys;
  Iterable<CachedEntry<V>> get values => _entries.values;
  Iterable<MapEntry<K, CachedEntry<V>>> get entries => _entries.entries;

  bool containsKey(K key) => _entries.containsKey(key);
  CachedEntry<V>? operator [](K key) => _entries[key];

  CachedEntry<V>? getFresh(K key) {
    final entry = _entries[key];
    if (entry != null && !entry.isExpiredAt(_now())) return entry;
    return null;
  }

  void put(K key, V value, Duration ttl, {void Function(K evictedKey)? onEvict}) {
    final now = _now();
    putEntry(key, CachedEntry(value, ttl, now: now), onEvict: onEvict, now: now);
  }

  void putEntry(
    K key,
    CachedEntry<V> entry, {
    void Function(K evictedKey)? onEvict,
    DateTime? now,
  }) {
    final ts = now ?? _now();
    if (_entries.length >= maxEntries && !_entries.containsKey(key)) {
      final expired = <K>[];
      for (final item in _entries.entries) {
        if (item.value.isExpiredAt(ts)) expired.add(item.key);
      }
      for (final expiredKey in expired) {
        _entries.remove(expiredKey);
        onEvict?.call(expiredKey);
      }
      while (_entries.length >= maxEntries) {
        final oldestKey = _entries.keys.first;
        _entries.remove(oldestKey);
        onEvict?.call(oldestKey);
      }
    }
    _entries.remove(key);
    _entries[key] = entry;
  }

  CachedEntry<V>? remove(K key) => _entries.remove(key);

  void removeWhere(bool Function(K key, CachedEntry<V> entry) test) {
    _entries.removeWhere(test);
  }

  void clear() {
    _entries.clear();
  }
}

/// TTL cache with in-flight request coalescing and epoch-based invalidation
/// so stale requests that finish after a refresh or mutation do not overwrite
/// newer entries.
class EpochTtlCache<K, V> {
  final Duration defaultTtl;
  final int maxEntries;
  final DateTime Function()? _clock;

  final BoundedTtlMap<K, V> _entries;
  final Map<K, Future<V>> _inFlight = {};
  final Map<K, int> _activeFetches = {};
  final Map<K, int> _epochs = {};
  int _globalEpoch = 0;

  EpochTtlCache({
    required this.defaultTtl,
    this.maxEntries = 32,
    DateTime Function()? clock,
  })  : _clock = clock,
        _entries = BoundedTtlMap<K, V>(maxEntries: maxEntries, clock: clock);

  int get epochCount => _epochs.length;
  Iterable<MapEntry<K, CachedEntry<V>>> get entries => _entries.entries;
  Iterable<CachedEntry<V>> get values => _entries.values;

  CachedEntry<V>? getFresh(K key) => _entries.getFresh(key);
  bool hasInFlight(K key) => _inFlight.containsKey(key);

  void _pruneEpochIfIdle(K key) {
    if ((_activeFetches[key] ?? 0) == 0 &&
        !_inFlight.containsKey(key) &&
        !_entries.containsKey(key)) {
      _epochs.remove(key);
    }
  }

  void _pruneEvictedEpoch(K evictedKey) {
    if ((_activeFetches[evictedKey] ?? 0) == 0 && !_inFlight.containsKey(evictedKey)) {
      _epochs.remove(evictedKey);
    }
  }

  void _bumpPendingEpoch(K key) {
    if ((_activeFetches[key] ?? 0) > 0 || _inFlight.containsKey(key)) {
      _epochs[key] = (_epochs[key] ?? 0) + 1;
      _inFlight.remove(key);
    }
  }

  void putEntry(K key, CachedEntry<V> entry) {
    _bumpPendingEpoch(key);
    _entries.putEntry(key, entry, onEvict: _pruneEvictedEpoch);
  }

  void remove(K key) {
    _bumpPendingEpoch(key);
    _entries.remove(key);
    _pruneEpochIfIdle(key);
  }

  void clearInFlight() {
    _globalEpoch++;
    _inFlight.clear();
  }

  void invalidateKey(K key) {
    _entries.remove(key);
    _inFlight.remove(key);
    if ((_activeFetches[key] ?? 0) > 0) {
      _epochs[key] = (_epochs[key] ?? 0) + 1;
    } else {
      _epochs.remove(key);
    }
  }

  void invalidateWhere(bool Function(K key) test) {
    final matching = <K>{
      ..._entries.keys.where(test),
      ..._inFlight.keys.where(test),
      ..._activeFetches.keys.where(test),
    };
    for (final key in matching) {
      invalidateKey(key);
    }
  }

  void invalidateAll() {
    _globalEpoch++;
    _entries.clear();
    _inFlight.clear();
    // _globalEpoch already invalidates every prior in-flight request, so per-key epochs are redundant.
    _epochs.clear();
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
    Duration Function(V value)? ttlForValue,
    bool Function(V value)? shouldCache,
    void Function(CachedEntry<V> entry)? onStored,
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

    _activeFetches[key] = (_activeFetches[key] ?? 0) + 1;
    try {
      final value = await future;
      final entry = CachedEntry(
        value,
        ttlForValue?.call(value) ?? ttl ?? defaultTtl,
        now: _clock?.call(),
      );
      final cacheable = shouldCache == null || shouldCache(value);
      if (cacheable &&
          isCreator &&
          (_epochs[key] ?? 0) == expectedEpoch &&
          _globalEpoch == expectedGlobalEpoch) {
        _entries.putEntry(key, entry, onEvict: _pruneEvictedEpoch);
        onStored?.call(entry);
      }
      return (entry: entry, cached: false);
    } finally {
      final remaining = (_activeFetches[key] ?? 1) - 1;
      if (remaining <= 0) {
        _activeFetches.remove(key);
        _pruneEpochIfIdle(key);
      } else {
        _activeFetches[key] = remaining;
      }
    }
  }
}
