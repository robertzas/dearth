import 'dart:convert';

import '../sync/hlc.dart';
import '../sync/op.dart';
import '../sync/sync_specs.dart';
import '../time/local_date.dart';
import '../util/ids.dart';
import 'sync_store.dart';

/// Receives locally created ops inside the same transaction that applied
/// them: devices append to the outbox; the Hub appends to the op log.
typedef OpSink = Future<void> Function(List<Op> ops);

/// The only way application code writes synced data (SPEC §8.4).
///
/// Each write becomes an [Op] stamped by this node's [HlcClock], applied
/// locally through [SyncStore] (so the UI updates instantly) and handed to
/// [sink] for replication, atomically.
class Mutator {
  Mutator({required this.store, required this.clock, required this.sink, this.defaultActor, this.role, this.deviceId});

  /// The local device's role, when it is paired/enrolled: enforces the same
  /// write rules locally that the Hub enforces on push (SEC-15). Null for the
  /// Hub itself, demo/toybox local households and tests.
  final String? role;

  /// The local device's id in the synced `devices` row. Together with [role]
  /// this lets a kid-room/custom display update its own display settings
  /// (SEC-15) without allowing it to write another device's row or its role.
  final String? deviceId;

  final SyncStore store;
  final HlcClock clock;
  final OpSink sink;

  /// Actor stamped on ops when none is given (e.g. the profile in grown-up
  /// mode).
  String? defaultActor;

  Op makeOp(String table, String rowId, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) {
    final spec = kSyncTables[table];
    if (spec == null || !store.isSynced(table)) throw UnknownTableException(table);
    final normalized = <String, Object?>{};
    fields.forEach((k, v) {
      if (!store.isDataColumn(table, k)) {
        throw ArgumentError.value(k, 'fields', 'Unknown column for table "$table"');
      }
      normalized[k] = _normalize(v);
    });
    // Append-only rows are insertOnly only for every Mutator (role-less
    // Hub/demo ones included): an update or a `deleted` field would corrupt or
    // hide an entry once replicated (SPEC §8.4.4).
    if (spec.appendOnly && (kind != OpKind.insertOnly || normalized.containsKey('deleted'))) {
      throw StateError('Table "$table" is append-only; use insertOnly');
    }
    // An insert-only op with no data field would only create a ghost row on
    // every replica (SyncStore would stamp it with the op's HLC and block the
    // real insert, first-writer-wins on HLC).
    if (spec.appendOnly && normalized.isEmpty) {
      throw StateError('Table "$table" is append-only; insertOnly needs data fields');
    }
    final r = role;
    if (r != null) {
      final ownDeviceRow = spec.name == 'devices' &&
          kind == OpKind.upsert &&
          deviceMayWriteOwnRow(role: r, table: table, rowId: rowId, deviceId: deviceId, fields: normalized);
      // Every paired role is row-scoped on `devices`: only its own display
      // preferences, never another device or Hub-owned identity columns.
      if (spec.name == 'devices' && !ownDeviceRow) throw StateError('Device role "$r" may not write table "$table"');
      if (!roleMayWriteTable(r, spec) && !ownDeviceRow) throw StateError('Device role "$r" may not write table "$table"');
      if (spec.hubOnly) throw StateError('Table "$table" is written by the Hub only');
      for (final k in normalized.keys) {
        if (!deviceMayWriteField(spec, k)) throw StateError('Field "$k" on table "$table" is written by the Hub only');
      }
    }
    return Op(
      id: newId(),
      table: table,
      rowId: rowId,
      kind: kind,
      fields: normalized,
      hlc: clock.tick().pack(),
      actor: actor ?? defaultActor,
    );
  }

  Future<void> upsert(String table, String rowId, Map<String, Object?> fields, {String? actor}) =>
      commit([makeOp(table, rowId, fields, actor: actor)]);

  /// Creates a new row with a fresh id and returns the id.
  Future<String> create(String table, Map<String, Object?> fields, {String? actor}) async {
    final id = newId();
    await upsert(table, id, fields, actor: actor);
    return id;
  }

  /// Create-once insert for append-only tables (ledger, game events…).
  Future<void> insertOnly(String table, String rowId, Map<String, Object?> fields, {String? actor}) =>
      commit([makeOp(table, rowId, fields, kind: OpKind.insertOnly, actor: actor)]);

  Future<void> delete(String table, String rowId, {String? actor}) =>
      commit([makeOp(table, rowId, const {}, kind: OpKind.delete, actor: actor)]);

  /// Applies [ops] locally and hands them to the sink, atomically.
  Future<void> commit(List<Op> ops) async {
    if (ops.isEmpty) return;
    await store.db.transaction(() async {
      await store.applyOpsBulk(ops);
      await sink(ops);
    });
  }

  static Object? _normalize(Object? v) => switch (v) {
        null || String() || bool() || int() || double() => v,
        DateTime() => v.millisecondsSinceEpoch,
        LocalDate() => v.iso,
        Enum() => v.name,
        Map() || List() => jsonEncode(v),
        _ => '$v',
      };
}
