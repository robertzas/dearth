import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import 'proof.dart';

final _log = Logger('kernel');

typedef _ChoreTerms = ({int stars, int jar, bool sticker, bool needsApproval});
typedef _ChoreVersion = ({_ChoreTerms terms, bool active, bool deleted, List<String> assignees});
typedef _RoutineVersion = ({bool active, bool deleted, String kind, List<String> profileIds, String steps, String rrule, String? anchorDate});

/// One later op in a device batch, with whether the Hub has already determined
/// it will actually be accepted and applied (not rejected or skipped as a
/// duplicate id). Coupled chore rules may only rely on such ops.
class _LaterOp {
  const _LaterOp(this.op, {required this.applies});
  final Op op;
  final bool applies;
}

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

  HubKernel._(this.store, this.clock, {this.proofKey}) : db = store.db {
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
  final String? proofKey;

  /// Used for HLC stamping and field normalization of Hub-originated ops.
  late final Mutator mutator;
  final List<OpListener> _listeners = [];

  void addListener(OpListener l) => _listeners.add(l);
  void removeListener(OpListener l) => _listeners.remove(l);

  // ────────────────────────────── Hub writes ───────────────────────────────

  /// Commits Hub-originated ops (integrations, bootstrap) and broadcasts.
  Future<List<SeqOp>> write(List<Op> ops) async {
    if (ops.isEmpty) return const [];
    final out = await db.transaction(() => _writeWithin(ops, DeviceIdentity.hub));
    if (out.isNotEmpty) _emit(out, DeviceIdentity.hub);
    return out;
  }

  /// Builds chunks of Hub-originated ops inside one transaction and commits
  /// them together, so a read or check [build] makes cannot go stale before
  /// the writes commit. Each chunk is announced after commit as one batch,
  /// like consecutive [write] calls.
  Future<List<SeqOp>> writeBuilt(Future<List<List<Op>>> Function() build) async {
    late List<List<SeqOp>> batches;
    await db.transaction(() async {
      final chunks = await build();
      batches = [
        for (final chunk in chunks)
          if (chunk.isNotEmpty) await _writeWithin(chunk, DeviceIdentity.hub),
      ];
    });
    final out = <SeqOp>[];
    for (final batch in batches) {
      if (batch.isEmpty) continue;
      out.addAll(batch);
      _emit(batch, DeviceIdentity.hub);
    }
    return out;
  }

  /// Appends [ops] inside a transaction the caller already opened. Listeners
  /// are emitted by the caller only after that transaction commits.
  Future<List<SeqOp>> _writeWithin(List<Op> ops, DeviceIdentity origin) async {
    if (ops.isEmpty) return const [];
    final out = <SeqOp>[];
    for (final part in _parts(ops)) {
      out.addAll(await _append(part, origin));
    }
    return out;
  }

  /// Public form of [_writeWithin] for Hub code that must wrap synced writes
  /// in its own outer transaction (for example a role change plus its
  /// snapshot marker). The caller must call [emitAfterCommit] only after the
  /// transaction commits, so a rollback cannot broadcast an op that was never
  /// stored (HUB-06).
  Future<List<SeqOp>> writeWithin(List<Op> ops, {DeviceIdentity origin = DeviceIdentity.hub}) => _writeWithin(ops, origin);

  /// A single-op counterpart of [writeWithin].
  Future<List<SeqOp>> upsertWithin(String table, String id, Map<String, Object?> fields) => writeWithin([mutator.makeOp(table, id, fields)]);

  /// Broadcasts ops appended with [writeWithin] once the caller's outer
  /// transaction has committed.
  void emitAfterCommit(List<SeqOp> ops, {DeviceIdentity origin = DeviceIdentity.hub}) {
    if (ops.isNotEmpty) _emit(ops, origin);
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
      // Validate the whole logical batch: `later` in coupled rules must span
      // every op, not just the current write part (finding 7). Pre-screen all
      // ops once so coupled rules only consider later ops that will actually
      // apply — not ones rejected by schema/ACL checks or skipped as a
      // duplicate op id already in the log.
      final known = await _logged(ops);
      final staticReasons = [for (final op in ops) _precheck(device, op).reason];
      final idCounts = <String, int>{};
      for (final op in ops) {
        idCounts.update(op.id, (n) => n + 1, ifAbsent: () => 1);
      }
      final applies = List<bool>.generate(ops.length, (j) {
        if (known.contains(ops[j].id)) return false;
        if (idCounts[ops[j].id]! > 1) return false;
        if (staticReasons[j] != null) return false;
        return _wouldPassClock(ops[j]);
      });
      final pending = <Op>[];
      Future<void> flush() async {
        if (pending.isEmpty) return;
        for (final part in _parts(pending)) {
          applied.addAll(await _append(part, device));
        }
        pending.clear();
      }

      // A rule that reads a table sees the ops before it in the batch: the
      // token that fills the jar and the opening arrive together.
      Future<void> settled(String table) async {
        if (pending.any((o) => o.table == table)) await flush();
      }

      for (var i = 0; i < ops.length; i++) {
        final original = ops[i];
        // Before the rules: a device whose ack got lost sends the op again, and
        // the jar it opened is empty by then.
        if (known.contains(original.id)) {
          accepted.add(original.id);
          continue;
        }
        final later = <_LaterOp>[
          for (var j = i + 1; j < ops.length; j++) _LaterOp(ops[j], applies: applies[j]),
        ];
        final (op, reason) = await _validate(device, original, settled, later);
        if (op == null) {
          rejected.add(Rejection(original.id, reason ?? 'rejected'));
          continue;
        }
        try {
          clock.observe(Hlc.parseCanonical(op.hlc));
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
        if (pending.length >= _partSize) await flush();
      }
      await flush();
    });
    if (applied.isNotEmpty) _emit(applied, device);
    if (rejected.isNotEmpty) _log.info('Rejected ${rejected.length} op(s) from ${device.deviceId}: ${rejected.map((r) => r.reason).toSet()}');
    return (accepted, rejected);
  }

  /// Whether [op]'s HLC would survive the same drift check `clock.observe`
  /// applies when the op is accepted; used to keep coupled rules from relying
  /// on a later op that will be clock-drifted away.
  bool _wouldPassClock(Op op) {
    final h = Hlc.tryParseCanonical(op.hlc);
    if (h == null) return false;
    final wall = clock.wallNowMs() + clock.offsetMs;
    final limit = wall + clock.maxDriftMs;
    if (h.millis - wall > clock.maxDriftMs && h.millis > clock.last.millis) return false;
    if (h.counter >= Hlc.maxCounter && h.millis + 1 > limit && h.millis + 1 > clock.last.millis) return false;
    return true;
  }

  /// State-free validation shared by [accept]'s batch pre-screen and
  /// [_validate]: table/schema/ACL/field normalization and normalization of
  /// ledger semantics. Returns a rejection reason or the normalized op fields.
  ({String? reason, Map<String, Object?>? normalized, Map<String, Object?>? fields}) _precheck(DeviceIdentity device, Op op) {
    final spec = kSyncTables[op.table];
    if (spec == null || !store.isSynced(op.table)) return (reason: 'unknown_table', normalized: null, fields: null);
    if (spec.hubOnly) return (reason: 'hub_only', normalized: null, fields: null);
    if (op.schema != kSchemaMajor) return (reason: 'schema_mismatch', normalized: null, fields: null);
    // Packed HLC strings are compared lexically by LWW; only the canonical
    // lowercase encoding sorts in timestamp order (finding 2).
    if (Hlc.tryParseCanonical(op.hlc) == null) return (reason: 'bad_hlc', normalized: null, fields: null);
    // Only append-only tables use create-once ops (SPEC §8.4.4): `insertOnly`
    // on a mutable table would reset an existing row to schema defaults and
    // drop its field clocks (SEC-1), so refuse it before any other policy.
    if (!spec.appendOnly && op.kind == OpKind.insertOnly) return (reason: 'bad_op_kind', normalized: null, fields: null);
    // Normalize and type-check field values against the schema before any
    // policy predicate reads them (SEC-1): SyncStore coerces strings to ints,
    // so letting '-100' reach policy checks would bypass the adult gate.
    final normalized = _normalizeOpFields(op);
    if (normalized == null) {
      return (reason: op.table == 'ledger_entries' ? 'ledger_grant_invalid' : 'bad_field', normalized: null, fields: null);
    }
    final ownDeviceRow = op.kind == OpKind.upsert &&
        deviceMayWriteOwnRow(role: device.role, table: op.table, rowId: op.rowId, deviceId: device.deviceId, fields: normalized);
    // Every non-admin role is row-scoped on devices (display settings only);
    // role/owner/name/platform/model/deleted are Hub/admin-owned.
    if (op.table == 'devices' && !device.admin && !ownDeviceRow) return (reason: 'acl:role', normalized: null, fields: null);
    if (!roleMayWriteTable(device.role, spec) && !ownDeviceRow) return (reason: 'acl:role', normalized: null, fields: null);
    // Entries are created once (SPEC §8.4.4). `deleted` is refused in an
    // append-only insert too: stamped before the entry, it would win and take
    // the entry away. An insert with no known writable data column (empty or
    // only unknown future columns) would create a ghost row stamped at its
    // HLC and make a later real insert lose first-writer-wins, so refuse it.
    if (spec.appendOnly) {
      if (op.kind != OpKind.insertOnly || normalized.containsKey('deleted')) return (reason: 'append_only', normalized: null, fields: null);
      if (!normalized.keys.any((k) => store.isDataColumn(op.table, k) && deviceMayWriteField(spec, k))) {
        return (reason: 'append_only', normalized: null, fields: null);
      }
    }

    // Strip fields devices may not write (integration-owned, system).
    final fields = <String, Object?>{};
    normalized.forEach((k, v) {
      if (deviceMayWriteField(spec, k)) fields[k] = v;
    });
    if (fields.isEmpty && normalized.isNotEmpty && op.kind != OpKind.delete) return (reason: 'acl:fields', normalized: null, fields: null);

    // Every ledger entry must carry its delta, reason and currency. The table
    // defaults delta to 0, so an omitted delta would otherwise skip the
    // positive-grant and adult checks while still occupying a reference's
    // natural ledger revision (SEC-1: free redemptions / blocked rewards).
    if (op.table == 'ledger_entries') {
      final delta = fields['delta'];
      if (!fields.containsKey('delta') || delta == null) return (reason: 'ledger_grant_invalid', normalized: null, fields: null);
      if (delta is! int) return (reason: 'ledger_grant_invalid', normalized: null, fields: null);
      final reason = fields['reason'];
      if (reason is! String || !_ledgerReasons.contains(reason)) return (reason: 'ledger_grant_invalid', normalized: null, fields: null);
      final currency = fields['currency'];
      if (currency is! String || !_ledgerCurrencies.contains(currency)) return (reason: 'ledger_grant_invalid', normalized: null, fields: null);
    }
    return (reason: null, normalized: normalized, fields: fields);
  }

  /// Family-content tables whose delete/tombstone is a grown-up action once
  /// the household has an adult PIN (SPEC §9.3). `list_items` and
  /// `meal_entries` stay family-editable: ticking or removing a shopping item
  /// or taking a meal off the plan is deliberately not behind the PIN gate.
  static const Set<String> _familyContentTables = {'events', 'lists', 'notes', 'recipes', 'photo_items'};

  Future<(Op?, String?)> _validate(DeviceIdentity device, Op op, Future<void> Function(String table) settled, List<_LaterOp> later) async {
    final pre = _precheck(device, op);
    if (pre.reason != null) return (null, pre.reason);
    final fields = pre.fields!;

    if (op.table == 'ledger_entries') {
      final delta = fields['delta'] as int;
      if (delta >= 0) {
        final invalid = await _positiveLedgerError(device, op, fields, delta, settled);
        if (invalid != null) return (null, invalid);
      }
      if (fields['reason'] == LedgerReason.jarReveal && delta < 0) {
        final invalid = await _jarRevealError(device, op, fields, settled);
        if (invalid != null) return (null, invalid);
      }
    }
    if (op.table == 'chore_instances' && op.kind == OpKind.upsert) {
      final invalid = await _choreInstanceError(op, fields, settled);
      if (invalid != null) return (null, invalid);
      final approval = await _choreApprovalGrantError(op, fields, settled, later);
      if (approval != null) return (null, approval);
      final leave = await _choreLeaveCompleteError(device, op, fields, settled, later);
      if (leave != null) return (null, leave);
    }
    if (op.table == 'routine_runs' && op.kind == OpKind.upsert) {
      final invalid = await _routineRunError(op, fields, settled);
      if (invalid != null) return (null, invalid);
    }

    // Gated actions need an adult actor on a non-kid device (SPEC §8.4.4).
    // Deletes/tombstones on gated rows are destructive writes too: an opaque
    // delete has no fields to inspect, `deleted: true` is otherwise writable,
    // and `deleted: false` on a tombstoned row resurrects it. An explicit
    // `deleted: false` on a live/ordinary upsert is not destructive (the app
    // writes it on every chore/routine completion). Every profiles mutation is
    // an adult action (People is grown-up mode).
    var destructive = op.kind == OpKind.delete || fields['deleted'] == true;
    if (!destructive && fields['deleted'] == false && (op.table == 'chore_instances' || op.table == 'redemptions' || op.table == 'profiles' || _familyContentTables.contains(op.table))) {
      await settled(op.table);
      final existing = await store.readRow(op.table, op.rowId);
      if (existing != null && _truthy(existing['deleted'])) destructive = true;
    }
    final needsAdult = switch (op.table) {
      // Chore/routine/reward definitions decide what can be earned and spent:
      // a locked display must not rewrite them (no approval rule, huge stars,
      // 0-cost rewards) and then collect the grant. Adding an adult PIN
      // closes definition writes on kitchen/entry/personal; a PIN-less
      // household is open by design (`_noAdultPinConfigured`). Board rows
      // (FR-KID-09/10) are still made without a PIN: they never come due and
      // can never earn stars.
      'chores' || 'rewards' || 'routines' => await _definitionNeedsAdult(op, fields, settled),
      'chore_instances' => fields['status'] == ChoreStatus.approved || destructive,
      'redemptions' => await _redemptionNeedsAdult(op, fields, destructive, settled),
      'ledger_entries' => await _takesTooMuch(device, op, fields, settled),
      'profiles' => true,
      // Household settings, rules and integration config are grown-up UI
      // actions (SPEC §9.3): a locked/compromised device token must not change
      // them without an adult actor/proof. Quick-add's learned icons are the
      // one harmless setting a locked display writes (FR-CAL-15).
      'settings' => !_isLockedSettingWrite(op, fields),
      'households' || 'calendar_sources' || 'photo_sources' => true,
      // Family content deletes/tombstones are adult actions once a PIN is
      // configured (SPEC §9.3); PIN-less households stay open.
      'events' || 'lists' || 'notes' || 'recipes' || 'photo_items' => destructive && !await _noAdultPinConfigured(),
      _ => false,
    };
    if (needsAdult && !await _isAdultActor(device, op, fields, settled)) return (null, 'acl:approval_requires_adult');
    // Admin-only settings cannot be changed even by a non-admin device with a
    // valid adult proof: hub.updates can install Hub images through Watchtower
    // (SPEC §15.3), and integration status/station keys belong to the Hub's
    // admin routes.
    if (op.table == 'settings' && _isAdminSettingWrite(op, fields) && !device.admin) return (null, 'acl:role');
    if (op.table == 'ledger_entries' && fields['reason'] == LedgerReason.redeem) {
      final delta = fields['delta'];
      if (delta is int && delta < 0 && !await _matchesApprovedRedemption(op, fields, delta, settled)) {
        return (null, 'acl:approval_requires_adult');
      }
    }
    if (op.table == 'redemptions') {
      final invalid = await _redemptionApprovalError(op, fields, settled);
      if (invalid != null) return (null, invalid);
    }

    return (Op(id: op.id, table: op.table, rowId: op.rowId, kind: op.kind, fields: fields, hlc: op.hlc, actor: op.actor, schema: op.schema), null);
  }

  /// Validates [op]'s field values against the table's Drift types and returns
  /// normalized values (integral doubles → int, num → double), or null when a
  /// value has the wrong JSON type or null is written to a non-nullable
  /// column. Unknown columns are left untouched for forward compatibility
  /// (SyncStore ignores them).
  Map<String, Object?>? _normalizeOpFields(Op op) {
    final columns = {for (final c in store.tableInfo(op.table).$columns) c.name: c};
    final out = <String, Object?>{};
    for (final MapEntry(key: key, value: value) in op.fields.entries) {
      final column = columns[key];
      if (column == null) {
        out[key] = value;
        continue;
      }
      if (value == null) {
        if (!column.$nullable) return null;
        out[key] = null;
        continue;
      }
      final v = _normalizeFieldValue(column.type, value);
      if (identical(v, _badFieldValue)) return null;
      out[key] = v;
    }
    return out;
  }

  static const Object _badFieldValue = Object();

  /// A locked display may still remember quick-add's hand-picked event icons
  /// (FR-CAL-15): harmless UI memory outside grown-up mode. Only the exact
  /// household row is allowed, so a row-id/field mismatch cannot slip another
  /// setting through.
  static bool _isLockedSettingWrite(Op op, Map<String, Object?> fields) {
    if (op.kind != OpKind.upsert || fields['deleted'] == true) return false;
    if (op.rowId != Ids.setting('household', SettingKeys.learnedIcons)) return false;
    final key = fields['key'];
    if (key != null && key != SettingKeys.learnedIcons) return false;
    final scope = fields['scope'];
    if (scope != null && scope != 'household') return false;
    return true;
  }

  /// Hub-wide/integration settings that only an admin device may write:
  /// hub.updates drives self-install through Watchtower (SPEC §15.3),
  /// weather.station is set from the Hub admin API, and integrations.* is
  /// Hub-reported health.
  static bool _isAdminSettingWrite(Op op, Map<String, Object?> fields) {
    bool isAdminKey(String? k) => k == SettingKeys.hubUpdates || k == SettingKeys.weatherStation || (k != null && k.startsWith('integrations.'));
    final key = fields['key'];
    if (key is String && isAdminKey(key)) return true;
    if (op.rowId.startsWith('household:') && isAdminKey(op.rowId.substring('household:'.length))) return true;
    // The Hub update listener also matches row ids by suffix; guard those too.
    return op.rowId.endsWith(SettingKeys.hubUpdates) || op.rowId.endsWith(SettingKeys.weatherStation) || op.rowId.contains('integrations.');
  }

  static Object? _normalizeFieldValue(Object? type, Object? value) {
    if (value == null) return null;
    switch (type) {
      case DriftSqlType.int:
      case DriftSqlType.bigInt:
        if (value is int) return value;
        if (value is double && value.isFinite && value == value.truncateToDouble()) return value.toInt();
        return _badFieldValue;
      case DriftSqlType.double:
        if (value is num && value.isFinite) return value.toDouble();
        return _badFieldValue;
      case DriftSqlType.bool:
        return value is bool ? value : _badFieldValue;
      case DriftSqlType.string:
        return value is String ? value : _badFieldValue;
      default:
        return value;
    }
  }

  /// Redemptions are grown-up decisions, and their economic terms are fixed
  /// once requested: a device may only create a pending request whose cost
  /// matches its reward. Every later edit (including reverting a decision or
  /// changing cost/profile/reward) needs an adult actor/proof (SEC-1,
  /// FR-KID-13/14), so a kid cannot approve a 0-cost request and later rewrite
  /// its cost before the redeem debit.
  Future<bool> _redemptionNeedsAdult(Op op, Map<String, Object?> fields, bool destructive, Future<void> Function(String table) settled) async {
    if (destructive || op.kind == OpKind.delete) return true;
    if (RedemptionStatus.isDecision(fields['status'])) return true;
    await settled('redemptions');
    final existing = await (db.select(db.redemptions)..where((t) => t.id.equals(op.rowId))).getSingleOrNull();
    const terms = {'reward_id', 'profile_id', 'cost', 'status', 'requested_ms', 'decided_by', 'decided_ms'};
    if (existing != null) return fields.keys.any(terms.contains);
    final status = fields['status'];
    if (status != null && status != RedemptionStatus.pending) return true;
    if (fields['decided_by'] != null || fields['decided_ms'] != null) return true;
    final cost = fields['cost'];
    final rewardId = fields['reward_id'];
    if (rewardId is String && rewardId.isNotEmpty) {
      await settled('rewards');
      final reward = await (db.select(db.rewards)..where((t) => t.id.equals(rewardId))).getSingleOrNull();
      if (reward == null || reward.deleted || !reward.active) return true;
      if (cost is! int || cost != reward.cost) return true;
    } else {
      // Legacy/minimal pending requests without a reward reference may only
      // carry a zero cost; anything else is unverifiable and needs an adult.
      if (cost != null && cost != 0) return true;
    }
    return false;
  }

  /// A pending redemption snapshots its cost when requested. If the reward was
  /// edited or deleted before the grown-up approves, the approval must not
  /// commit a row whose paired redeem debit can never match (leaving a free
  /// reward): validate the frozen terms once at the pending->approved
  /// transition (SPEC FR-KID-13/14). Returns a rejection reason, or null.
  Future<String?> _redemptionApprovalError(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    if (op.kind != OpKind.upsert || fields['status'] != RedemptionStatus.approved) return null;
    await settled('redemptions');
    final existing = await (db.select(db.redemptions)..where((t) => t.id.equals(op.rowId))).getSingleOrNull();
    if (existing != null && (existing.deleted || existing.status == RedemptionStatus.approved)) return null;
    // A pre-existing redeem row for this request (for example a legacy
    // delta-less poison row) would either replace the real debit under the
    // same natural id or make the debit unmatchable, approving a free reward.
    await settled('ledger_entries');
    final redeems = await (db.select(db.ledgerEntries)
          ..where((t) => t.refTable.equals('redemptions') & t.refId.equals(op.rowId) & t.reason.equals(LedgerReason.redeem)))
        .get();
    if (redeems.any((e) => !e.deleted)) return 'redemption_terms_changed';
    if (existing != null) {
      // The terms are frozen when requested: an approval cannot rewrite them.
      for (final term in const ['reward_id', 'profile_id', 'cost']) {
        if (!fields.containsKey(term)) continue;
        final current = switch (term) {
          'reward_id' => existing.rewardId,
          'profile_id' => existing.profileId,
          'cost' => existing.cost,
          _ => null,
        };
        if (fields[term] != current) return 'redemption_terms_changed';
      }
    }
    // Legacy/minimal zero-cost requests without a reward spend nothing, so
    // they need no matching debit.
    final existingRewardId = existing?.rewardId ?? (fields['reward_id'] is String ? fields['reward_id']! as String : '');
    final existingProfileId = existing?.profileId ?? (fields['profile_id'] is String ? fields['profile_id']! as String : null);
    final existingCost = existing?.cost ?? (fields['cost'] is int ? fields['cost']! as int : 0);
    if (existingCost <= 0 && existingRewardId.isEmpty) return null;
    if (existingProfileId == null || existingProfileId.isEmpty) return 'redemption_terms_changed';
    if (existingRewardId.isEmpty) return 'redemption_terms_changed';
    // A reward edit earlier in the same batch must be applied before terms are
    // checked (SPEC §8.4.3).
    await settled('rewards');
    final reward = await (db.select(db.rewards)..where((t) => t.id.equals(existingRewardId))).getSingleOrNull();
    if (reward == null || reward.deleted || !reward.active) return 'redemption_terms_changed';
    // Store redemptions spend stars (SPEC FR-KID-14); a reward rewritten to
    // another currency after the request must not silently approve.
    if (reward.cost != existingCost || reward.currency != Currency.star) return 'redemption_terms_changed';
    // Enforce the child's star balance at approval, reserving other approved
    // redemptions whose debit has not landed yet so several pending requests
    // cannot all be approved beyond the balance.
    if (existingCost > 0) {
      final entryRows = await (db.select(db.ledgerEntries)..where((t) => t.profileId.equals(existingProfileId))).get();
      final available = balances(entryRows, existingProfileId)[Currency.star] ?? 0;
      final debited = <String>{
        for (final e in entryRows)
          if (!e.deleted && e.reason == LedgerReason.redeem && e.refTable == 'redemptions' && e.refId != null) e.refId!,
      };
      final approved = await (db.select(db.redemptions)
            ..where((t) => t.profileId.equals(existingProfileId) & t.status.equals(RedemptionStatus.approved) & t.deleted.equals(false)))
          .get();
      var reserved = 0;
      for (final r in approved) {
        if (r.id == op.rowId || debited.contains(r.id) || r.cost <= 0) continue;
        reserved += r.cost;
      }
      if (available - reserved < existingCost) return 'redemption_terms_changed';
    }
    return null;
  }

  static const Set<String> _ledgerCurrencies = {Currency.star, Currency.sticker, Currency.jar, Currency.heart, Currency.family};
  static const Set<String> _ledgerReasons = {LedgerReason.chore, LedgerReason.routine, LedgerReason.undo, LedgerReason.redeem, LedgerReason.jarReveal, 'manual', 'demo'};

  /// The household's jar size setting (SPEC FR-KID-13), matching the app:
  /// any whole number >= 3, otherwise the default 10.
  Future<int> _jarCapacity(Future<void> Function(String table) settled) async {
    await settled('settings');
    final row = await (db.select(db.settings)..where((t) => t.id.equals(Ids.setting('household', 'kids.jarSize')))).getSingleOrNull();
    if (row == null || row.deleted) return 10;
    try {
      final v = jsonDecode(row.value);
      return v is num && v >= 3 ? v.toInt() : 10;
    } on FormatException {
      return 10;
    }
  }

  /// Opening a jar is the kid's own full jar only (SPEC §8.4.4, FR-KID-13):
  /// a real active surprise reward reference, a child profile (and the
  /// device's associated child when known), the household jar capacity, and a
  /// balance that covers exactly that full jar. Anything else needs a grown-up.
  Future<String?> _jarRevealError(DeviceIdentity device, Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    const denied = 'acl:approval_requires_adult';
    final delta = fields['delta'];
    if (delta is! int || delta >= 0) return denied;
    if (fields['currency'] != Currency.jar) return denied;
    final profileId = fields['profile_id'];
    if (profileId is! String || profileId.isEmpty) return denied;
    if (fields['ref_table'] != 'rewards') return denied;
    final rewardId = fields['ref_id'];
    if (rewardId is! String || rewardId.isEmpty) return denied;
    await settled('profiles');
    final profile = await (db.select(db.profiles)..where((t) => t.id.equals(profileId))).getSingleOrNull();
    if (profile == null || profile.deleted || profile.archived || profile.role != ProfileRole.child) return denied;
    // If this display is tied to a child (kid-room/custom owner_profile_id),
    // or the op names a child actor, it may only open that child's jar. A
    // kid-room/custom display with no matching owner binding fails closed: the
    // Hub only has its paired device identity, not which child it belongs to.
    final deviceRow = await (db.select(db.devices)..where((t) => t.id.equals(device.deviceId))).getSingleOrNull();
    final ownerId = deviceRow?.ownerProfileId;
    final ownerBound = ownerId != null && ownerId.isNotEmpty;
    final isKidDisplay = device.role == DeviceRole.kidRoom || device.role == DeviceRole.custom;
    if (isKidDisplay) {
      if (!ownerBound || ownerId != profileId) {
        // The only trusted exception is a Hub-minted proof bound to this
        // device and the exact target profile (never a client-claimed actor).
        final key = proofKey;
        final actorId = op.actorProfileId;
        final trustedActor = key != null &&
            actorId == profileId &&
            AdultProof.verify(key, op.actorProof, deviceId: device.deviceId, profileId: profileId, nowMs: _wallNowMs()) != null;
        if (!trustedActor) return denied;
      }
    } else if (ownerBound && ownerId != profileId) {
      final owner = await (db.select(db.profiles)..where((t) => t.id.equals(ownerId))).getSingleOrNull();
      final ownerChild = owner != null && !owner.deleted && !owner.archived && owner.role == ProfileRole.child;
      if (ownerChild) return denied;
    }
    final actorId = op.actorProfileId;
    if (actorId != null && actorId.isNotEmpty && actorId != profileId) {
      final actor = await (db.select(db.profiles)..where((t) => t.id.equals(actorId))).getSingleOrNull();
      if (actor != null && !actor.deleted && !actor.archived && actor.role == ProfileRole.child) return denied;
    }
    await settled('rewards');
    final reward = await (db.select(db.rewards)..where((t) => t.id.equals(rewardId))).getSingleOrNull();
    if (reward == null || reward.deleted || !reward.active || reward.kind != 'surprise') return denied;
    final capacity = await _jarCapacity(settled);
    if (delta != -capacity) return denied;
    await settled('ledger_entries');
    final entries = await (db.select(db.ledgerEntries)..where((t) => t.profileId.equals(profileId))).get();
    final balance = balances(entries, profileId)[Currency.jar] ?? 0;
    if (balance < capacity) return denied;
    return null;
  }

  /// Completions further than two days from the household's today are forged
  /// or stale (FR-KID-03/SEC-1): one chore or routine may only be completed
  /// for its own day, with a little room for time-zone/offline lag.
  static const int _grantDateWindowDays = 2;

  /// Device-written positive/non-negative ledger entries must come from a
  /// real source (a completed chore/routine, with natural ids and the catalogue
  /// reward rules) or carry an adult actor/proof (manual adjustments, hearts,
  /// family grants). The Hub's own [write] path stays trusted (SPEC §8.4.4).
  Future<String?> _positiveLedgerError(DeviceIdentity device, Op op, Map<String, Object?> fields, int delta, Future<void> Function(String table) settled) async {
    final reason = fields['reason'];
    final currency = fields['currency'];
    if (currency is! String || !_ledgerCurrencies.contains(currency)) return 'ledger_grant_invalid';
    if (reason == LedgerReason.chore) return _choreGrantError(op, fields, delta, settled);
    if (reason == LedgerReason.routine) return _routineGrantError(op, fields, delta, settled);
    if (reason == LedgerReason.undo || reason == LedgerReason.redeem || reason == LedgerReason.jarReveal) return 'ledger_grant_invalid';
    if (!await _isAdultActor(device, op, fields, settled)) return 'acl:approval_requires_adult';
    return null;
  }

  /// An instance may be completed only for a day near the household's today.
  Future<bool> _grantDateAllowed(LocalDate date) async {
    final h = await db.select(db.households).getSingleOrNull();
    final now = DateTime.fromMillisecondsSinceEpoch(_wallNowMs());
    final today = HouseholdTime.named(h?.timezone, clock: () => now).today();
    final diff = date.daysUntil(today);
    return diff >= -_grantDateWindowDays && diff <= _grantDateWindowDays;
  }

  static int _intOf(Object? v, int fallback) => v is int ? v : (v is num ? v.toInt() : (v is String ? (int.tryParse(v) ?? fallback) : fallback));

  static _ChoreTerms _termsOf({required bool adult, required int stars, required int jar, required bool sticker, required bool needsApproval}) =>
      (stars: adult ? 0 : (stars < 0 ? 0 : stars), jar: adult ? 0 : (jar < 0 ? 0 : jar), sticker: !adult && sticker, needsApproval: needsApproval);

  static bool _termsEqual(_ChoreTerms a, _ChoreTerms b) => a.stars == b.stars && a.jar == b.jar && a.sticker == b.sticker && a.needsApproval == b.needsApproval;

  static bool _sameRewardTerm(String key, Object? current, Object? supplied) {
    if (current == null || supplied == null) return current == null && supplied == null;
    if (key == 'reward_sticker' || key == 'reward_needs_approval') return _truthy(current) == _truthy(supplied);
    return current == supplied;
  }

  static bool _matchesAssignee(List<String> assignees, String? profileId) {
    if (assignees.isEmpty) return profileId == null;
    return profileId != null && assignees.contains(profileId);
  }

  /// Every historical version of [choreId] from the op log plus the current
  /// row. A grant may match any version that existed (SEC-1/FR-KID-03): a
  /// child may finish a 5-star chore offline while a grown-up edits it to 3
  /// stars, and the completion keeps its frozen terms.
  Future<List<_ChoreVersion>> _choreVersions(String choreId) async {
    final versions = <_ChoreVersion>[];
    final state = <String, Object?>{
      'stars': 1,
      'jar': 1,
      'sticker': true,
      'needs_approval': false,
      'adult': false,
      'active': true,
      'deleted': false,
      'assignees': '[]',
    };
    void add() {
      final terms = _termsOf(
        adult: _truthy(state['adult']),
        stars: _intOf(state['stars'], 1),
        jar: _intOf(state['jar'], 1),
        sticker: _truthy(state['sticker']),
        needsApproval: _truthy(state['needs_approval']),
      );
      versions.add((
        terms: terms,
        active: _truthy(state['active']),
        deleted: _truthy(state['deleted']),
        assignees: decodeStringList(state['assignees'] is String ? state['assignees']! as String : null),
      ));
    }

    final rows = await db.customSelect(
      "SELECT op_json FROM op_log WHERE tbl = 'chores' AND row_id = ? ORDER BY seq ASC",
      variables: [Variable<String>(choreId)],
      readsFrom: {db.opLog},
    ).get();
    for (final r in rows) {
      try {
        final op = Op.fromJson(jsonDecode(r.read<String>('op_json')) as Map<String, Object?>);
        if (op.kind == OpKind.delete) {
          state['deleted'] = true;
        } else {
          for (final e in op.fields.entries) {
            if (e.key != 'id' && e.key != 'sync_clock' && e.key != 'sync_hlc' && e.key != 'sync_seq') state[e.key] = e.value;
          }
        }
        add();
      } on Object {
        // Ignore a malformed historical op; the current row still counts.
      }
    }
    final current = await (db.select(db.chores)..where((t) => t.id.equals(choreId))).getSingleOrNull();
    if (current != null) versions.add(_versionOfChore(current));
    return versions;
  }

  _ChoreVersion _versionOfChore(Chore current) => (
        terms: _termsOf(adult: current.adult, stars: current.stars, jar: current.jar, sticker: current.sticker, needsApproval: current.needsApproval),
        active: current.active,
        deleted: current.deleted,
        assignees: decodeStringList(current.assignees),
      );

  /// Legacy completions without frozen terms may only grant the chore's
  /// current definition, never an older historical version (SEC-1: otherwise
  /// a child could claim a previous higher reward or skip approval).
  Future<List<_ChoreVersion>> _currentChoreVersions(String choreId) async {
    final current = await (db.select(db.chores)..where((t) => t.id.equals(choreId))).getSingleOrNull();
    return [if (current != null) _versionOfChore(current)];
  }

  /// The routine row as it stood by the end of [date] (household-local),
  /// reconstructed from its op history. A routine created later, or one
  /// deactivated/deleted on or before that date, is not active for a run on
  /// it; without any logged ops (legacy/imported rows), the current row is
  /// used.
  Future<_RoutineVersion?> _routineVersionOn(String routineId, LocalDate date) async {
    final rows = await db.customSelect(
      "SELECT op_json, received_ms FROM op_log WHERE tbl = 'routines' AND row_id = ? ORDER BY seq ASC",
      variables: [Variable<String>(routineId)],
      readsFrom: {db.opLog},
    ).get();
    if (rows.isEmpty) {
      final current = await (db.select(db.routines)..where((t) => t.id.equals(routineId))).getSingleOrNull();
      return current == null ? null : _versionOfRoutine(current);
    }
    final household = await db.select(db.households).getSingleOrNull();
    final cutoff = HouseholdTime.named(household?.timezone).startOfDayMs(date.addDays(1));
    final state = <String, Object?>{
      'active': true,
      'deleted': false,
      'kind': 'custom',
      'profile_ids': '[]',
      'steps': '[]',
      'rrule': 'FREQ=DAILY',
      'anchor_date': null,
    };
    var seen = false;
    for (final r in rows) {
      if (r.read<int>('received_ms') >= cutoff) continue;
      try {
        final decoded = jsonDecode(r.read<String>('op_json'));
        if (decoded is! Map) continue;
        final op = Op.fromJson(Map<String, Object?>.from(decoded));
        seen = true;
        if (op.kind == OpKind.delete) {
          state['deleted'] = true;
        } else {
          for (final e in op.fields.entries) {
            if (e.key != 'id' && e.key != 'sync_clock' && e.key != 'sync_hlc' && e.key != 'sync_seq') state[e.key] = e.value;
          }
        }
      } on Object {
        // Ignore a malformed historical op.
      }
    }
    if (!seen) return null;
    return (
      active: _truthy(state['active']),
      deleted: _truthy(state['deleted']),
      kind: state['kind'] is String ? state['kind']! as String : 'custom',
      profileIds: decodeStringList(state['profile_ids'] is String ? state['profile_ids']! as String : null),
      steps: state['steps'] is String ? state['steps']! as String : '[]',
      rrule: state['rrule'] is String ? state['rrule']! as String : 'FREQ=DAILY',
      anchorDate: state['anchor_date'] is String ? state['anchor_date']! as String : null,
    );
  }

  _RoutineVersion _versionOfRoutine(Routine current) => (
        active: current.active,
        deleted: current.deleted,
        kind: current.kind,
        profileIds: decodeStringList(current.profileIds),
        steps: current.steps,
        rrule: current.rrule,
        anchorDate: current.anchorDate,
      );

  /// Validates a routine run's assignment, steps, schedule and routine version
  /// active on its date (FR-KID-07, SEC-1). Routine grants and device-written
  /// done runs both call this so forged runs cannot mint stars.
  Future<String?> _routineRunValidityError({
    required String routineId,
    required LocalDate date,
    required String profileId,
    required String doneSteps,
    required Future<void> Function(String table) settled,
    required bool forGrant,
  }) async {
    const invalid = 'ledger_grant_invalid';
    await settled('profiles');
    final profile = await (db.select(db.profiles)..where((t) => t.id.equals(profileId))).getSingleOrNull();
    if (profile == null || profile.deleted || profile.archived || profile.role != ProfileRole.child) return invalid;
    await settled('routines');
    final version = await _routineVersionOn(routineId, date);
    if (version == null || version.deleted) return invalid;
    final isBoard = BoardKind.parse(version.kind) != null;
    if (forGrant && isBoard) return invalid;
    if (!isBoard && !version.active) return invalid;
    if (version.profileIds.isNotEmpty && !version.profileIds.contains(profileId)) return invalid;
    if (!isBoard && !isDueOn(version.rrule, scheduleAnchor(version.anchorDate), date)) return invalid;
    final done = decodeStringList(doneSteps);
    final stepIds = {for (final s in decodeSteps(version.steps)) s.id};
    if (done.isEmpty || done.any((step) => !stepIds.contains(step))) return invalid;
    return null;
  }

  /// A second device recording the same completion sends the same natural
  /// revision id with the same grant; accept it and let insert-only
  /// convergence keep the first writer (AGENTS.md rules 4–5).
  Future<bool> _duplicateGrant(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    await settled('ledger_entries');
    final existing = await store.readRow('ledger_entries', op.rowId);
    if (existing == null || _truthy(existing['deleted'])) return false;
    return existing['ref_table'] == fields['ref_table'] &&
        existing['ref_id'] == fields['ref_id'] &&
        existing['currency'] == fields['currency'] &&
        existing['profile_id'] == fields['profile_id'] &&
        existing['delta'] == fields['delta'] &&
        existing['reason'] == fields['reason'];
  }

  /// A [chore_instances] completion may not carry forged frozen reward terms;
  /// any supplied terms must be a real version of the chore for this
  /// assignee. Its date must be near today.
  Future<String?> _choreInstanceError(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    await settled('chores');
    await settled('chore_instances');
    final existing = await store.readRow('chore_instances', op.rowId);
    final merged = <String, Object?>{...?existing, ...fields};
    final status = merged['status'];
    if ((status == ChoreStatus.done || status == ChoreStatus.approved) && fields.containsKey('date')) {
      final date = LocalDate.tryParse(merged['date'] is String ? merged['date']! as String : null);
      if (date == null || !await _grantDateAllowed(date)) return 'ledger_grant_invalid';
    }
    const rewardKeys = {'reward_stars', 'reward_jar', 'reward_sticker', 'reward_needs_approval'};
    final suppliedRewardKeys = [for (final key in fields.keys) if (rewardKeys.contains(key)) key];
    if (suppliedRewardKeys.isEmpty) return null;
    if (existing != null) {
      final currentStatus = existing['status'];
      final completed = currentStatus == ChoreStatus.done || currentStatus == ChoreStatus.approved;
      final nextStatus = fields['status'];
      final leavesComplete = nextStatus is String && nextStatus != ChoreStatus.done && nextStatus != ChoreStatus.approved;
      final frozen = existing['reward_stars'] != null || existing['reward_jar'] != null || existing['reward_sticker'] != null || existing['reward_needs_approval'] != null;
      if (completed && frozen && !leavesComplete) {
        // Once a completion has frozen its reward terms, an in-place update
        // may not clear or rewrite them: otherwise a kid can erase the freeze
        // while staying done/approved and a later approval uses the edited
        // chore's terms. Leaving complete (undo) is handled by
        // _choreLeaveCompleteError, which enforces ledger reversal or adult.
        for (final key in suppliedRewardKeys) {
          if (!_sameRewardTerm(key, existing[key], fields[key])) return 'ledger_grant_invalid';
        }
      }
    }
    final anyNonNull = fields['reward_stars'] != null || fields['reward_jar'] != null || fields['reward_sticker'] != null || fields['reward_needs_approval'] != null;
    if (!anyNonNull) return null;
    final choreId = merged['chore_id'];
    if (choreId is! String || choreId.isEmpty) return 'ledger_grant_invalid';
    final profileId = merged['profile_id'] is String ? merged['profile_id']! as String : null;
    final supplied = (
      stars: _intOf(merged['reward_stars'], 0),
      jar: _intOf(merged['reward_jar'], 0),
      sticker: _truthy(merged['reward_sticker']),
      needsApproval: _truthy(merged['reward_needs_approval']),
    );
    final versions = await _choreVersions(choreId);
    final matched = versions.any((v) => !v.deleted && v.active && _matchesAssignee(v.assignees, profileId) && _termsEqual(v.terms, supplied));
    return matched ? null : 'ledger_grant_invalid';
  }

  Future<String?> _routineRunError(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    await settled('routine_runs');
    final existing = await store.readRow('routine_runs', op.rowId);
    final merged = <String, Object?>{...?existing, ...fields};
    if (merged['status'] != 'done') return null;
    const invalid = 'ledger_grant_invalid';
    final date = LocalDate.tryParse(merged['date'] is String ? merged['date']! as String : null);
    if (date == null || !await _grantDateAllowed(date)) return invalid;
    final routineId = merged['routine_id'] is String ? merged['routine_id']! as String : null;
    final profileId = merged['profile_id'] is String ? merged['profile_id']! as String : null;
    if (routineId == null || routineId.isEmpty || profileId == null || profileId.isEmpty) return invalid;
    if (op.rowId != routineRunId(routineId, date, profileId)) return invalid;
    final doneSteps = merged['done_steps'] is String ? merged['done_steps']! as String : '[]';
    return _routineRunValidityError(routineId: routineId, date: date, profileId: profileId, doneSteps: doneSteps, settled: settled, forGrant: false);
  }

  /// An approval must not commit if a paired chore grant in the same batch
  /// would be refused (FR-KID-03/SEC-1): validate the approval's date and the
  /// later grant ops against the frozen instance terms before accepting it.
  Future<String?> _choreApprovalGrantError(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled, List<_LaterOp> later) async {
    if (fields['status'] != ChoreStatus.approved) return null;
    await settled('chore_instances');
    final existing = await store.readRow('chore_instances', op.rowId);
    if (existing == null || existing['status'] == ChoreStatus.approved) return null;
    final date = LocalDate.tryParse(existing['date'] is String ? existing['date']! as String : null);
    if (date == null || !await _grantDateAllowed(date)) return 'ledger_grant_invalid';
    for (final entry in later) {
      final candidate = entry.op;
      if (candidate.table != 'ledger_entries' || candidate.kind != OpKind.insertOnly) continue;
      final cf = _normalizeOpFields(candidate);
      if (cf == null) {
        final raw = candidate.fields;
        if (raw['reason'] == LedgerReason.chore && raw['ref_table'] == 'chore_instances' && raw['ref_id'] == op.rowId) {
          return 'ledger_grant_invalid';
        }
        continue;
      }
      if (cf['reason'] != LedgerReason.chore || cf['ref_table'] != 'chore_instances' || cf['ref_id'] != op.rowId) continue;
      final delta = cf['delta'];
      if (delta is! int || delta <= 0) continue;
      // A paired grant that will be rejected or skipped as a duplicate op id
      // is not a grant the approval can rely on.
      if (!entry.applies) return 'ledger_grant_invalid';
      final invalid = await _choreGrantError(candidate, cf, delta, settled, approving: true);
      if (invalid != null) return invalid;
    }
    return null;
  }

  /// Moving a chore instance out of done/approved while its net grant is still
  /// positive needs the matching same-window reversal in the same batch (or an
  /// adult): a late queued undo must not reset the chore but keep the stars
  /// (FR-KID-03, SEC-1).
  Future<String?> _choreLeaveCompleteError(DeviceIdentity device, Op op, Map<String, Object?> fields, Future<void> Function(String table) settled, List<_LaterOp> later) async {
    if (!fields.containsKey('status')) return null;
    final next = fields['status'];
    if (next == ChoreStatus.done || next == ChoreStatus.approved) return null;
    await settled('chore_instances');
    final existing = await store.readRow('chore_instances', op.rowId);
    if (existing == null) return null;
    final current = existing['status'];
    if (current != ChoreStatus.done && current != ChoreStatus.approved) return null;
    await settled('ledger_entries');
    final rows = await (db.select(db.ledgerEntries)..where((t) => t.refTable.equals('chore_instances') & t.refId.equals(op.rowId))).get();
    final net = <(String?, String), int>{};
    for (final e in rows) {
      if (e.deleted) continue;
      final key = (e.profileId, e.currency);
      net[key] = (net[key] ?? 0) + e.delta;
    }
    final positive = [for (final e in net.entries) if (e.value > 0) e];
    if (positive.isEmpty) return null;
    if (await _isAdultActor(device, op, fields, settled)) return null;
    for (final entry in positive) {
      final (pid, currency) = entry.key;
      final delta = entry.value;
      var matched = false;
      for (final laterOp in later) {
        final candidate = laterOp.op;
        if (!laterOp.applies) continue;
        if (candidate.table != 'ledger_entries' || candidate.kind != OpKind.insertOnly) continue;
        final cf = _normalizeOpFields(candidate);
        if (cf == null) continue;
        if (cf['reason'] != LedgerReason.undo || cf['ref_table'] != 'chore_instances' || cf['ref_id'] != op.rowId || cf['currency'] != currency || cf['profile_id'] != pid || cf['delta'] != -delta) {
          continue;
        }
        if (await _matchesGrant(device, candidate, cf, -delta, settled)) {
          matched = true;
          break;
        }
      }
      if (!matched) return 'acl:approval_requires_adult';
    }
    return null;
  }

  Future<String?> _choreGrantError(Op op, Map<String, Object?> fields, int delta, Future<void> Function(String table) settled, {bool approving = false}) async {
    final refTable = fields['ref_table'];
    final refId = fields['ref_id'];
    final currency = fields['currency'];
    final profileId = fields['profile_id'];
    final atMs = fields['at_ms'];
    if (refTable != 'chore_instances' || refId is! String || refId.isEmpty) return 'ledger_grant_invalid';
    if (profileId != null && profileId is! String) return 'ledger_grant_invalid';
    if (atMs is! int || atMs <= 0) return 'ledger_grant_invalid';
    final table = refTable as String;
    final id = refId;
    final cur = currency as String;
    await settled('chores');
    await settled('chore_instances');
    await settled('ledger_entries');
    if (await _duplicateGrant(op, fields, settled)) return null;
    final inst = await (db.select(db.choreInstances)..where((t) => t.id.equals(refId))).getSingleOrNull();
    if (inst == null || inst.deleted) return 'ledger_grant_invalid';
    final date = LocalDate.tryParse(inst.date);
    if (date == null || inst.choreId.isEmpty) return 'ledger_grant_invalid';
    if (!await _grantDateAllowed(date)) return 'ledger_grant_invalid';
    if (refId != choreInstanceId(inst.choreId, date, inst.profileId)) return 'ledger_grant_invalid';
    final status = approving ? ChoreStatus.approved : inst.status;
    if (status != ChoreStatus.approved && status != ChoreStatus.done) return 'ledger_grant_invalid';
    final completedBy = inst.completedBy;
    if (completedBy != null && completedBy.isNotEmpty && inst.profileId != null && completedBy != inst.profileId) return 'ledger_grant_invalid';
    final doer = completedBy != null && completedBy.isNotEmpty ? completedBy : inst.profileId;
    final frozenPresent = inst.rewardStars != null || inst.rewardJar != null || inst.rewardSticker != null || inst.rewardNeedsApproval != null;
    final frozen = frozenPresent
        ? (
            stars: inst.rewardStars ?? 0,
            jar: inst.rewardJar ?? 0,
            sticker: inst.rewardSticker ?? false,
            needsApproval: inst.rewardNeedsApproval ?? false,
          )
        : null;
    final versions = frozen == null ? await _currentChoreVersions(inst.choreId) : await _choreVersions(inst.choreId);
    final candidates = [
      for (final v in versions)
        if (!v.deleted &&
            v.active &&
            _matchesAssignee(v.assignees, inst.profileId) &&
            (status != ChoreStatus.done || !(frozen?.needsApproval ?? v.terms.needsApproval)) &&
            (frozen == null || _termsEqual(v.terms, frozen)))
          v.terms,
    ];
    if (candidates.isEmpty) return 'ledger_grant_invalid';
    var matches = false;
    if (currency == Currency.family && profileId == null && delta == 1) {
      matches = true;
    } else if (doer != null && profileId == doer) {
      for (final t in candidates) {
        if (currency == Currency.star && t.stars > 0 && delta == t.stars) matches = true;
        if (currency == Currency.jar && t.jar > 0 && delta == t.jar) matches = true;
        if (currency == Currency.sticker && t.sticker && delta == 1) matches = true;
      }
    }
    if (!matches) return 'ledger_grant_invalid';
    final existing = await (db.select(db.ledgerEntries)..where((t) => t.refTable.equals(table) & t.refId.equals(id) & t.currency.equals(cur))).get();
    // A legacy delta-less row (stored delta 0) is not a grant or reversal:
    // counting it would shift the natural revision and block the real grant.
    final active = existing.where((e) => !e.deleted && e.delta != 0).toList();
    final net = active.fold<int>(0, (a, e) => a + e.delta);
    if (net > 0) return 'ledger_grant_invalid';
    if (op.rowId != grantLedgerId(table, id, cur, active.length)) return 'ledger_grant_invalid';
    return null;
  }

  Future<String?> _routineGrantError(Op op, Map<String, Object?> fields, int delta, Future<void> Function(String table) settled) async {
    final refTable = fields['ref_table'];
    final refId = fields['ref_id'];
    final currency = fields['currency'];
    final profileId = fields['profile_id'];
    final atMs = fields['at_ms'];
    if (refTable != 'routine_runs' || refId is! String || refId.isEmpty) return 'ledger_grant_invalid';
    if (profileId != null && profileId is! String) return 'ledger_grant_invalid';
    if (atMs is! int || atMs <= 0) return 'ledger_grant_invalid';
    final table = refTable as String;
    final id = refId;
    final cur = currency as String;
    await settled('routines');
    await settled('routine_runs');
    await settled('ledger_entries');
    if (await _duplicateGrant(op, fields, settled)) return null;
    final run = await (db.select(db.routineRuns)..where((t) => t.id.equals(refId))).getSingleOrNull();
    if (run == null || run.deleted || run.status != 'done' || run.routineId.isEmpty) return 'ledger_grant_invalid';
    final date = LocalDate.tryParse(run.date);
    if (date == null) return 'ledger_grant_invalid';
    if (!await _grantDateAllowed(date)) return 'ledger_grant_invalid';
    if (refId != routineRunId(run.routineId, date, run.profileId)) return 'ledger_grant_invalid';
    final runProfileId = run.profileId;
    if (runProfileId == null || runProfileId.isEmpty) return 'ledger_grant_invalid';
    final runError = await _routineRunValidityError(
      routineId: run.routineId,
      date: date,
      profileId: runProfileId,
      doneSteps: run.doneSteps,
      settled: settled,
      forGrant: true,
    );
    if (runError != null) return runError;
    var matches = false;
    if (currency == Currency.star && profileId == runProfileId && delta == 1) matches = true;
    if (currency == Currency.family && profileId == null && delta == 1) matches = true;
    if (!matches) return 'ledger_grant_invalid';
    final existing = await (db.select(db.ledgerEntries)..where((t) => t.refTable.equals(table) & t.refId.equals(id) & t.currency.equals(cur))).get();
    // See _choreGrantError: zero-delta legacy poison rows are not revisions.
    final active = existing.where((e) => !e.deleted && e.delta != 0).toList();
    final net = active.fold<int>(0, (a, e) => a + e.delta);
    if (net > 0) return 'ledger_grant_invalid';
    if (op.rowId != grantLedgerId(table, id, cur, active.length)) return 'ledger_grant_invalid';
    return null;
  }

  /// Whether a ledger entry takes away what only a grown-up may take. Undoing
  /// and redeeming are exempt only when they match a real grant or an approved
  /// redemption on the Hub (SPEC FR-KID-13/14); a kid opens her own jar, as
  /// often as it is full.
  Future<bool> _takesTooMuch(DeviceIdentity device, Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    final delta = fields['delta'];
    if (!fields.containsKey('delta') || delta == null) return true;
    if (delta is! int) return true;
    if (delta >= 0) return false;
    final reason = fields['reason'];
    if (reason == LedgerReason.undo) return !await _matchesGrant(device, op, fields, delta, settled);
    if (reason == LedgerReason.redeem) return !await _matchesApprovedRedemption(op, fields, delta, settled);
    final kid = fields['profile_id'];
    if (reason != LedgerReason.jarReveal || fields['currency'] != Currency.jar || kid is! String) return true;
    await settled('ledger_entries');
    final entries = await (db.select(db.ledgerEntries)..where((t) => t.profileId.equals(kid))).get();
    return (balances(entries, kid)[Currency.jar] ?? 0) + delta < 0;
  }

  /// An undo must exactly reverse the current grant row for the same
  /// ref/profile/currency, on the same device that wrote that grant, within
  /// the app's 30-second undo window measured both between the grant and the
  /// undo (`op.hlc` and `at_ms`, so an offline-queued grant and undo arrive
  /// together) and between Hub receipt of the grant and this undo: client
  /// clocks can be forged backwards, but op_log.received_ms cannot. An exact
  /// matching reversal may be a family-jar grant (the same completion added
  /// it) or a kid's own grant; sibling grants, undos without a matching grant
  /// origin (imports/other devices) and forged/stale reversals are not
  /// exempt: taking from a sibling or the family pool any other way needs an
  /// adult (SEC-1, FR-KID-13/14).
  Future<bool> _matchesGrant(DeviceIdentity device, Op op, Map<String, Object?> fields, int delta, Future<void> Function(String table) settled) async {
    final refTable = fields['ref_table'];
    final refId = fields['ref_id'];
    final currency = fields['currency'];
    final profileId = fields['profile_id'];
    final atMs = fields['at_ms'];
    if (refTable is! String || refTable.isEmpty || refId is! String || refId.isEmpty || currency is! String || currency.isEmpty) return false;
    if (currency == Currency.family) {
      // The family pool has no profile: only the exact null-profile grant
      // reversal is allowed, never a profile entry slotted into the pool.
      if (profileId != null) return false;
    } else if (profileId is! String || profileId.isEmpty) {
      return false;
    }
    if (atMs is! int || atMs <= 0) return false;
    final opHlc = Hlc.tryParse(op.hlc);
    if (opHlc == null) return false;
    const windowMs = 30 * 1000;
    await settled('ledger_entries');
    final rows = await (db.select(db.ledgerEntries)..where((t) => t.refTable.equals(refTable) & t.refId.equals(refId))).get();
    final cycle = [for (final e in rows) if (!e.deleted && e.currency == currency && e.delta != 0) e];
    if (cycle.isEmpty) return false;
    final revision = cycle.length;
    if (op.rowId != grantLedgerId(refTable, refId, currency, revision)) return false;
    final grantId = grantLedgerId(refTable, refId, currency, revision - 1);
    final grant = rows.where((e) => e.id == grantId).firstOrNull;
    if (grant == null || grant.deleted || grant.profileId != profileId || grant.currency != currency) return false;
    if (grant.delta <= 0 || delta != -grant.delta) return false;
    if (grant.reason == LedgerReason.redeem || grant.reason == LedgerReason.undo || grant.reason == LedgerReason.jarReveal) return false;
    var net = 0;
    for (final e in rows) {
      if (!e.deleted && e.profileId == profileId && e.currency == currency) net += e.delta;
    }
    if (net != grant.delta) return false;
    final grantHlc = Hlc.tryParse(grant.syncHlc);
    if (grantHlc == null) return false;
    final hlcDiff = opHlc.millis - grantHlc.millis;
    if (hlcDiff < 0 || hlcDiff > windowMs) return false;
    final atDiff = atMs - grant.atMs;
    if (atDiff < 0 || atDiff > windowMs) return false;
    final origin = await _grantOrigin(grantId);
    if (origin.deviceId != device.deviceId || origin.receivedMs == null) return false;
    final hubAge = _wallNowMs() - origin.receivedMs!;
    if (hubAge.abs() > windowMs) return false;
    return true;
  }

  /// The paired device that originally wrote the grant row and when the Hub
  /// accepted it (Hub imports have origin `hub` and are never trusted as
  /// undoable without an adult).
  Future<({String? deviceId, int? receivedMs})> _grantOrigin(String grantId) async {
    final rows = await db.customSelect(
      "SELECT device_id, received_ms FROM op_log WHERE tbl = 'ledger_entries' AND row_id = ? ORDER BY seq ASC LIMIT 1",
      variables: [Variable<String>(grantId)],
      readsFrom: {db.opLog},
    ).get();
    if (rows.isEmpty) return (deviceId: null, receivedMs: null);
    return (deviceId: rows.first.read<String>('device_id'), receivedMs: rows.first.read<int>('received_ms'));
  }

  /// A redeem debit must match the frozen terms of the approved redemption it
  /// references (cost, profile, natural row id, star currency): reward edits or
  /// deletions after approval must not invalidate an approved row, and a
  /// forged negative entry cannot bypass the adult gate.
  Future<bool> _matchesApprovedRedemption(Op op, Map<String, Object?> fields, int delta, Future<void> Function(String table) settled) async {
    final refTable = fields['ref_table'];
    final refId = fields['ref_id'];
    final currency = fields['currency'];
    final profileId = fields['profile_id'];
    if (refTable != 'redemptions' || refId is! String || refId.isEmpty) return false;
    if (currency != Currency.star || profileId is! String || profileId.isEmpty) return false;
    if (op.rowId != stableId('redeem', [refId])) return false;
    await settled('redemptions');
    await settled('ledger_entries');
    final r = await (db.select(db.redemptions)..where((t) => t.id.equals(refId))).getSingleOrNull();
    if (r == null || r.deleted || r.status != RedemptionStatus.approved) return false;
    if (r.cost <= 0 || delta != -r.cost) return false;
    if (r.profileId == null || r.profileId != profileId) return false;
    if (r.rewardId.isEmpty) return false;
    // One approved redemption is debited once (its natural ledger row is
    // stableId('redeem', [refId])); a second row for the same redemption is
    // not exempt from the adult gate.
    final existing = await (db.select(db.ledgerEntries)
          ..where((t) => t.refTable.equals('redemptions') & t.refId.equals(refId) & t.reason.equals(LedgerReason.redeem)))
        .get();
    if (existing.any((e) => !e.deleted)) return false;
    // Stars must actually cover the cost when the debit is applied.
    final entries = await (db.select(db.ledgerEntries)..where((t) => t.profileId.equals(profileId))).get();
    if ((balances(entries, profileId)[Currency.star] ?? 0) < r.cost) return false;
    return true;
  }

  Future<bool> _isAdultActor(DeviceIdentity device, Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    if (!DeviceRole.isValid(device.role)) return false;
    if (device.role == DeviceRole.kidRoom || device.role == DeviceRole.custom) return false;
    final profileId = op.actorProfileId;
    if (device.admin && profileId == null) return true; // admin tooling
    bool bootstrapAllowed() => op.table == 'profiles' && op.kind == OpKind.upsert && fields['deleted'] != true && fields['archived'] != true;
    if (profileId == null) {
      // First-run bootstrap: the very first profile can be created by anyone
      // (the app has no adult to name as actor yet), but deletes/tombstones/
      // archival never get the bootstrap exemption. Explicit `deleted: false`/
      // `archived: false` flags are ordinary upsert payloads.
      if (!bootstrapAllowed()) return false;
      await settled('profiles');
      return await db.profiles.count().getSingle() == 0;
    }
    await settled('profiles');
    final p = await (db.select(db.profiles)..where((t) => t.id.equals(profileId))).getSingleOrNull();
    if (p == null) {
      // First-run bootstrap: the very first profile can be created by anyone,
      // but deletes/tombstones/archival and any other gated table never get
      // the bootstrap exemption.
      if (!bootstrapAllowed()) return false;
      final count = await db.profiles.count().getSingle();
      return count == 0;
    }
    if (p.deleted || p.archived || (p.role != ProfileRole.adult && p.role != ProfileRole.caregiver)) return false;
    if (device.admin) return true;
    final key = proofKey;
    if (key == null) return true; // unit kernels without proofs
    // A paired non-admin device must present a Hub-minted proof bound to its
    // own device id and this adult profile (SEC-1): the client-supplied actor
    // string alone is not authority.
    final now = _wallNowMs();
    if (AdultProof.verify(key, op.actorProof, deviceId: device.deviceId, profileId: profileId, nowMs: now) != null) return true;
    // The one open-grown-up-mode case verified from Hub state, never from a
    // client-writable column: a household with no adult PIN configured, where
    // grown-up mode is open by design on non-restricted displays (kitchen,
    // entry, personal; `grownUpOpenProvider`) and /api/auth/unlock cannot
    // mint a PIN proof. Restricted kid-room/custom displays already returned
    // false above and still need a Hub-minted proof, and a household with an
    // active adult PIN requires one on every role.
    if (await _noAdultPinConfigured()) return true;
    return false;
  }

  /// Definition writes on `chores`, `rewards` and `routines` need an adult
  /// actor/proof whenever an active adult PIN exists. A PIN-less household is
  /// open by design (`_noAdultPinConfigured`), and a First–Then/Choice board
  /// row is still written without a PIN (FR-KID-09/10): it is never active
  /// and its runs can never earn a grant.
  Future<bool> _definitionNeedsAdult(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    if (await _noAdultPinConfigured()) return false;
    if (op.table == 'routines' && await _isBoardRoutineWrite(op, fields, settled)) return false;
    return true;
  }

  /// Whether [op] writes the stable board row of an existing profile and
  /// keeps it board-shaped (`kind` first_then/choice, `active` false, not a
  /// delete/tombstone or resurrection). Such rows are the one routine write
  /// a locked display may still make (SPEC FR-KID-09/10).
  Future<bool> _isBoardRoutineWrite(Op op, Map<String, Object?> fields, Future<void> Function(String table) settled) async {
    // A delete or tombstone/resurrection of a board is always a grown-up
    // "put away" action.
    if (op.kind != OpKind.upsert || fields['deleted'] == true) return false;
    await settled('routines');
    final existing = await store.readRow('routines', op.rowId);
    if (existing != null && _truthy(existing['deleted'])) return false;
    final merged = <String, Object?>{...?existing, ...fields};
    final kind = merged['kind'];
    if (kind is! String || BoardKind.parse(kind) == null) return false;
    if (existing == null) {
      if (fields['active'] != false) return false;
    } else if (_truthy(fields.containsKey('active') ? fields['active'] : existing['active'])) {
      return false;
    }
    final rows = await (db.selectOnly(db.profiles)..addColumns([db.profiles.id])).get();
    return rows.any((r) => kidBoardId(r.read(db.profiles.id)!) == op.rowId);
  }

  Future<bool> _noAdultPinConfigured() async {
    final rows = await (db.select(db.profiles)..where((p) => p.deleted.equals(false) & p.archived.equals(false))).get();
    return !rows.any((p) => (p.role == ProfileRole.adult || p.role == ProfileRole.caregiver) && p.pinHash != null && p.pinHash!.trim().isNotEmpty);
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
    final out = <String>{};
    // A logical batch can hold more ids than one statement's bind limit.
    for (var i = 0; i < ops.length; i += _partSize) {
      final ids = [for (final op in ops.sublist(i, math.min(i + _partSize, ops.length))) op.id];
      final rows =
          await (db.selectOnly(db.opLog)
                ..addColumns([id])
                ..where(id.isIn(ids)))
              .get();
      out.addAll([for (final r in rows) r.read(id)!]);
    }
    return out;
  }

  /// Logs [ops] in order and applies them, in a handful of statements however
  /// many they are (AGENTS.md rule 11). Call it inside a transaction: the
  /// sequence numbers are the next free ones only as long as nobody else writes.
  Future<List<SeqOp>> _append(List<Op> ops, DeviceIdentity origin) async {
    final now = _wallNowMs();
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
    // The log keeps the newest weather report only (SPEC §8.4.6): one is
    // about 34 KB and comes up to 144 times a day, so thirty days of them
    // outweighed the family's data in the log and in every backup, and a
    // device that was away received each one. Only prune when this op wins
    // every column of the current row: an older restore/import op that loses
    // LWW must not delete the newer log rows it did not supersede.
    final prune = <int>{};
    for (var i = 0; i < out.length; i++) {
      final op = out[i].op;
      if (_replacesOlder(op) && await _supersedesCurrent(op)) prune.add(i);
    }
    await db.batch((b) {
      b.insertAll(db.opLog, [for (final o in out) entry(o.op, seq: Value(o.seq))]);
      for (var i = 0; i < out.length; i++) {
        if (!prune.contains(i)) continue;
        final SeqOp(:seq, :op) = out[i];
        b.deleteWhere(db.opLog, (t) => t.tbl.equals(op.table) & t.rowId.equals(op.rowId) & t.seq.isSmallerThanValue(seq));
      }
    });
    final seqs = {for (final o in out) o.op: o.seq};
    await store.applyOpsBulk(ops, seqOf: (op) => seqs[op]!);
    return out;
  }

  /// Whether [op]'s HLC beats every current field clock on its row (or the
  /// row is absent), so pruning older log rows for it cannot drop newer state.
  Future<bool> _supersedesCurrent(Op op) async {
    final row = await store.readRow(op.table, op.rowId);
    if (row == null) return true;
    final clocks = decodeClock(row['sync_clock'] is String ? row['sync_clock']! as String : null);
    for (final column in store.columnsOf(op.table)) {
      if (!store.isDataColumn(op.table, column)) continue;
      final current = clocks[column];
      if (current != null && op.hlc.compareTo(current) <= 0) return false;
    }
    return true;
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

  /// Ops after [since] visible to [role], in sequence order. [OpsPage.skipped]
  /// counts malformed op_log rows skipped on this page (SEC-11).
  Future<OpsPage> opsSince(int since, {required String role, int limit = 1000}) async {
    final rows =
        await (db.select(db.opLog)
              ..where((t) => t.seq.isBiggerThanValue(since))
              ..orderBy([(t) => OrderingTerm.asc(t.seq)])
              ..limit(limit))
            .get();
    final out = <SeqOp>[];
    var skipped = 0;
    for (final r in rows) {
      if (!roleReceivesTable(role, r.tbl)) continue;
      // One corrupt op_log row must not wedge every device's catch-up: skip it
      // (pageEnd still advances the cursor past it) and keep the good rows.
      try {
        final decoded = jsonDecode(r.opJson);
        if (decoded is! Map) throw const FormatException('op_log op_json is not an object');
        final op = Op.fromJson(Map<String, Object?>.from(decoded));
        final visible = _opForRole(op, role);
        if (visible != null) out.add(SeqOp(r.seq, visible));
      } on Object catch (e) {
        skipped++;
        _log.warning('Skipping malformed op_log row ${r.seq}: $e');
      }
    }
    return OpsPage(out, skipped: skipped);
  }

  /// Highest seq among the next page (so cursors advance past filtered ops).
  Future<int?> pageEnd(int since, {int limit = 1000}) async {
    final row = await db
        .customSelect('SELECT MAX(seq) AS m FROM (SELECT seq FROM op_log WHERE seq > ? ORDER BY seq LIMIT ?)', variables: [Variable<int>(since), Variable<int>(limit)], readsFrom: {db.opLog})
        .getSingle();
    return row.readNullable<int>('m');
  }

  /// A role-scoped snapshot of every synced table (SPEC §8.4.6). [extend] runs
  /// inside the same transaction so an export can add consistent extra data
  /// (e.g. blob rows) from the same snapshot of the household.
  Future<Map<String, Object?>> snapshot(String role, {Future<void> Function(Map<String, Object?> out)? extend}) => db.transaction(() async {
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
    final out = <String, Object?>{'seq': seq, 'schema': kSchemaMajor, 'tables': tables};
    if (extend != null) await extend(out);
    return out;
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
  ///
  /// With [restore] (or `snapshot['restore'] == true`, which is how the Solo
  /// restore route asks for it) the backup's own per-field HLCs are kept, so
  /// anything changed on this Hub after the backup was taken still wins per
  /// field (SPEC §8.7/OPS-9), while fresh Solo setup rows that the backup does
  /// not have are removed. Referenced blobs (and, when [blobFileExists] is
  /// supplied, that their files are readable and verify) must exist before
  /// rows point at them.
  ///
  /// Verification, local/seed reads, clock validation/resume and all appends
  /// run in one transaction; listeners are notified only after it commits.
  Future<int> importSnapshot(Map<String, Object?> snapshot, {bool restore = false, FutureOr<bool> Function(String sha)? blobFileExists}) async {
    final isRestore = restore || snapshot['restore'] == true;
    final rawSchema = snapshot['schema'];
    if (rawSchema != null && rawSchema is! num) throw const FormatException('"schema" must be a number');
    if (isRestore && rawSchema is! num) throw const FormatException('"schema" must be a number');
    final schema = (rawSchema as num?)?.toInt() ?? kSchemaMajor;
    if (schema != kSchemaMajor) throw FormatException('schema $schema, this Hub speaks $kSchemaMajor');
    final rawTables = snapshot['tables'];
    if (rawTables != null && rawTables is! Map) throw const FormatException('"tables" must be a map');
    if (isRestore && rawTables is! Map) throw const FormatException('"tables" must be a map');
    final tables = rawTables is Map ? rawTables.cast<Object?, Object?>() : const <Object?, Object?>{};
    if (isRestore) {
      final hasRows = (rawTables as Map).entries.any((e) {
        final table = e.key;
        final rows = e.value;
        return table is String && table != 'devices' && store.isSynced(table) && rows is List && rows.any((r) => r is Map && r['id'] is String);
      });
      if (!hasRows) throw const FormatException('Restore has no family rows');
    }
    final out = <SeqOp>[];
    await db.transaction(() async {
      await _verifyReferencedBlobs(tables, blobFileExists: blobFileExists);
      if (isRestore) _validateImportedClocks(tables);
      final ops = isRestore ? await _restoreOps(tables) : _moveOps(tables);
      if (isRestore) {
        final limit = clock.wallNowMs() + clock.maxDriftMs;
        for (final op in ops) {
          final h = Hlc.tryParse(op.hlc);
          if (h == null || h.millis > limit) throw const FormatException('Backup has a clock in the future');
        }
      }
      out.addAll(await _writeWithin(ops, DeviceIdentity.hub));
      if (isRestore) {
        Hlc? newest;
        for (final op in out) {
          final h = Hlc.tryParse(op.op.hlc);
          if (h != null && (newest == null || h.compareTo(newest) > 0)) newest = h;
        }
        if (newest != null) clock.resume(newest);
      }
    });
    if (out.isNotEmpty) _emit(out, DeviceIdentity.hub);
    _log.info('${isRestore ? 'Restored' : 'Imported'} ${out.length} rows from another Hub');
    return out.length;
  }

  /// Rejects imported field/row clocks more than [HlcClock.maxDriftMs] ahead
  /// of the Hub's wall clock (OPS-9): a far-future backup would otherwise move
  /// the Hub's HLC and make later device edits silently lose LWW.
  void _validateImportedClocks(Map<Object?, Object?> tables) {
    final limit = clock.wallNowMs() + clock.maxDriftMs;
    void check(String? packed) {
      if (packed == null) return;
      final h = Hlc.tryParse(packed);
      if (h != null && h.millis > limit) throw const FormatException('Backup has a clock in the future');
    }

    for (final MapEntry(key: table, value: rows) in tables.entries) {
      if (table is! String || table == 'devices' || !store.isSynced(table) || rows is! List) continue;
      for (final raw in rows) {
        if (raw is! Map) continue;
        final row = raw.cast<Object?, Object?>();
        check(_validHlc(row['sync_hlc']));
        for (final hlc in _restoreClocks(table, row['sync_clock']).values) {
          check(hlc);
        }
      }
    }
  }

  /// Move semantics: stamp every row now so the moving household takes over.
  List<Op> _moveOps(Map<Object?, Object?> tables) {
    final ops = <Op>[];
    for (final MapEntry(key: table, value: rows) in tables.entries) {
      if (table is! String || table == 'devices' || !store.isSynced(table) || rows is! List) continue;
      final appendOnly = kSyncTables[table]?.appendOnly ?? false;
      for (final raw in rows) {
        if (raw is! Map) continue;
        final row = raw.cast<Object?, Object?>();
        final id = row['id'];
        if (id is! String) continue;
        final fields = <String, Object?>{
          for (final MapEntry(:key, :value) in row.entries)
            if (key is String && store.isDataColumn(table, key)) key: _importFieldValue(key, value),
        };
        if (fields.isEmpty) continue;
        // An export from before the column: the event is where its calendar says.
        if (table == 'events' && fields['remote_id'] != null) fields['remote_source_id'] ??= fields['source_id'];
        ops.add(Op(id: newId(), table: table, rowId: id, kind: appendOnly ? OpKind.insertOnly : OpKind.upsert, fields: fields, hlc: clock.tick().pack()));
      }
    }
    return ops;
  }

  static Object? _importFieldValue(String key, Object? value) => key == 'deleted' ? _truthy(value) : value;

  static bool _truthy(Object? v) => v == true || v == 1 || (v is num && v != 0) || v == 'true' || v == '1';

  static String _rowKey(String table, String id) => '$table\u0000$id';

  static Map<String, String> _restoreClocks(String table, Object? raw) {
    if (raw is! String || raw.isEmpty) return const {};
    final decoded = decodeClock(raw);
    final out = <String, String>{};
    for (final e in decoded.entries) {
      if (kSyncTables[table] == null || e.key == 'id' || e.key.startsWith('sync_')) continue;
      final h = Hlc.tryParse(e.value);
      if (h != null && h.millis >= 0 && h.counter >= 0 && h.counter <= Hlc.maxCounter && h.node.isNotEmpty) {
        out[e.key] = h.pack();
      }
    }
    return out;
  }

  static String? _validHlc(Object? raw) {
    if (raw is! String) return null;
    final h = Hlc.tryParse(raw);
    if (h == null || h.millis < 0 || h.counter < 0 || h.counter > Hlc.maxCounter || h.node.isEmpty) return null;
    return h.pack();
  }

  static String _hlcAfter(String packed) {
    final h = Hlc.parse(packed);
    return (h.counter >= Hlc.maxCounter ? Hlc(h.millis + 1, 0, h.node) : Hlc(h.millis, h.counter + 1, h.node)).pack();
  }

  static String? _newestClock(Iterable<String> values) {
    String? newest;
    for (final v in values) {
      if (Hlc.tryParse(v) == null) continue;
      if (newest == null || v.compareTo(newest) > 0) newest = v;
    }
    return newest;
  }

  static bool _sameClock(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  /// Seed rows of a freshly created Solo household (households and Hub boot
  /// defaults plus the onboarding placeholder profile). Written by the app's
  /// built-in Hub startup and kept in the Hub-local kv, never synced.
  Future<Map<String, Map<String, String>>> _seedClocks() async {
    final raw = await db.kvGet('solo.seedRows');
    if (raw == null || raw.isEmpty) return const {};
    final out = <String, Map<String, String>>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const {};
      for (final e in decoded) {
        if (e is! Map) continue;
        final table = e['table'];
        final id = e['id'];
        final clock = e['clock'];
        if (table is! String || id is! String || clock is! String || !store.isSynced(table) || table == 'devices') continue;
        final parsed = _restoreClocks(table, clock);
        if (parsed.isNotEmpty) out[_rowKey(table, id)] = parsed;
      }
    } on FormatException {
      return const {};
    }
    return out;
  }

  /// Restore semantics: replay the backup's fields at their exported HLCs so
  /// newer local writes win per field; seed rows from a fresh Solo setup do
  /// not block the backup; untouched Solo seed rows not in the backup go away.
  Future<List<Op>> _restoreOps(Map<Object?, Object?> tables) async {
    final seeds = await _seedClocks();
    final tablesToRead = <String>{
      for (final key in tables.keys)
        if (key is String && key != 'devices' && store.isSynced(key)) key,
      for (final key in seeds.keys) key.substring(0, key.indexOf('\u0000')),
    };
    final localRows = <String, Map<String, Object?>>{};
    final localClocks = <String, Map<String, String>>{};
    for (final table in tablesToRead) {
      for (final row in await store.readAll(table)) {
        final id = row['id'];
        if (id is! String) continue;
        final key = _rowKey(table, id);
        localRows[key] = row;
        localClocks[key] = decodeClock(row['sync_clock'] is String ? row['sync_clock']! as String : null);
      }
    }
    final snapshotIds = <String, Set<String>>{};
    for (final MapEntry(key: table, value: rows) in tables.entries) {
      if (table is! String || table == 'devices' || !store.isSynced(table) || rows is! List) continue;
      final ids = snapshotIds.putIfAbsent(table, () => <String>{});
      for (final raw in rows) {
        if (raw is Map && raw['id'] is String) ids.add(raw['id']! as String);
      }
    }

    final ops = <Op>[];
    for (final MapEntry(key: table, value: rows) in tables.entries) {
      if (table is! String || table == 'devices' || !store.isSynced(table) || rows is! List) continue;
      final appendOnly = kSyncTables[table]?.appendOnly ?? false;
      for (final raw in rows) {
        if (raw is! Map) continue;
        final row = raw.cast<Object?, Object?>();
        final id = row['id'];
        if (id is! String) continue;
        final fields = <String, Object?>{
          for (final MapEntry(:key, :value) in row.entries)
            if (key is String && store.isDataColumn(table, key)) key: _importFieldValue(key, value),
        };
        if (table == 'events' && fields['remote_id'] != null) fields['remote_source_id'] ??= fields['source_id'];
        final clocks = Map<String, String>.from(_restoreClocks(table, row['sync_clock']));
        final rowHlc = _validHlc(row['sync_hlc']);
        final localKey = _rowKey(table, id);
        final localPresent = localRows.containsKey(localKey);
        final localClock = localClocks[localKey] ?? const <String, String>{};
        final seedClock = seeds[localKey] ?? const <String, String>{};
        // Solo backups strip a profile's PIN hash and its field clock. Over an
        // existing profile that must be an explicit clear at the backup row's
        // clock, so the same-Hub restore leaves no old PIN behind while a PIN
        // changed after the backup still wins per field (OPS-9/SEC-1).
        if (table == 'profiles' && localPresent && !fields.containsKey('pin_hash')) {
          final base = rowHlc ?? _newestClock(clocks.values) ?? _newestClock(localClock.values);
          fields['pin_hash'] = null;
          clocks['pin_hash'] = _hlcAfter(base ?? clock.tick().pack());
        }
        if (fields.isEmpty) continue;
        if (appendOnly) {
          ops.addAll(_restoreAppendOnlyOps(table: table, id: id, fields: fields, clocks: clocks, rowHlc: rowHlc, localPresent: localPresent, localClock: localClock));
          continue;
        }
        final groups = <String, Map<String, Object?>>{};
        final unclocked = <String, Object?>{};
        final localNewest = _newestClock([if (localPresent) _validHlc(localRows[localKey]!['sync_hlc']) ?? '', ...localClock.values]);
        for (final MapEntry(key: field, value: value) in fields.entries) {
          final bc = clocks[field];
          if (bc == null) {
            if (localPresent) {
              final lc = localClock[field];
              final sc = seedClock[field];
              // A seed row field with no exported clock: the backup row still
              // replaces the onboarding value, just above the seed's stamp.
              if (sc != null && lc == sc) {
                groups.putIfAbsent(_hlcAfter(sc), () => <String, Object?>{})[field] = value;
              }
              continue;
            }
            unclocked[field] = value;
            continue;
          }
          final lc = localClock[field];
          final sc = seedClock[field];
          if (!localPresent) {
            groups.putIfAbsent(bc, () => <String, Object?>{})[field] = value;
            continue;
          }
          if (lc == null) {
            if (field == 'deleted') {
              // Local row alive without a tombstone clock: only a backup
              // tombstone at least as new as every local write removes it.
              if (!_truthy(value)) continue;
              if (localNewest != null && localNewest.compareTo(bc) >= 0) continue;
              groups.putIfAbsent(bc, () => <String, Object?>{})[field] = value;
              continue;
            }
            final effective = sc != null && Hlc.parse(bc).compareTo(Hlc.parse(sc)) <= 0 ? _hlcAfter(sc) : bc;
            groups.putIfAbsent(effective, () => <String, Object?>{})[field] = value;
            continue;
          }
          final isSeedField = sc != null && lc == sc;
          if (isSeedField && field != 'deleted') {
            final effective = Hlc.parse(bc).compareTo(Hlc.parse(sc)) > 0 ? bc : _hlcAfter(sc);
            groups.putIfAbsent(effective, () => <String, Object?>{})[field] = value;
            continue;
          }
          if (Hlc.parse(lc).compareTo(Hlc.parse(bc)) >= 0) continue; // local newer (or equal)
          groups.putIfAbsent(bc, () => <String, Object?>{})[field] = value;
        }
        if (!localPresent && unclocked.isNotEmpty) {
          final fallback = rowHlc ?? clock.tick().pack();
          groups.putIfAbsent(fallback, () => <String, Object?>{}).addAll(unclocked);
        }
        final hlcs = groups.keys.toList()..sort();
        for (final hlc in hlcs) {
          ops.add(Op(id: newId(), table: table, rowId: id, kind: OpKind.upsert, fields: groups[hlc]!, hlc: hlc));
        }
      }
    }

    // Fresh Solo seed rows the backup does not carry: remove them when they
    // are still exactly as onboarding made them (a local edit keeps them).
    for (final MapEntry(key: key, value: seedClock) in seeds.entries) {
      final sep = key.indexOf('\u0000');
      if (sep <= 0) continue;
      final table = key.substring(0, sep);
      final id = key.substring(sep + 1);
      if (!store.isSynced(table) || table == 'devices') continue;
      if (snapshotIds[table]?.contains(id) ?? false) continue;
      final local = localRows[key];
      if (local == null || _truthy(local['deleted'])) continue;
      final localClock = localClocks[key] ?? const <String, String>{};
      if (!_sameClock(localClock, seedClock)) continue;
      ops.add(Op(id: newId(), table: table, rowId: id, kind: OpKind.delete, fields: const {}, hlc: clock.tick().pack()));
    }
    return ops;
  }

  List<Op> _restoreAppendOnlyOps({
    required String table,
    required String id,
    required Map<String, Object?> fields,
    required Map<String, String> clocks,
    required String? rowHlc,
    required bool localPresent,
    required Map<String, String> localClock,
  }) {
    final ops = <Op>[];
    final deleted = _truthy(fields['deleted']);
    final nonDeleted = <String, Object?>{
      for (final e in fields.entries)
        if (e.key != 'deleted') e.key: e.value,
    };
    final localHasInsert = localPresent && localClock.keys.any((k) => k != 'deleted');
    if (!localHasInsert && nonDeleted.isNotEmpty) {
      final clockValues = [for (final k in nonDeleted.keys) ?clocks[k]]..sort();
      final insertHlc = clockValues.isNotEmpty ? clockValues.first : (rowHlc ?? clock.tick().pack());
      ops.add(Op(id: newId(), table: table, rowId: id, kind: OpKind.insertOnly, fields: Map<String, Object?>.from(nonDeleted), hlc: insertHlc));
    }
    if (deleted) {
      final bc = clocks['deleted'];
      final lc = localPresent ? localClock['deleted'] : null;
      String? effective;
      if (bc != null) {
        if (!localPresent || lc == null) {
          if (localPresent && lc == null) {
            final localNewest = _newestClock([_validHlc(localClock['deleted']) ?? '', ...localClock.values]);
            if (localNewest != null && localNewest.compareTo(bc) >= 0) return ops;
          }
          effective = bc;
        } else if (Hlc.parse(lc).compareTo(Hlc.parse(bc)) < 0) {
          effective = bc;
        }
      } else if (!localPresent) {
        effective = rowHlc ?? clock.tick().pack();
      }
      if (effective != null) {
        ops.add(Op(id: newId(), table: table, rowId: id, kind: OpKind.delete, fields: const {}, hlc: effective));
      }
    }
    return ops;
  }

  /// Every blob sha referenced by the synced rows in [tables] (same rules as
  /// the Hub's garbage-collection reference scan). Import refuses rows that
  /// point at pictures the target Hub does not have (OPS-2/OPS-9).
  Future<void> _verifyReferencedBlobs(Map<Object?, Object?> tables, {FutureOr<bool> Function(String sha)? blobFileExists}) async {
    final refs = _referencedBlobsIn(tables);
    if (refs.isEmpty) return;
    final wanted = refs.toList();
    final present = <String>{};
    for (var i = 0; i < wanted.length; i += 500) {
      final chunk = wanted.sublist(i, i + 500 > wanted.length ? wanted.length : i + 500);
      for (final b in await (db.select(db.blobs)..where((t) => t.sha.isIn(chunk))).get()) {
        present.add(b.sha);
      }
    }
    final missing = <String>[];
    for (final sha in wanted) {
      if (!present.contains(sha)) {
        missing.add(sha);
        continue;
      }
      if (blobFileExists != null && !await blobFileExists(sha)) missing.add(sha);
    }
    if (missing.isNotEmpty) {
      throw FormatException('The household references ${missing.length} picture(s) this Hub doesn’t have');
    }
  }

  static Set<String> _referencedBlobsIn(Map<Object?, Object?> tables) {
    final refs = <String>{};
    Iterable<Map<Object?, Object?>> rows(String table) sync* {
      final raw = tables[table];
      if (raw is! List) return;
      for (final r in raw) {
        if (r is Map) yield r.cast<Object?, Object?>();
      }
    }

    bool deleted(Map<Object?, Object?> row) => _truthy(row['deleted']);
    void column(String table, String col, {bool live = false}) {
      for (final row in rows(table)) {
        if (live && deleted(row)) continue;
        final raw = row[col];
        if (raw is! String) continue;
        final sha = blobSha(raw);
        if (sha != null) refs.add(sha);
      }
    }

    column('photo_items', 'blob_ref', live: true);
    column('photo_items', 'thumb_blob', live: true);
    column('profiles', 'avatar_blob');
    column('recipes', 'image_blob');
    column('chores', 'photo_blob');
    column('chores', 'voice_blob');
    column('notes', 'blob_ref');
    column('artworks', 'blob_ref');
    column('music_tiles', 'art_blob');
    column('routines', 'cover_blob');
    for (final row in rows('music_tiles')) {
      if (row['source'] != 'file' || row['ref'] is! String) continue;
      final sha = blobSha(row['ref']! as String);
      if (sha != null) refs.add(sha);
    }
    for (final row in rows('routines')) {
      final steps = row['steps'];
      if (steps is! String) continue;
      for (final s in decodeSteps(steps)) {
        final sha = blobSha(s.voiceBlob);
        if (sha != null) refs.add(sha);
      }
    }
    return refs;
  }

  /// Drops op-log entries older than [keepDays] (devices further behind
  /// re-bootstrap from a snapshot).
  Future<int> compact({int keepDays = 30}) {
    final cutoff = DateTime.now().subtract(Duration(days: keepDays)).millisecondsSinceEpoch;
    return (db.delete(db.opLog)..where((t) => t.receivedMs.isSmallerThanValue(cutoff))).go();
  }
}
