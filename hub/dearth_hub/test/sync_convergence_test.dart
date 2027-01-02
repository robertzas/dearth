import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Randomized convergence of the whole sync path (SPEC §8.4.8, §18): the real
/// [HubKernel] (validation, de-duplication, op log, paging, snapshots) and
/// devices that follow `sync_client.dart`: local writes through [Mutator]
/// into an outbox, pushes whose acks get lost, rejections that end in a
/// repair bootstrap, paged catch-up delivered twice or out of order, devices
/// that go offline, skewed clocks, wipes that re-bootstrap from a snapshot, a
/// kid-room device with its narrower scope, the Hub's own writes and a newer
/// client's unknown columns.
///
/// After everyone reconnects, every device must hold exactly the Hub's rows
/// (`sync_seq` included) for the tables its role receives, and the Hub must
/// hold what field-level LWW over its op log says: each field the value of
/// the highest-HLC op that wrote it, each append-only row its lowest-HLC
/// insert. Every stamp a device makes must beat every stamp it has applied.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  for (var seed = 0; seed < 40; seed++) {
    test('seed $seed: devices and the Hub converge through partitions, lost acks, rejections and wipes', () async {
      final sim = _Sim(Random(seed));
      try {
        await sim.run(steps: 160);
        await sim.settle();
        await sim.expectConverged();
      } finally {
        await sim.close();
      }
    });
  }

  test('§8.4.1 a Hub restarted with its clock behind still writes, and still takes edits (BUG-9)', () async {
    var now = DateTime.utc(2026, 12, 9, 7).millisecondsSinceEpoch;
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await (await HubKernel.open(db, wallClock: () => now)).upsert('notes', 'n1', {'body': 'before'});
    now -= const Duration(hours: 3).inMilliseconds;
    final hub = await HubKernel.open(db, wallClock: () => now);
    await hub.upsert('notes', 'n1', {'body': 'after'});
    expect((await hub.store.readRow('notes', 'n1'))!['body'], 'after');

    // A device that has the household's newest stamp goes on from it.
    final device = Mutator(store: hub.store, clock: await hub.store.openClock('kitchen', wallClock: () => now), sink: (_) async {});
    final (_, rejected) = await hub.accept(
      const DeviceIdentity(deviceId: 'kitchen', role: DeviceRole.kitchen, admin: false),
      [device.makeOp('notes', 'n1', {'body': 'from the kitchen'})],
    );
    expect(rejected, isEmpty);
    expect((await hub.store.readRow('notes', 'n1'))!['body'], 'from the kitchen');
  });

  test('§8.4.4 a device adds to an append-only table, and never changes or deletes what is there (BUG-8)', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final hub = await HubKernel.open(db);
    const kitchen = DeviceIdentity(deviceId: 'kitchen', role: DeviceRole.kitchen, admin: true);
    final before = hub.clock.tick().pack();
    final tables = [for (final s in kSyncTables.values) if (s.appendOnly) s.name];
    expect(tables, containsAll(['ledger_entries', 'feeling_entries', 'game_events']));

    for (final table in tables) {
      Op op(OpKind kind, Map<String, Object?> fields, {String? hlc}) =>
          Op(id: newId(), table: table, rowId: 'e1', kind: kind, fields: fields, hlc: hlc ?? hub.clock.tick().pack());
      final (accepted, _) = await hub.accept(kitchen, [
        op(
          OpKind.insertOnly,
          table == 'ledger_entries'
              ? {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 1, 'reason': 'demo'}
              : {'profile_id': 'p-ava'},
        ),
      ]);
      expect(accepted, hasLength(1), reason: table);
      final row = await hub.store.readRow(table, 'e1');

      final (none, rejected) = await hub.accept(kitchen, [
        op(OpKind.upsert, {'profile_id': 'p-ben'}),
        op(OpKind.upsert, {'deleted': true}),
        op(OpKind.delete, const {}),
        op(OpKind.insertOnly, {'profile_id': 'p-ava', 'deleted': true}, hlc: before),
      ]);
      expect(none, isEmpty, reason: table);
      expect(rejected.map((r) => r.reason), List.filled(4, 'append_only'), reason: table);
      expect(await hub.store.readRow(table, 'e1'), row, reason: table);
    }
  });
}

/// Tables the devices write, and all that must converge.
const _edited = ['events', 'list_items', 'notes', 'ledger_entries', 'game_events'];
const _tables = [..._edited, 'weather_reports'];

class _Sim {
  _Sim(this.r) {
    hubDb = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(hubDb, wallClock: () => now);
    devices = [
      _Device(this, 'kitchen', DeviceRole.kitchen, skewMs: 0),
      _Device(this, 'entry', DeviceRole.entry, skewMs: r.nextInt(90000) - 45000),
      _Device(this, 'phone', DeviceRole.personal, skewMs: r.nextInt(180000) - 90000),
      _Device(this, 'kidroom', DeviceRole.kidRoom, skewMs: r.nextInt(60000) - 30000),
    ];
  }

  final Random r;

  /// Simulated wall time: the Hub's clock reads it, device clocks read it
  /// plus their skew. Fixed, so a seed replays exactly.
  int now = DateTime.utc(2026, 12, 9, 7).millisecondsSinceEpoch;
  late final DearthDb hubDb;
  late final HubKernel kernel;
  late final List<_Device> devices;
  late final HlcClock _newer = HlcClock('newer-client', wallClock: () => now);
  var _phantom = 0;

  T pick<T>(List<T> xs) => xs[r.nextInt(xs.length)];

  Future<void> run({required int steps}) async {
    for (var i = 0; i < steps; i++) {
      // Some steps share a millisecond, so HLC counters and node tie-breaks matter.
      if (r.nextInt(3) > 0) now += r.nextInt(400);
      final d = pick(devices);
      final roll = r.nextInt(100);
      if (roll < 50) {
        await d.edit();
      } else if (roll < 75) {
        if (d.online) await d.sync();
      } else if (roll < 85) {
        d.online = !d.online;
      } else if (roll < 88) {
        await d.wipe();
      } else if (roll < 91) {
        await d.restart();
      } else if (roll < 95) {
        await hubWrite();
      } else {
        await newerClientWrite();
      }
    }
  }

  /// Integration jobs write through the kernel with the Hub's own clock.
  Future<void> hubWrite() async {
    // A whole report each time, so the log keeps only the last (SPEC §8.4.6).
    if (r.nextInt(4) == 0) return kernel.upsert('weather_reports', Ids.weather, {'data': '{"n":${r.nextInt(1000)}}', 'fetched_ms': now});
    final table = pick(const ['events', 'list_items', 'notes']);
    final id = '$table-${r.nextInt(5)}';
    if (r.nextInt(6) == 0) return kernel.delete(table, id);
    final fields = randomFields(r, table, hub: true);
    if (fields.isEmpty) return;
    await kernel.write([kernel.mutator.makeOp(table, id, fields)]);
  }

  /// A device on a newer app version writes a column this schema lacks.
  Future<void> newerClientWrite() async {
    final table = pick(const ['events', 'notes']);
    final op = Op(
      id: 'newer-${_phantom++}',
      table: table,
      rowId: '$table-${r.nextInt(5)}',
      kind: OpKind.upsert,
      fields: {'from_the_future': r.nextInt(3), if (r.nextBool()) ...randomFields(r, table)},
      hlc: _newer.tick().pack(),
    );
    final (accepted, rejected) = await kernel.accept(const DeviceIdentity(deviceId: 'newer', role: DeviceRole.kitchen, admin: false), [op]);
    expect(rejected.map((x) => x.reason), isEmpty, reason: 'unknown columns are accepted and ignored');
    expect(accepted, [op.id]);
  }

  /// Everyone reconnects and syncs until nothing moves.
  Future<void> settle() async {
    for (final d in devices) {
      d.online = true;
    }
    for (var round = 0; round < 3; round++) {
      for (final d in devices) {
        await d.sync(faults: false);
      }
    }
    for (final d in devices) {
      expect(d.outbox, isEmpty, reason: '${d.id} still has unsent ops');
    }
  }

  Future<void> expectConverged() async {
    final hub = SyncStore(hubDb);
    final hubRows = {for (final t in _tables) t: await _dump(hub, t)};
    for (final d in devices) {
      for (final t in _tables) {
        if (!roleReceivesTable(d.role, t)) continue;
        expect(await _dump(d.store, t), hubRows[t], reason: '${d.id} diverged from the Hub on $t');
      }
    }
    await _expectLww(hub, hubRows);
  }

  /// The Hub's rows are what LWW over its op log says (SPEC §8.4.2, §8.4.4).
  Future<void> _expectLww(SyncStore hub, Map<String, List<Map<String, Object?>>> hubRows) async {
    final log = <Op>[];
    var since = 0;
    while (true) {
      final page = await kernel.opsSince(since, role: DeviceRole.kitchen, limit: 500);
      if (page.isEmpty) break;
      log.addAll(page.map((s) => s.op));
      since = page.last.seq;
    }
    final byRow = <String, List<Op>>{};
    for (final op in log) {
      byRow.putIfAbsent('${op.table}/${op.rowId}', () => []).add(op);
    }
    for (final t in _tables) {
      final rows = {for (final row in hubRows[t]!) row['id']! as String: row};
      final logged = byRow.entries.where((e) => e.value.first.table == t).toList();
      bool writesRow(Op op) => op.kind == OpKind.delete || op.fields.keys.any((f) => hub.isDataColumn(t, f));
      final expectedIds = {for (final e in logged) if (e.value.any(writesRow)) e.value.first.rowId};
      expect(rows.keys.toSet(), expectedIds, reason: '$t: rows exist iff ops wrote a field');
      for (final MapEntry(value: ops) in logged) {
        if (!expectedIds.contains(ops.first.rowId)) continue;
        final row = rows[ops.first.rowId]!;
        final where = '$t/${ops.first.rowId}';
        if (kSyncTables[t]!.appendOnly) {
          final inserts = ops.where((o) => o.kind == OpKind.insertOnly).toList()..sort((a, b) => a.hlc.compareTo(b.hlc));
          if (inserts.isNotEmpty) {
            inserts.first.fields.forEach((f, v) => expect(row[f], _sql(v), reason: '$where.$f: the first insert wins'));
          }
          expect(row['deleted'], ops.any((o) => o.kind == OpKind.delete) ? 1 : 0, reason: '$where: a tombstone stays');
          continue;
        }
        final winners = <String, Op>{};
        for (final op in ops) {
          final fields = op.kind == OpKind.delete ? {'deleted': true} : op.fields;
          for (final f in fields.keys) {
            if (!hub.isDataColumn(t, f)) continue;
            final w = winners[f];
            if (w == null || op.hlc.compareTo(w.hlc) > 0) winners[f] = op;
          }
        }
        winners.forEach((f, op) {
          final v = op.kind == OpKind.delete ? true : op.fields[f];
          expect(row[f], _sql(v), reason: '$where.$f: the newest write wins (${op.hlc})');
        });
      }
    }
  }

  Future<void> close() async {
    for (final d in devices) {
      await d.db.close();
    }
    await hubDb.close();
  }
}

class _Device {
  _Device(this.sim, this.id, this.role, {required this.skewMs}) {
    _open();
  }

  final _Sim sim;
  final String id;
  final String role;
  int skewMs;
  late DearthDb db;
  late SyncStore store;
  late HlcClock clock;
  late Mutator mutator;
  final List<Op> outbox = [];
  int cursor = 0;
  bool online = true;
  bool needsSnapshot = true;
  bool repairPending = false;

  /// The highest stamp this device has applied or observed.
  String seen = '';

  Random get r => sim.r;
  DeviceIdentity get identity => DeviceIdentity(deviceId: id, role: role, admin: false);

  void _open() {
    db = DearthDb(NativeDatabase.memory());
    store = SyncStore(db);
    clock = HlcClock(id, wallClock: () => sim.now + skewMs);
    mutator = Mutator(store: store, clock: clock, sink: (ops) async => outbox.addAll(ops));
    cursor = 0;
    needsSnapshot = true;
    repairPending = false;
    seen = '';
  }

  void _saw(String hlc) {
    if (hlc.compareTo(seen) > 0) seen = hlc;
  }

  void _observe(String hlc) {
    final h = Hlc.tryParse(hlc);
    if (h == null) return;
    try {
      clock.observe(h);
    } on ClockDriftException {
      // As the client does: the Hub polices drift.
    }
    _saw(hlc);
  }

  /// One to three local writes in one commit. Kid-room devices sometimes try
  /// a table they may not write, grown-up screens sometimes take stars away
  /// without an adult actor, and any device sometimes deletes an append-only
  /// entry: all are rejected and repaired.
  Future<void> edit() async {
    final ops = <Op>[];
    for (var n = 1 + r.nextInt(3); n > 0; n--) {
      final table = role == DeviceRole.kidRoom && r.nextInt(5) > 0 ? sim.pick(const ['ledger_entries', 'game_events']) : sim.pick(_edited);
      if (!roleReceivesTable(role, table)) continue;
      final rowId = '$table-${r.nextInt(5)}';
      final appendOnly = kSyncTables[table]!.appendOnly;
      final Op op;
      if (r.nextInt(8) == 0) {
        // A local Mutator now refuses append-only deletes (SPEC §8.4.4), but
        // a hostile/buggy client can still put one on the wire: exercise the
        // Hub's rejection with a hand-built op.
        op = appendOnly
            ? Op(id: newId(), table: table, rowId: rowId, kind: OpKind.delete, fields: const {}, hlc: mutator.clock.tick().pack())
            : mutator.makeOp(table, rowId, const {}, kind: OpKind.delete);
      } else if (appendOnly) {
        op = mutator.makeOp(table, rowId, randomFields(r, table), kind: OpKind.insertOnly);
      } else {
        // An empty upsert happens too (a write whose fields were all filtered).
        op = mutator.makeOp(table, rowId, r.nextInt(12) == 0 ? const {} : randomFields(r, table));
      }
      expect(op.hlc.compareTo(seen), greaterThan(0), reason: '$id stamped ${op.hlc} after applying $seen');
      _saw(op.hlc);
      ops.add(op);
    }
    await mutator.commit(ops);
  }

  /// Connect, bootstrap if needed, push the outbox, repair after a
  /// rejection, then catch up page by page (sync_client.dart).
  Future<void> sync({bool faults = true}) async {
    // The welcome puts a clock that is far off on the Hub's time. The client
    // does it from 5 s; here small skews stay, to keep stamps interleaving.
    clock.offsetMs = skewMs.abs() > 120000 ? -skewMs : 0;
    if (needsSnapshot) await _bootstrap();
    while (outbox.isNotEmpty) {
      final batch = outbox.take(1 + r.nextInt(4)).toList();
      final (accepted, rejected) = await sim.kernel.accept(identity, batch);
      // A lost ack: the Hub applied the batch but the device resends it later.
      if (faults && r.nextInt(8) == 0) break;
      final done = {...accepted, for (final x in rejected) x.opId};
      outbox.removeWhere((op) => done.contains(op.id));
      if (rejected.isNotEmpty) repairPending = true;
    }
    if (outbox.isEmpty && repairPending) {
      repairPending = false;
      await _bootstrap();
    }
    while (true) {
      final limit = 1 + r.nextInt(12);
      final upTo = await sim.kernel.pageEnd(cursor, limit: limit);
      if (upTo == null) break;
      final page = await sim.kernel.opsSince(cursor, role: role, limit: limit);
      await _apply(page, upTo, shuffle: faults && r.nextInt(4) == 0);
      // A page delivered twice (a reconnect replays from an older cursor).
      if (faults && r.nextInt(6) == 0) await _apply(page, upTo);
      if (faults && r.nextInt(10) == 0) break; // the socket drops mid catch-up
    }
  }

  Future<void> _apply(List<SeqOp> page, int upTo, {bool shuffle = false}) async {
    final seqs = <Op, int>{};
    for (final so in page) {
      _observe(so.op.hlc);
      seqs[so.op] = so.seq;
    }
    final ops = seqs.keys.toList();
    if (shuffle) ops.shuffle(r);
    await db.transaction(() async {
      await store.applyOpsBulk(ops, seqOf: (op) => seqs[op]!);
      if (upTo > cursor) cursor = upTo;
    });
  }

  Future<void> _bootstrap() async {
    final snap = await sim.kernel.snapshot(role);
    final tables = {
      for (final e in (snap['tables']! as Map<String, Object?>).entries) e.key: (e.value! as List).cast<Map<String, Object?>>(),
    };
    await db.transaction(() async {
      await store.replaceAll(tables);
      // Replay local intent the Hub has not acknowledged yet.
      await store.applyOpsBulk(List.of(outbox));
      cursor = (snap['seq']! as num).toInt();
    });
    for (final row in tables.values.expand((rows) => rows)) {
      _observe(row['sync_hlc'] as String? ?? '');
    }
    needsSnapshot = false;
  }

  /// The app starts again on the same data, its clock now up to an hour
  /// further behind (BUG-9): [edit] checks it still stamps past every field
  /// it holds. Ops that lost or were rejected left no stamp, and can't matter.
  Future<void> restart() async {
    skewMs -= r.nextInt(3600000);
    seen = '';
    for (final table in _tables) {
      for (final row in await store.readAll(table)) {
        decodeClock(row['sync_clock']! as String).values.forEach(_saw);
      }
    }
    clock = await store.openClock(id, wallClock: () => sim.now + skewMs);
    mutator = Mutator(store: store, clock: clock, sink: (ops) async => outbox.addAll(ops));
  }

  /// The app's data is cleared (a reset or reinstall): unsent ops are lost,
  /// and the device rejoins under the same id with a fresh clock.
  Future<void> wipe() async {
    await db.close();
    outbox.clear();
    _open();
  }
}

Map<String, Object?> randomFields(Random r, String table, {bool hub = false}) => switch (table) {
      'events' => {
          if (r.nextBool()) 'title': const ['Swim', 'Dentist', 'Park', 'Nap'][r.nextInt(4)],
          if (r.nextBool()) 'start_ms': r.nextInt(1 << 30) * 1000,
          if (r.nextInt(3) == 0) 'all_day': r.nextBool(),
          if (r.nextInt(4) == 0) 'notes': r.nextBool() ? null : 'bring towels',
          if (r.nextInt(8) == 0) 'deleted': false, // undo a delete
          if (hub && r.nextBool()) 'etag': 'e${r.nextInt(9)}',
        },
      'list_items' => {
          if (r.nextBool()) 'text': const ['Milk', 'Eggs', 'Bread'][r.nextInt(3)],
          if (r.nextBool()) 'checked': r.nextBool(),
          if (r.nextInt(3) == 0) 'qty': r.nextInt(10) / 2,
        },
      'notes' => {
          if (r.nextBool()) 'body': const ['Hi', 'Back at 5', 'Feed the cat'][r.nextInt(3)],
          if (r.nextBool()) 'pinned': r.nextBool(),
          if (r.nextInt(3) == 0) 'color': r.nextInt(6),
        },
      // Append-only rows with varying field sets: the first insert must
      // replace the row wholesale. A negative delta without an adult actor is
      // rejected by the Hub (SPEC §8.4.4) unless it is an undo.
      'ledger_entries' => {
          'delta': r.nextInt(12) == 0 ? -1 : 1 + r.nextInt(4),
          if (r.nextBool()) 'reason': const ['chore', 'manual', 'undo'][r.nextInt(3)],
          if (r.nextBool()) 'note': const ['a', 'b'][r.nextInt(2)],
          if (r.nextInt(3) == 0) 'profile_id': 'kid${r.nextInt(2)}',
        },
      _ => {
          'game': const ['bubbles', 'memory', 'shapes'][r.nextInt(3)],
          if (r.nextBool()) 'level': 1 + r.nextInt(4),
          if (r.nextBool()) 'result': const ['played', 'cheered'][r.nextInt(2)],
        },
    };

/// A value as SQLite hands it back.
Object? _sql(Object? v) => v is bool ? (v ? 1 : 0) : v;

Future<List<Map<String, Object?>>> _dump(SyncStore store, String table) async =>
    (await store.readAll(table))..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
