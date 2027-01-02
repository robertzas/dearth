import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/drift.dart';

import '../sync/hlc.dart';
import '../sync/merge.dart';
import '../sync/op.dart';
import '../sync/sync_specs.dart';
import 'database.dart';

class _TableMeta {
  _TableMeta(this.info)
      : types = {for (final c in info.$columns) c.name: c.type},
        defaults = {
          for (final c in info.$columns)
            if (!kSyncSystemColumns.contains(c.name)) c.name: switch (c.defaultValue) { final Constant<Object> d => d.value, _ => null },
        };
  final TableInfo<Table, Object?> info;
  final Map<String, Object> types;

  /// Data column → its schema default (synced columns are all nullable or
  /// constant-defaulted, SPEC §8.3).
  final Map<String, Object?> defaults;
}

/// Thrown for ops that reference unknown tables (programming or version error).
class UnknownTableException implements Exception {
  UnknownTableException(this.table);
  final String table;
  @override
  String toString() => 'UnknownTableException: $table';
}

/// Applies replicated ops to any synced table with field-level LWW merge
/// (SPEC §8.4). Used identically by devices and the Hub.
///
/// The statements are portable (`INSERT … ON CONFLICT … DO UPDATE`) apart
/// from their placeholders, which are SQLite's `?` and all come from
/// [_placeholders]: the Postgres port (`$1, $2…`) changes that one function.
class SyncStore {
  SyncStore(this.db) {
    for (final t in db.allTables) {
      if (kSyncTables.containsKey(t.actualTableName)) {
        _tables[t.actualTableName] = _TableMeta(t);
      }
    }
  }

  final DearthDb db;
  final Map<String, _TableMeta> _tables = {};

  Iterable<String> get syncedTables => _tables.keys;
  bool isSynced(String table) => _tables.containsKey(table);
  Set<String> columnsOf(String table) => (_tables[table] ?? (throw UnknownTableException(table))).types.keys.toSet();
  TableInfo<Table, Object?> tableInfo(String table) =>
      (_tables[table] ?? (throw UnknownTableException(table))).info;

  /// Writable (non-system) columns of [table].
  bool isDataColumn(String table, String column) {
    final meta = _tables[table];
    return meta != null && meta.types.containsKey(column) && !kSyncSystemColumns.contains(column);
  }

  /// The newest stamp on any row, or null in an empty database.
  Future<Hlc?> newestStamp() async {
    final row = await db.customSelect(
      'SELECT MAX("h") AS "h" FROM (${[for (final t in _tables.keys) 'SELECT MAX("sync_hlc") AS "h" FROM "$t"'].join(' UNION ALL ')})',
    ).getSingle();
    return Hlc.tryParse(row.read<String?>('h'));
  }

  /// The clock for [node], going on from the newest stamp here (SPEC §8.4.1).
  Future<HlcClock> openClock(String node, {int Function()? wallClock}) async {
    final clock = HlcClock(node, wallClock: wallClock);
    final newest = await newestStamp();
    if (newest != null) clock.resume(newest);
    return clock;
  }

  /// Applies [ops] in one transaction. Returns how many changed a row.
  Future<int> applyOps(Iterable<Op> ops, {int Function(Op op)? seqOf}) => db.transaction(() async {
        var changed = 0;
        for (final op in ops) {
          if (await applyOp(op, seq: seqOf?.call(op) ?? 0)) changed++;
        }
        return changed;
      });

  /// Applies one op. Returns true when at least one field changed.
  /// Unknown columns are ignored (forward compatibility with newer clients).
  Future<bool> applyOp(Op op, {int seq = 0}) async {
    final meta = _tables[op.table];
    if (meta == null) throw UnknownTableException(op.table);
    final existing = await db.customSelect(
      'SELECT "sync_clock", "sync_hlc", "sync_seq" FROM "${op.table}" WHERE "id" = ?',
      variables: [Variable<String>(op.rowId)],
      readsFrom: {meta.info},
    ).getSingleOrNull();
    final existingSeq = existing?.read<int>('sync_seq') ?? 0;
    final plan = _planRow(
      meta,
      op,
      present: existing != null,
      clock: existing == null ? const {} : decodeClock(existing.read<String>('sync_clock')),
      rowHlc: existing == null ? '' : _canonicalHlc(existing.read<String>('sync_hlc')),
      existingSeq: existingSeq,
      seq: seq,
    );
    if (!plan.write) {
      if (plan.seqDirty) await _bumpSeq(meta, op.rowId, plan.seq, existingSeq);
      return false;
    }
    final columns = <String>['id', ...plan.changes.keys, 'sync_clock', 'sync_hlc', 'sync_seq'];
    final values = <Variable<Object>>[
      Variable<String>(op.rowId),
      for (final e in plan.changes.entries) _toVariable(meta.types[e.key], e.value),
      Variable<String>(encodeClock(plan.clock)),
      Variable<String>(plan.hlc),
      Variable<int>(plan.seq),
    ];
    final quoted = columns.map((c) => '"$c"').join(', ');
    final placeholders = _placeholders(columns.length);
    final updates = columns.skip(1).map((c) => '"$c" = excluded."$c"').join(', ');
    await db.customInsert(
      'INSERT INTO "${op.table}" ($quoted) VALUES ($placeholders) ON CONFLICT ("id") DO UPDATE SET $updates',
      variables: values,
      updates: {meta.info},
    );
    return true;
  }

  /// Shared row transition used by both single and bulk apply (ARCH-2):
  /// given the existing row meta and an op, plans the exact column changes,
  /// clocks, HLC and sequence.
  _RowPlan _planRow(
    _TableMeta meta,
    Op op, {
    required bool present,
    required Map<String, String> clock,
    required String rowHlc,
    required int existingSeq,
    required int seq,
  }) {
    bool known(String f) => meta.types.containsKey(f) && !kSyncSystemColumns.contains(f);
    final rowSeq = seq > existingSeq ? seq : existingSeq;
    if (op.kind == OpKind.insertOnly) {
      final won = _insertOnly(meta, op, present: present, clock: clock, rowHlc: rowHlc);
      if (won == null) return _RowPlan.bump(rowSeq, existingSeq);
      return _RowPlan.write(changes: won.changes, clock: won.clock, hlc: won.hlc, seq: rowSeq);
    }
    final fields = op.kind == OpKind.delete ? {...op.fields, 'deleted': true} : op.fields;
    final result = mergeFields(clock: clock, fields: fields, hlc: op.hlc, isKnown: known);
    if (!result.changed) {
      // An empty or unknown-only upsert on an absent row must not create a
      // default ghost row stamped by nothing (which would later win/lose
      // against real fields on other replicas).
      return present ? _RowPlan.bump(rowSeq, existingSeq) : _RowPlan.bump(rowSeq, rowSeq);
    }
    final nextHlc = _maxString(rowHlc, op.hlc);
    return _RowPlan.write(changes: result.changes, clock: result.clock, hlc: nextHlc, seq: rowSeq);
  }

  /// Raw row (SQL column → value) or null.
  Future<Map<String, Object?>?> readRow(String table, String id) async {
    final meta = _tables[table];
    if (meta == null) throw UnknownTableException(table);
    final row = await db.customSelect(
      'SELECT * FROM "$table" WHERE "id" = ?',
      variables: [Variable<String>(id)],
      readsFrom: {meta.info},
    ).getSingleOrNull();
    return row?.data;
  }

  /// All rows of [table] as raw maps (snapshots, exports).
  Future<List<Map<String, Object?>>> readAll(String table) async {
    final meta = _tables[table];
    if (meta == null) throw UnknownTableException(table);
    final rows = await db.customSelect('SELECT * FROM "$table"', readsFrom: {meta.info}).get();
    return [for (final r in rows) r.data];
  }

  /// Replaces every synced table with [snapshot] (device bootstrap, §8.4.6).
  /// Tables missing from the snapshot are cleared. Runs as one batch (a
  /// single round trip to the database worker on web and isolates).
  Future<void> replaceAll(Map<String, List<Map<String, Object?>>> snapshot) async {
    await db.batch((b) {
      for (final entry in _tables.entries) {
        b.customStatement('DELETE FROM "${entry.key}"');
        for (final row in snapshot[entry.key] ?? const <Map<String, Object?>>[]) {
          final cols = row.keys.where(entry.value.types.containsKey).toList();
          if (cols.isEmpty) continue;
          b.customStatement(
            'INSERT INTO "${entry.key}" (${cols.map((c) => '"$c"').join(', ')}) '
            'VALUES (${_placeholders(cols.length)})',
            [for (final c in cols) _toSql(entry.value.types[c], row[c])],
          );
        }
      }
    });
    // One notification for everything (cheaper than per-row updates).
    db.notifyUpdates({for (final m in _tables.values) TableUpdate.onTable(m.info)});
  }

  /// Applies [ops] in order with exactly the result of calling [applyOp] for
  /// each, but with one read per table and a single batched write. Every
  /// statement crosses to drift's worker on web (and to the database isolate
  /// on native), so bulk work — catch-up, bootstrap replays, seeding — must
  /// not pay two round trips per op (SPEC §12.7). Returns how many ops
  /// changed a row.
  Future<int> applyOpsBulk(List<Op> ops, {int Function(Op op)? seqOf}) async {
    if (ops.isEmpty) return 0;
    final idsByTable = <String, Set<String>>{};
    for (final op in ops) {
      if (!_tables.containsKey(op.table)) throw UnknownTableException(op.table);
      idsByTable.putIfAbsent(op.table, () => <String>{}).add(op.rowId);
    }
    var changed = 0;
    await db.transaction(() async {
      final rows = <String, _BulkRow>{};
      String key(String table, String id) => '$table\u0000$id';
      for (final e in idsByTable.entries) {
        final meta = _tables[e.key]!;
        final ids = e.value.toList();
        for (var i = 0; i < ids.length; i += 500) {
          final chunk = ids.sublist(i, math.min(i + 500, ids.length));
          final found = await db.customSelect(
            'SELECT "id", "sync_clock", "sync_hlc", "sync_seq" FROM "${e.key}" '
            'WHERE "id" IN (${_placeholders(chunk.length)})',
            variables: [for (final id in chunk) Variable<String>(id)],
            readsFrom: {meta.info},
          ).get();
          for (final r in found) {
            rows[key(e.key, r.read<String>('id'))] = _BulkRow.existing(
              decodeClock(r.read<String>('sync_clock')),
              _canonicalHlc(r.read<String>('sync_hlc')),
              r.read<int>('sync_seq'),
            );
          }
        }
      }

      for (final op in ops) {
        final meta = _tables[op.table]!;
        final row = rows.putIfAbsent(key(op.table, op.rowId), _BulkRow.absent);
        final seq = seqOf?.call(op) ?? 0;
        final plan = _planRow(meta, op, present: row.present, clock: row.clock, rowHlc: row.hlc, existingSeq: row.seq, seq: seq);
        if (!plan.write) {
          if (plan.seqDirty) row.bump(seq);
          continue;
        }
        row.values.addAll(plan.changes);
        row.clock = plan.clock;
        row.hlc = plan.hlc;
        row
          ..present = true
          ..write = true
          ..seq = math.max(row.seq, seq);
        changed++;
      }

      final touched = <String>{};
      await db.batch((b) {
        rows.forEach((k, row) {
          if (!row.write && !row.seqDirty) return;
          final sep = k.indexOf('\u0000');
          final table = k.substring(0, sep);
          final id = k.substring(sep + 1);
          final meta = _tables[table]!;
          touched.add(table);
          if (!row.write) {
            b.customStatement('UPDATE "$table" SET "sync_seq" = ? WHERE "id" = ?', [row.seq, id]);
            return;
          }
          final columns = ['id', ...row.values.keys, 'sync_clock', 'sync_hlc', 'sync_seq'];
          b.customStatement(
            'INSERT INTO "$table" (${columns.map((c) => '"$c"').join(', ')}) '
            'VALUES (${_placeholders(columns.length)}) '
            'ON CONFLICT ("id") DO UPDATE SET ${columns.skip(1).map((c) => '"$c" = excluded."$c"').join(', ')}',
            [
              id,
              for (final e in row.values.entries) _toSql(meta.types[e.key], e.value),
              encodeClock(row.clock),
              row.hlc,
              row.seq,
            ],
          );
        });
      });
      if (touched.isNotEmpty) db.notifyUpdates({for (final t in touched) TableUpdate.onTable(_tables[t]!.info)});
    });
    return changed;
  }

  /// Append-only rows (SPEC §8.4.4): the FIRST writer (lowest HLC) wins,
  /// which converges whatever the arrival order. Returns null when [op]
  /// loses. Shared by [applyOp] and [applyOpsBulk] so the two can't drift.
  ///
  /// A winner replaces the row wholesale: data columns its op doesn't carry
  /// go back to their defaults, or a replica that met the later insert first
  /// would keep its extra columns. The one thing kept is a tombstone, which
  /// came from a delete, not from the losing insert.
  ({Map<String, Object?> changes, Map<String, String> clock, String hlc})? _insertOnly(
    _TableMeta meta,
    Op op, {
    required bool present,
    required Map<String, String> clock,
    required String rowHlc,
  }) {
    bool known(String f) => meta.types.containsKey(f) && !kSyncSystemColumns.contains(f);
    // An append-only insert with no known data field would create a ghost row
    // whose sync_hlc is the op's stamp; a later real insert with a higher HLC
    // would then lose to it and the append-only row could never be created.
    if (!op.fields.keys.any(known)) return null;
    // Every non-tombstone clock entry carries the insert's HLC; a row only a
    // delete has reached has no insert yet.
    final inserted = [for (final e in clock.entries) if (e.key != 'deleted') e.value];
    final insertHlc = inserted.isNotEmpty
        ? inserted.reduce((a, b) => a.compareTo(b) <= 0 ? a : b)
        : (present && !clock.containsKey('deleted') && rowHlc.isNotEmpty ? rowHlc : null);
    if (insertHlc != null && op.hlc.compareTo(insertHlc) >= 0) return null;
    final tomb = clock['deleted'];
    final keepTomb = tomb != null && !op.fields.containsKey('deleted');
    final changes = <String, Object?>{
      if (present)
        for (final d in meta.defaults.entries)
          if (!(keepTomb && d.key == 'deleted')) d.key: d.value,
      for (final f in op.fields.entries)
        if (known(f.key)) f.key: f.value,
    };
    final next = <String, String>{
      for (final k in op.fields.keys)
        if (known(k)) k: op.hlc,
      if (keepTomb) 'deleted': tomb,
    };
    return (changes: changes, clock: next, hlc: keepTomb ? _maxString(op.hlc, tomb) : op.hlc);
  }

  Future<void> _bumpSeq(_TableMeta meta, String rowId, int seq, int existingSeq) async {
    if (seq <= existingSeq) return;
    await db.customUpdate(
      'UPDATE "${meta.info.actualTableName}" SET "sync_seq" = ? WHERE "id" = ?',
      variables: [Variable<int>(seq), Variable<String>(rowId)],
      updates: {meta.info},
    );
  }

  /// [n] bind placeholders, comma-separated.
  static String _placeholders(int n) => List.filled(n, '?').join(', ');

  static String _maxString(String a, String b) => a.compareTo(b) >= 0 ? a : b;

  /// Normalizes a stored HLC read before LWW compares packed strings; older
  /// rows could still carry a non-canonical alias.
  static String _canonicalHlc(String raw) => Hlc.tryParse(raw)?.pack() ?? raw;

  /// A raw SQL argument for batched statements (no drift Variable wrapper).
  static Object? _toSql(Object? type, Object? v) {
    if (v == null) return null;
    switch (type) {
      case DriftSqlType.bool:
        final b = v is bool ? v : (v is num ? v != 0 : '$v' == 'true');
        return b ? 1 : 0;
      case DriftSqlType.int:
      case DriftSqlType.bigInt:
        return v is num ? v.toInt() : int.tryParse('$v') ?? 0;
      case DriftSqlType.double:
        return v is num ? v.toDouble() : double.tryParse('$v') ?? 0.0;
      default:
        return v is String ? v : jsonEncode(v);
    }
  }

  static Variable<Object> _toVariable(Object? type, Object? v) {
    if (v == null) return const Variable<Object>(null);
    switch (type) {
      case DriftSqlType.bool:
        return Variable<bool>(v is bool ? v : (v is num ? v != 0 : '$v' == 'true'));
      case DriftSqlType.int:
      case DriftSqlType.bigInt:
        return Variable<int>(v is num ? v.toInt() : int.tryParse('$v') ?? 0);
      case DriftSqlType.double:
        return Variable<double>(v is num ? v.toDouble() : double.tryParse('$v') ?? 0);
      default:
        return Variable<String>(v is String ? v : jsonEncode(v));
    }
  }
}

/// Working state of one row during [SyncStore.applyOpsBulk].
class _BulkRow {
  _BulkRow.existing(this.clock, this.hlc, this.seq) : present = true;
  _BulkRow.absent()
      : clock = {},
        hlc = '',
        seq = 0,
        present = false;

  Map<String, String> clock;
  String hlc;
  int seq;

  /// Exists in the table, or was created by an earlier op of this batch.
  bool present;

  /// Needs a full upsert of [values] plus the system columns.
  bool write = false;

  /// Only `sync_seq` moved.
  bool seqDirty = false;
  final Map<String, Object?> values = {};

  void bump(int newSeq) {
    if (newSeq > seq) {
      seq = newSeq;
      seqDirty = true;
    }
  }
}


/// The planned transition of one row by one op (see `SyncStore._planRow`).
class _RowPlan {
  _RowPlan.bump(this.seq, int existingSeq)
      : write = false,
        seqDirty = seq > existingSeq,
        changes = const {},
        clock = const {},
        hlc = '';
  _RowPlan.write({required this.changes, required this.clock, required this.hlc, required this.seq})
      : write = true,
        seqDirty = false;

  final bool write;
  final bool seqDirty;
  final Map<String, Object?> changes;
  final Map<String, String> clock;
  final String hlc;
  final int seq;
}
