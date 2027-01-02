import 'package:flutter/foundation.dart';

/// The generated Drift row JSON keys that sync bookkeeping owns.
const Set<String> _syncKeys = {'syncClock', 'syncHlc', 'syncSeq'};

/// True when two Drift row JSON maps have the same data fields, ignoring
/// `sync_clock`, `sync_hlc` and `sync_seq`.
///
/// Every synced table's update listener runs when a duplicate or losing op
/// bumps only `sync_seq` (SPEC §8.4); comparing the data first keeps that
/// bookkeeping from rebuilding watchers (SPEC §12.4).
bool sameSyncedRowJson(Map<String, dynamic> a, Map<String, dynamic> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    if (_syncKeys.contains(e.key)) continue;
    if (!b.containsKey(e.key) || b[e.key] != e.value) return false;
  }
  return true;
}

/// Value equality of two optional synced rows, ignoring sync bookkeeping.
bool sameSyncedRow<T>(T? a, T? b, Map<String, dynamic> Function(T row) toJson) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return sameSyncedRowJson(toJson(a), toJson(b));
}

/// Value equality of two synced-row lists, ignoring sync bookkeeping.
bool sameSyncedRows<T>(List<T> a, List<T> b, Map<String, dynamic> Function(T row) toJson) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (!sameSyncedRow(a[i], b[i], toJson)) return false;
  }
  return true;
}

/// Value equality of two maps whose values are lists of values.
bool sameListMap<K, V>(Map<K, List<V>> a, Map<K, List<V>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    final other = b[e.key];
    if (other == null || !listEquals(e.value, other)) return false;
  }
  return true;
}

/// Value equality of two maps whose values are maps of values.
bool sameNestedMap<K, K2, V>(Map<K, Map<K2, V>> a, Map<K, Map<K2, V>> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    final other = b[e.key];
    if (other == null || !mapEquals(e.value, other)) return false;
  }
  return true;
}
