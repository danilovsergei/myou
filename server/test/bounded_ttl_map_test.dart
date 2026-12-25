import 'dart:async';

import 'package:myou_server/browse_cache.dart';
import 'package:test/test.dart';

void main() {
  group('BoundedTtlMap', () {
    test('purges expired entries before evicting oldest and notifies onEvict', () {
      final evicted = <String>[];
      final map = BoundedTtlMap<String, int>(maxEntries: 2);
      map.put('expired', 1, const Duration(milliseconds: -1), onEvict: evicted.add);
      map.put('fresh1', 2, const Duration(minutes: 5), onEvict: evicted.add);
      map.put('fresh2', 3, const Duration(minutes: 5), onEvict: evicted.add);
      expect(evicted, ['expired']);
      expect(map.length, 2);

      map.put('fresh3', 4, const Duration(minutes: 5), onEvict: evicted.add);
      expect(evicted, ['expired', 'fresh1']);
      expect(map.containsKey('fresh1'), isFalse);
      expect(map.getFresh('fresh2')?.value, 3);
      expect(map.getFresh('fresh3')?.value, 4);
    });

    test('EpochTtlCache prunes _epochs after failed or uncacheable forceRefresh fetches', () async {
      final cache = EpochTtlCache<String, List<String>>(defaultTtl: const Duration(minutes: 2));
      await cache.getOrFetch(
        key: 'empty_key',
        forceRefresh: true,
        fetch: () async => const [],
        shouldCache: (v) => v.isNotEmpty,
      );
      await expectLater(
        () => cache.getOrFetch(
          key: 'err_key',
          forceRefresh: true,
          fetch: () async => throw StateError('boom'),
        ),
        throwsStateError,
      );
      expect(cache.epochCount, 0);
    });

    test('CachedEntry.withBounds preserves exact createdAt and expiresAt', () {
      final createdAt = DateTime.utc(2026, 12, 24, 12, 0, 0);
      final expiresAt = DateTime.utc(2026, 12, 24, 12, 15, 0);
      final entry = CachedEntry.withBounds(
        'https://example.com/stream',
        createdAt: createdAt,
        expiresAt: expiresAt,
      );
      expect(entry.value, 'https://example.com/stream');
      expect(entry.createdAt, createdAt);
      expect(entry.expiresAt, expiresAt);
      expect(entry.isExpiredAt(createdAt.add(const Duration(minutes: 14))), isFalse);
      expect(entry.isExpiredAt(expiresAt), isTrue);
    });

    test('EpochTtlCache coalesces concurrent fetches and isolates forceRefresh epoch', () async {
      final cache = EpochTtlCache<String, String>(defaultTtl: const Duration(minutes: 2));
      final slowFirst = Completer<String>();
      final firstStarted = Completer<void>();
      addTearDown(() {
        if (!slowFirst.isCompleted) slowFirst.complete('cleanup');
      });
      var calls = 0;

      Future<({CachedEntry<String> entry, bool cached})> fetch({bool refresh = false}) =>
          cache.getOrFetch(
            key: 'race:10',
            forceRefresh: refresh,
            fetch: () {
              calls++;
              if (calls == 1) {
                firstStarted.complete();
                return slowFirst.future;
              }
              return Future.value('fresh_2');
            },
          );

      final req1 = fetch();
      await firstStarted.future;
      final req2 = fetch();
      expect(calls, 1);

      final refreshed = await fetch(refresh: true);
      expect(refreshed.entry.value, 'fresh_2');
      expect(refreshed.cached, isFalse);
      expect(calls, 2);

      slowFirst.complete('stale_1');
      final r1 = await req1;
      final r2 = await req2;
      expect(r1.entry.value, 'stale_1');
      expect(r2.entry.value, 'stale_1');

      final cached = await fetch();
      expect(cached.cached, isTrue);
      expect(cached.entry.value, 'fresh_2');
    });

    test('EpochTtlCache putEntry/remove invalidate in-flight fetch and honor custom clock',
        () async {
      var now = DateTime.utc(2026, 12, 24, 12, 0, 0);
      final cache = EpochTtlCache<String, String>(
        defaultTtl: const Duration(minutes: 2),
        clock: () => now,
      );
      final gate = Completer<String>();
      final started = Completer<void>();
      addTearDown(() {
        if (!gate.isCompleted) gate.complete('cleanup');
      });

      final pending = cache.getOrFetch(
        key: 'k',
        forceRefresh: false,
        fetch: () {
          started.complete();
          return gate.future;
        },
      );
      await started.future;

      cache.putEntry('k', CachedEntry('manual', const Duration(minutes: 5), now: now));
      gate.complete('stale');
      await pending;
      expect(cache.getFresh('k')?.value, 'manual');

      now = now.add(const Duration(minutes: 6));
      expect(cache.getFresh('k'), isNull);

      final removeGate = Completer<String>();
      final removeStarted = Completer<void>();
      addTearDown(() {
        if (!removeGate.isCompleted) removeGate.complete('cleanup');
      });
      final pendingRemove = cache.getOrFetch(
        key: 'rm',
        forceRefresh: false,
        fetch: () {
          removeStarted.complete();
          return removeGate.future;
        },
      );
      await removeStarted.future;
      cache.remove('rm');
      removeGate.complete('stale_after_remove');
      await pendingRemove;
      expect(cache.getFresh('rm'), isNull);
    });

    test('EpochTtlCache invalidateAll clears in-flight coalescing', () async {
      final cache = EpochTtlCache<String, String>(defaultTtl: const Duration(minutes: 2));
      final gate1 = Completer<String>();
      final started1 = Completer<void>();
      addTearDown(() {
        if (!gate1.isCompleted) gate1.complete('cleanup');
      });
      var calls = 0;

      final first = cache.getOrFetch(
        key: 'shared',
        forceRefresh: false,
        fetch: () {
          calls++;
          if (calls == 1) {
            started1.complete();
            return gate1.future;
          }
          return Future.value('after_invalidate');
        },
      );
      await started1.future;
      cache.invalidateAll();

      final second = await cache.getOrFetch(
        key: 'shared',
        forceRefresh: false,
        fetch: () async {
          calls++;
          return 'after_invalidate';
        },
      );
      expect(calls, 2);
      expect(second.entry.value, 'after_invalidate');

      gate1.complete('before_invalidate');
      await first;
      expect(cache.getFresh('shared')?.value, 'after_invalidate');
    });

    test('EpochTtlCache prunes oldest entries when maxEntries is exceeded', () async {
      final cache = EpochTtlCache<String, String>(
        defaultTtl: const Duration(minutes: 5),
        maxEntries: 2,
      );
      await cache.getOrFetch(key: 'k1', forceRefresh: false, fetch: () async => 'v1');
      await cache.getOrFetch(key: 'k2', forceRefresh: false, fetch: () async => 'v2');
      await cache.getOrFetch(key: 'k3', forceRefresh: false, fetch: () async => 'v3');
      expect(cache.getFresh('k1'), isNull);
      expect(cache.getFresh('k2')?.value, 'v2');
      expect(cache.getFresh('k3')?.value, 'v3');
    });
  });
}
