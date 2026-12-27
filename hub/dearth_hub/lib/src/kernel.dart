import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import 'proof.dart';

final _log = Logger('kernel');

/// A connected device's identity as seen by the kernel.
class DeviceIdentity {
  const DeviceIdentity({required this.deviceId, required this.role, required this.admin, this.name = ''});
  final String deviceId;
  final String role;
  final bool admin;
  final String name;

  static const hub = DeviceIdentity(deviceId: 'hub', role: 'hub', admin: true, name: 'Hub');
}

/// Receives ops after they are committed (connections, jobs).
typedef OpListener = void Function(List<SeqOp> ops, DeviceIdentity origin);

/// The sync authority (SPEC §8.4): validates, sequences, applies and fans out
/// every op — from devices and from the Hub's own integration workers.
class HubKernel {
  /// [wallClock] replaces the system time (tests that replay a simulated day).
  /// [proofKey] enables verification of Hub-minted adult proofs (SEC-1); null
  /// is only for unit kernels that never face devices.
  HubKernel(DearthDb db, {String node = 'hub', int Function()? wallClock, String? proofKey})
      : this._(SyncStore(db), HlcClock(node, wallClock: wallClock), proofKey: proofKey);

  HubKernel._(this.store, this.clock, {String? proofKey}) : db = store.db, _proofKey = proofKey {
    mutator = Mutator(store: store, clock: clock, sink: (_) async {});
  }

  /// The kernel for a database that may already hold a household: its clock
  /// goes on from the newest stamp there (SPEC §8.4.1).
  static Future<HubKernel> open(DearthDb db, {String node = 'hub', int Function()? wallClock, String? proofKey}) async {
    final store = SyncStore(db);
    return HubKernel._(store, await store.openClock(node, wallClock: wallClock), proofKey: proofKey);
  }

  final DearthDb db;
  final SyncStore store;
  final HlcClock clock;
  final String? _proofKey;

  /// Used for HLC stamping and field normalization of Hub-originated ops.
  late final Mutator mutator;
  final List<OpListener> _listeners = [];

  void addListener(OpListener l) => _listeners.add(l);
  void removeListener(OpListener l) => _listeners.remove(l);

  // ────────────────────────────── Hub writes ───────────────────────────────

  /// Commits Hub-originated ops (integrations, bootstrap) and broadcasts.
  Future<List<SeqOp>> write(List<Op> ops) async {
    if (ops.isEmpty) return const [];
    final out = <SeqOp>[];
    await db.transaction(() async {
      for (final part in _parts(ops)) {
        out.addAll(await _append(part, DeviceIdentity.hub));
      }
    });
    _emit(out, DeviceIdentity.hub);
    return out;
  }

  /// Whether nobody needs the ops before [op] on its row: only the Hub writes
  /// the table, always with a newer stamp, and [op] carries every column (such
  /// rows are never deleted). An op that left a column out would still need the
  /// one that set it.
  bool _replacesOlder(Op op) =>
      op.kind == OpKind.upsert && (kSyncTables[op.table]?.hubOnly ?? false) && store.columnsOf(op.table).every((c) => c == 'deleted' || !store.isDataColumn(op.table, c) || op.fields.containsKey(c));

  Future<void> upsert(String table, String id, Map<String, Object?> fields) => write([mutator.makeOp(table, id, fields)]);

  /// Writes only the [fields] that differ from the stored row. How a sync went
  /// is reported after every run and is nearly always the same: an op each time
  /// would fill the log and wake every display for nothing (SPEC §8.4.4).
  Future<void> upsertChanged(String table, String id, Map<String, Object?> fields) async {
    final op = mutator.makeOp(table, id, fields);
    final row = await store.readRow(table, id);
    // SQLite keeps a bool as 0 or 1.
    bool stored(String column, Object? v) => row != null && row[column] == (v is bool ? (v ? 1 : 0) : v);
    final changed = {
      for (final MapEntry(:key, :value) in op.fields.entries)
        if (!stored(key, value)) key: value,
    };
    if (changed.isNotEmpty) await upsert(table, id, changed);
  }

  Future<String> create(String table, Map<String, Object?> fields) async {
    final id = newId();
    await upsert(table, id, fields);
    return id;
  }

  Future<void> delete(String table, String id) => write([mutator.makeOp(table, id, const {}, kind: OpKind.delete)]);

  // ───────────────────────────── Device writes ─────────────────────────────

  /// Validates and applies a device batch. Returns accepted op ids and
  /// rejections with reasons (SPEC §8.4.3–8.4.4).
  Future<(List<String>, List<Rejection>)> accept(DeviceIdentity device, List<Op> ops) async {
    final accepted = <String>[];
    final rejected = <Rejection>[];
    final applied = <SeqOp>[];
    await db.transaction(() async {
      for (final part in _parts(ops)) {
        final known = await _logged(part);
        final pending = <Op>[];
        Future<void> flush() async {
          if (pending.isEmpty) return;
          applied.addAll(await _append(pending, device));
          pending.clear();
        }

        // A rule that reads a table sees the ops before it in the batch: the
        // token that fills the jar and the opening arrive together.
        Future<void> settled(String table) async {
          if (pending.any((o) => o.table == table)) await flush();
        }

        for (final original in part) {
          // Before the rules: a device whose ack got lost sends the op again, and
          // the jar it opened is empty by then.
          if (known.contains(original.id)) {
            accepted.add(original.id);
            continue;
          }
          final (op, reason) = await _validate(device, original, settled);
          if (op == null) {
            rejected.add(Rejection(original.id, reason ?? 'rejected'));
            continue;
          }
          try {
            clock.observe(Hlc.parse(op.hlc));
          } on ClockDriftException catch (e) {
            rejected.add(Rejection(op.id, 'clock_drift:${e.driftMs}'));
            continue;
          } on FormatException {
            rejected.add(Rejection(op.id, 'bad_hlc'));
            continue;
          }
          pending.add(op);
          known.add(op.id);
          accepted.add(op.id);
        }
        await flush();
      }
    });
    if (applied.isNotEmpty) _emit(applied, device);
    if (rejected.isNotEmpty) _log.info('Rejected ${rejected.length} op(s) from ${device.deviceId}: ${rejected.map((r) => r.reason).toSet()}');
    return (accepted, rejected);
  }

  Future<(Op?, String?)> _validate(DeviceIdentity device, Op op, Future<void> Function(String table) settled) async {
    final spec = kSyncTables[op.table];
    if (spec == null || !store.isSynced(op.table)) return (null, 'unknown_table');
    if (spec.hubOnly) return (null, 'hub_only');
    if (op.schema != kSchemaMajor) return (null, 'schema_mismatch');
    if (!roleMayWriteTable(device.role, spec)) return (null, 'acl:role');
    // Entries are created once (SPEC §8.4.4). `deleted` is refused in an insert
    // too: stamped before the entry, it would win and take the entry away.
    if (spec.appendOnly && (op.kind != OpKind.insertOnly || op.fields.containsKey('deleted'))) return (null, 'append_only');

    // Strip fields devices may not write (integration-owned, system).
    final fields = <String, Object?>{};
    var stripped = 0;
    op.fields.forEach((k, v) {
      if (deviceMayWriteField(spec, k)) {
        fields[k] = v;
      } else {
        stripped++;
      }
    });
    if (fields.isEmpty && op.fields.isNotEmpty && op.kind != OpKind.delete) return (null, 'acl:fields');

    // Gated actions need an adult actor on a non-kid device (SPEC §8.4.4).
    final needsAdult = switch (op.table) {
      'chore_instances' => fields['status'] == ChoreStatus.approved,
      'redemptions' => RedemptionStatus.isDecision(fields['status']),
      'ledger_entries' => await _takesTooMuch(fields, settled),
      'profiles' => fields.containsKey('pin_hash') || fields.containsKey('role'),
      _ => false,
    };
    if (needsAdult && !await _isAdultActor(device, op, settled)) return (null, 'acl:approval_requires_adult');

    final out = stripped == 0 ? op : Op(id: op.id, table: op.table, rowId: op.rowId, kind: op.kind, fields: fields, hlc: op.hlc, actor: op.actor, schema: op.schema);
    return (out, null);
  }

  /// Whether a ledger entry takes away what only a grown-up may take. Undoing
  /// and redeeming are balanced elsewhere; a kid opens her own jar, as often as
  /// it is full (SPEC FR-KID-13).
  Future<bool> _takesTooMuch(Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    final delta = fields['delta'];
    if (delta is! num || delta >= 0) return false;
    final reason = fields['reason'];
    if (reason == LedgerReason.undo || reason == LedgerReason.redeem) return false;
    final kid = fields['profile_id'];
    if (reason != LedgerReason.jarReveal || fields['currency'] != Currency.jar || kid is! String) return true;
    await settled('ledger_entries');
    final entries = await (db.select(db.ledgerEntries)..where((t) => t.profileId.equals(kid))).get();
    return (balances(entries, kid)[Currency.jar] ?? 0) + delta < 0;
  }

  Future<bool> _isAdultActor(DeviceIdentity device, Op op, Future<void> Function(String table) settled) async {
    if (!DeviceRole.isValid(device.role)) return false;
    if (device.role == DeviceRole.kidRoom || device.role == DeviceRole.custom) return false;
    final profileId = op.actorProfileId;
    if (device.admin && profileId == null) return true; // admin tooling
    if (profileId == null) return false;
    // A paired non-admin device must present a Hub-minted proof bound to its
    // own device id and this adult profile (SEC-1): the client-supplied actor
    // string alone is not authority.
    final key = _proofKey;
    if (key != null && !device.admin) {
      final now = _wallNowMs();
      if (AdultProof.verify(key, op.actorProof, deviceId: device.deviceId, profileId: profileId, nowMs: now) == null) return false;
    }
    await settled('profiles');
    final p = await (db.select(db.profiles)..where((t) => t.id.equals(profileId))).getSingleOrNull();
    if (p == null) {
      // First-run bootstrap: the very first profile can be created by anyone.
      final count = await db.profiles.count().getSingle();
      return count == 0;
    }
    return !p.deleted && (p.role == ProfileRole.adult || p.role == ProfileRole.caregiver);
  }

  int _wallNowMs() => clock.wallNowMs();

  static bool _hiddenField(String role, String table, String field) =>
      (role == DeviceRole.kidRoom || role == DeviceRole.custom) && table == 'profiles' && field == 'pin_hash';

  /// The op as [role] may see it (stripping hidden fields), or null if it is
  /// invisible to that role.
  Op? visibleOpForRole(String role, Op op) => _opForRole(op, role);

  /// Strips fields a role must never receive (SEC-3: kid-room devices do not
  /// get adult PIN hashes). Returns null when the whole op is invisible.
  static Op? _opForRole(Op op, String role) {
    final filtered = {
      for (final e in op.fields.entries)
        if (!_hiddenField(role, op.table, e.key)) e.key: e.value,
    };
    if (filtered.length == op.fields.length) return op;
    if (filtered.isEmpty && op.kind != OpKind.delete) return null;
    return Op(id: op.id, table: op.table, rowId: op.rowId, kind: op.kind, fields: filtered, hlc: op.hlc, actor: op.actor, schema: op.schema);
  }

  // ─────────────────────────────── The log ─────────────────────────────────

  /// Ops per round of statements: a moving household is tens of thousands, and
  /// the Hub inside a display shares its thread with the screen.
  static const _partSize = 500;

  static Iterable<List<Op>> _parts(List<Op> ops) sync* {
    for (var i = 0; i < ops.length; i += _partSize) {
      yield ops.sublist(i, math.min(i + _partSize, ops.length));
    }
  }

  /// The ids among [ops] that the log already holds.
  Future<Set<String>> _logged(List<Op> ops) async {
    final id = db.opLog.opId;
    final rows =
        await (db.selectOnly(db.opLog)
              ..addColumns([id])
              ..where(id.isIn([for (final op in ops) op.id])))
            .get();
    return {for (final r in rows) r.read(id)!};
  }

  /// Logs [ops] in order and applies them, in a handful of statements however
  /// many they are (AGENTS.md rule 11). Call it inside a transaction: the
  /// sequence numbers are the next free ones only as long as nobody else writes.
  Future<List<SeqOp>> _append(List<Op> ops, DeviceIdentity origin) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    OpLogCompanion entry(Op op, {Value<int> seq = const Value.absent()}) =>
        OpLogCompanion.insert(seq: seq, opId: op.id, tbl: op.table, rowId: op.rowId, opJson: jsonEncode(op.toJson()), deviceId: origin.deviceId, receivedMs: now);

    // One op is the usual write, and cheaper without the batch around it.
    if (ops case [final op] when !_replacesOlder(op)) {
      final seq = await db.into(db.opLog).insert(entry(op));
      await store.applyOp(op, seq: seq);
      return [SeqOp(seq, op)];
    }
    // Not MAX(seq): compaction drops rows, and a number is never given twice.
    final last = await db.customSelect("SELECT COALESCE((SELECT seq FROM sqlite_sequence WHERE name = 'op_log'), 0) AS s").getSingle();
    var seq = last.read<int>('s');
    final out = [for (final op in ops) SeqOp(++seq, op)];
    await db.batch((b) {
      b.insertAll(db.opLog, [for (final o in out) entry(o.op, seq: Value(o.seq))]);
      // The log keeps the newest weather report only (SPEC §8.4.6): one is
      // about 34 KB and comes up to 144 times a day, so thirty days of them
      // outweighed the family's data in the log and in every backup, and a
      // device that was away received each one.
      for (final SeqOp(:seq, :op) in out) {
        if (_replacesOlder(op)) b.deleteWhere(db.opLog, (t) => t.tbl.equals(op.table) & t.rowId.equals(op.rowId) & t.seq.isSmallerThanValue(seq));
      }
    });
    final seqs = {for (final o in out) o.op: o.seq};
    await store.applyOpsBulk(ops, seqOf: (op) => seqs[op]!);
    return out;
  }

  void _emit(List<SeqOp> ops, DeviceIdentity origin) {
    for (final l in List.of(_listeners)) {
      try {
        l(ops, origin);
      } on Object catch (e, st) {
        _log.warning('Op listener failed: $e', e, st);
      }
    }
  }

  // ─────────────────────────────── Reading ─────────────────────────────────

  Future<int> maxSeq() async {
    final row = await db.customSelect('SELECT COALESCE(MAX(seq), 0) AS m FROM op_log', readsFrom: {db.opLog}).getSingle();
    return row.read<int>('m');
  }

  Future<int> minSeq() async {
    final row = await db.customSelect('SELECT COALESCE(MIN(seq), 0) AS m FROM op_log', readsFrom: {db.opLog}).getSingle();
    return row.read<int>('m');
  }

  /// Ops after [since] visible to [role], in sequence order.
  Future<List<SeqOp>> opsSince(int since, {required String role, int limit = 1000}) async {
    final rows =
        await (db.select(db.opLog)
              ..where((t) => t.seq.isBiggerThanValue(since))
              ..orderBy([(t) => OrderingTerm.asc(t.seq)])
              ..limit(limit))
            .get();
    return [
      for (final r in rows)
        if (roleReceivesTable(role, r.tbl))
          if (_opForRole(Op.fromJson(jsonDecode(r.opJson) as Map<String, Object?>), role) case final op?) SeqOp(r.seq, op),
    ];
  }

  /// Highest seq among the next page (so cursors advance past filtered ops).
  Future<int?> pageEnd(int since, {int limit = 1000}) async {
    final row = await db
        .customSelect('SELECT MAX(seq) AS m FROM (SELECT seq FROM op_log WHERE seq > ? ORDER BY seq LIMIT ?)', variables: [Variable<int>(since), Variable<int>(limit)], readsFrom: {db.opLog})
        .getSingle();
    return row.readNullable<int>('m');
  }

  /// A role-scoped snapshot of every synced table (SPEC §8.4.6).
  Future<Map<String, Object?>> snapshot(String role) => db.transaction(() async {
    final seq = await maxSeq();
    final tables = <String, Object?>{};
    final hideHashes = role == DeviceRole.kidRoom || role == DeviceRole.custom;
    for (final t in store.syncedTables) {
      if (!roleReceivesTable(role, t)) continue;
      final rows = await store.readAll(t);
      tables[t] = hideHashes && t == 'profiles'
          ? [for (final r in rows) {...r}..remove('pin_hash')]
          : rows;
    }
    return {'seq': seq, 'schema': kSchemaMajor, 'tables': tables};
  });

  /// Writes another Hub's export ([snapshot]'s `tables`) into this one, when
  /// a household moves between the Hub built into a device and a server
  /// (SPEC §7.2, §8.7). The household that moves takes over: its rows are
  /// stamped now, so where both Hubs have the same row (the household
  /// itself, default lists, settings) the moving one wins. A fresh Hub's
  /// own boot-time defaults are newer than the family's real settings, so
  /// keeping the old clocks would let them win. Tombstones come along;
  /// `devices` rows stay behind (each Hub registers its own). Returns how
  /// many ops it wrote.
  Future<int> importSnapshot(Map<String, Object?> snapshot) async {
    final schema = (snapshot['schema'] as num?)?.toInt() ?? kSchemaMajor;
    if (schema != kSchemaMajor) throw FormatException('schema $schema, this Hub speaks $kSchemaMajor');
    final ops = <Op>[];
    final tables = snapshot['tables'] as Map? ?? const {};
    for (final MapEntry(key: table, value: rows) in tables.entries) {
      if (table is! String || table == 'devices' || !store.isSynced(table) || rows is! List) continue;
      final appendOnly = kSyncTables[table]?.appendOnly ?? false;
      for (final raw in rows) {
        if (raw is! Map || raw['id'] is! String) continue;
        final fields = {
          for (final MapEntry(:key, :value) in raw.entries)
            if (key is String && store.isDataColumn(table, key)) key: value,
        };
        if (fields.isEmpty) continue;
        // An export from before the column: the event is where its calendar says.
        if (table == 'events' && fields['remote_id'] != null) fields['remote_source_id'] ??= fields['source_id'];
        ops.add(Op(id: newId(), table: table, rowId: raw['id']! as String, kind: appendOnly ? OpKind.insertOnly : OpKind.upsert, fields: fields, hlc: clock.tick().pack()));
      }
    }
    await write(ops);
    _log.info('Imported ${ops.length} rows from another Hub');
    return ops.length;
  }

  /// Drops op-log entries older than [keepDays] (devices further behind
  /// re-bootstrap from a snapshot).
  Future<int> compact({int keepDays = 30}) {
    final cutoff = DateTime.now().subtract(Duration(days: keepDays)).millisecondsSinceEpoch;
    return (db.delete(db.opLog)..where((t) => t.receivedMs.isSmallerThanValue(cutoff))).go();
  }
}
