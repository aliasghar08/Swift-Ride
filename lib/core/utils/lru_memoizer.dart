import 'dart:collection';

/// Bounded O(1) LRU cache with optional time-to-live (TTL) expiration.
///
/// Backed by Dart's [LinkedHashMap] (which preserves insertion order), moving
/// accessed entries to the most-recently-used tail in O(1) time.
class LruMemoizer<K, V> {
  final int maxEntries;
  final Duration? ttl;
  final LinkedHashMap<K, _MemoEntry<V>> _cache = LinkedHashMap<K, _MemoEntry<V>>();

  int _hits = 0;
  int _misses = 0;

  LruMemoizer({
    this.maxEntries = 128,
    this.ttl,
  }) : assert(maxEntries > 0, 'maxEntries must be positive');

  int get hits => _hits;
  int get misses => _misses;
  int get length => _cache.length;
  double get hitRate {
    final total = _hits + _misses;
    return total == 0 ? 0.0 : _hits / total;
  }

  /// Returns a cached value for [key] if present and unexpired, otherwise
  /// computes it with [compute], stores it, and evicts the LRU entry if full.
  V getOrCompute(K key, V Function() compute) {
    final now = DateTime.now();
    final existing = _cache.remove(key);
    if (existing != null) {
      if (ttl == null || now.difference(existing.insertedAt) < ttl!) {
        _hits++;
        // Re-insert at tail (most-recently-used)
        _cache[key] = existing;
        return existing.value;
      }
    }

    _misses++;
    final value = compute();
    if (_cache.length >= maxEntries) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = _MemoEntry<V>(value: value, insertedAt: now);
    return value;
  }

  void invalidate([K? key]) {
    if (key != null) {
      _cache.remove(key);
    } else {
      _cache.clear();
    }
  }

  void resetStats() {
    _hits = 0;
    _misses = 0;
  }
}

class _MemoEntry<V> {
  final V value;
  final DateTime insertedAt;

  const _MemoEntry({
    required this.value,
    required this.insertedAt,
  });
}
