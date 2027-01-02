import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

DearthDb memoryDb() => DearthDb(NativeDatabase.memory());

Future<List<Map<String, Object?>>> rows(DearthDb db, String table) async {
  final all = await SyncStore(db).readAll(table);
  final out = [
    for (final r in all) {...r}..remove('sync_seq'),
  ]..sort((a, b) => '${a['id']}'.compareTo('${b['id']}'));
  return out;
}

/// SPEC §16.1: every CI run exercises this many store seeds.
const int kSyncStoreSeeds = 260;

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthDb db;
  late SyncStore store;
  setUp(() {
    db = memoryDb();
    store = SyncStore(db);
  });
  tearDown(() => db.close());

  Op op(String table, String id, Map<String, Object?> f, String hlc, {OpKind kind = OpKind.upsert}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: f, hlc: hlc);
  String h(int ms, [String node = 'n']) => Hlc(ms, 0, node).pack();

  test('upsert creates a row; defaults fill unspecified columns', () async {
    await store.applyOp(op('events', 'e1', {'title': 'Swim', 'start_ms': 100}, h(1)));
    final ev = await (db.select(db.events)..where((t) => t.id.equals('e1'))).getSingle();
    expect(ev.title, 'Swim');
    expect(ev.startMs, 100);
    expect(ev.allDay, isFalse);
    expect(ev.profileIds, '[]');
    expect(ev.syncHlc, h(1));
  });

  test('field-level LWW: concurrent edits to different fields both survive', () async {
    await store.applyOp(op('events', 'e1', {'title': 'Swim', 'notes': 'pool A'}, h(1)));
    await store.applyOp(op('events', 'e1', {'notes': 'pool B'}, h(3, 'b')));
    await store.applyOp(op('events', 'e1', {'title': 'Swim lesson'}, h(2, 'a')));
    final ev = await (db.select(db.events)..where((t) => t.id.equals('e1'))).getSingle();
    expect(ev.title, 'Swim lesson');
    expect(ev.notes, 'pool B');
  });

  test('stale write loses; booleans and doubles round-trip', () async {
    await store.applyOp(op('list_items', 'i1', {'text': 'Milk', 'checked': true, 'qty': 1.5}, h(5)));
    final changed = await store.applyOp(op('list_items', 'i1', {'checked': false}, h(4)));
    expect(changed, isFalse);
    final item = await (db.select(db.listItems)..where((t) => t.id.equals('i1'))).getSingle();
    expect(item.checked, isTrue);
    expect(item.qty, 1.5);
    expect(item.itemText, 'Milk');
  });

  test('delete is a tombstone that a newer upsert can revive', () async {
    await store.applyOp(op('notes', 'n1', {'body': 'hi'}, h(1)));
    await store.applyOp(op('notes', 'n1', const {}, h(2), kind: OpKind.delete));
    var note = await (db.select(db.notes)..where((t) => t.id.equals('n1'))).getSingle();
    expect(note.deleted, isTrue);
    await store.applyOp(op('notes', 'n1', {'deleted': false}, h(3)));
    note = await (db.select(db.notes)..where((t) => t.id.equals('n1'))).getSingle();
    expect(note.deleted, isFalse);
  });

  test('insert-only rows: first writer (lowest HLC) wins in any order', () async {
    final early = op('ledger_entries', 'l1', {'delta': 1, 'reason': 'chore'}, h(10, 'a'), kind: OpKind.insertOnly);
    final late = op('ledger_entries', 'l1', {'delta': 99, 'reason': 'forged'}, h(20, 'b'), kind: OpKind.insertOnly);
    final db2 = memoryDb();
    addTearDown(db2.close);
    await store.applyOps([late, early]);
    await SyncStore(db2).applyOps([early, late]);
    expect(await rows(db, 'ledger_entries'), await rows(db2, 'ledger_entries'));
    final entry = await db.select(db.ledgerEntries).getSingle();
    expect(entry.delta, 1);
  });

  test('a winning insert-only op replaces the row, not just its own fields', () async {
    final early = op('ledger_entries', 'l1', {'delta': 1}, h(10, 'a'), kind: OpKind.insertOnly);
    final late = op('ledger_entries', 'l1', {'delta': 5, 'note': 'extra', 'reason': 'chore'}, h(20, 'b'), kind: OpKind.insertOnly);
    final gone = op('ledger_entries', 'l1', const {}, h(30, 'c'), kind: OpKind.delete);
    final db2 = memoryDb();
    addTearDown(db2.close);
    await store.applyOps([late, gone, early]);
    await SyncStore(db2).applyOps([early, gone, late]);
    expect(await rows(db, 'ledger_entries'), await rows(db2, 'ledger_entries'));
    final entry = await db.select(db.ledgerEntries).getSingle();
    expect(entry.delta, 1);
    expect(entry.note, isNull);
    expect(entry.reason, 'manual');
    expect(entry.deleted, isTrue, reason: 'the tombstone outlives the replaced insert');
  });

  test('unknown columns and system columns in ops are ignored', () async {
    await store.applyOp(op('events', 'e1', {'title': 'x', 'from_the_future': 1, 'sync_seq': 999}, h(1)));
    final ev = await db.select(db.events).getSingle();
    expect(ev.title, 'x');
    expect(ev.syncSeq, 0);
  });

  test('an op that writes no field leaves sync_hlc alone, whatever the order', () async {
    // Found by hub/dearth_hub/test/sync_convergence_test.dart: a device's
    // empty upsert created the row locally (stamped) but not on the Hub,
    // which had it already (unstamped), and the two never agreed.
    final empty = op('notes', 'n1', const {}, h(9, 'b'));
    final future = op('notes', 'n1', {'from_the_future': 1}, h(8, 'c'));
    final body = op('notes', 'n1', {'body': 'hi'}, h(5, 'a'));
    final db2 = memoryDb();
    addTearDown(db2.close);
    await store.applyOps([empty, future, body]);
    await SyncStore(db2).applyOpsBulk([body, future, empty]);
    expect(await rows(db, 'notes'), await rows(db2, 'notes'));
    expect((await db.select(db.notes).getSingle()).syncHlc, h(5, 'a'));
    final db3 = memoryDb();
    addTearDown(db3.close);
    await SyncStore(db3).applyOpsBulk([future]);
    expect(await SyncStore(db3).readRow('notes', 'n1'), isNull, reason: 'an unknown-only upsert on an absent row creates no ghost row');
  });

  test('empty/unknown-only upserts on an absent row are no-ops on single and bulk paths', () async {
    final before = await store.readAll('notes');
    for (final (id, fields) in const [('empty', <String, Object?>{}), ('unknown', <String, Object?>{'from_the_future': 1})]) {
      expect(await store.applyOp(op('notes', id, fields, h(9, 'b'))), isFalse);
      expect(await store.readRow('notes', id), isNull);
    }
    expect(await store.readAll('notes'), before);
    final db2 = memoryDb();
    addTearDown(db2.close);
    final bulk = SyncStore(db2);
    final ops = [
      op('notes', 'empty', const {}, h(9, 'b')),
      op('notes', 'unknown', const {'from_the_future': 1}, h(8, 'c')),
    ];
    expect(await bulk.applyOpsBulk(ops, seqOf: (_) => 7), 0);
    expect(await bulk.readRow('notes', 'empty'), isNull);
    expect(await bulk.readRow('notes', 'unknown'), isNull);
    expect(await db2.customSelect('SELECT COUNT(*) AS c FROM notes').getSingle().then((r) => r.read<int>('c')), 0);
  });

  test('unknown table throws', () {
    expect(() => store.applyOp(op('nope', 'x', const {}, h(1))), throwsA(isA<UnknownTableException>()));
  });

  test('sequence numbers only move forward', () async {
    await store.applyOp(op('events', 'e1', {'title': 'a'}, h(2)), seq: 5);
    await store.applyOp(op('events', 'e1', {'title': 'old'}, h(1)), seq: 7);
    final ev = await db.select(db.events).getSingle();
    expect(ev.title, 'a');
    expect(ev.syncSeq, 7);
  });

  test('Mutator applies locally, stamps HLC and hands ops to the sink atomically', () async {
    final sent = <Op>[];
    final m = Mutator(store: store, clock: HlcClock('dev1'), sink: (ops) async => sent.addAll(ops));
    final id = await m.create('events', {'title': 'Dentist', 'profile_ids': ['mom'], 'start_ms': DateTime.utc(2026)});
    final ev = await db.select(db.events).getSingle();
    expect(ev.id, id);
    expect(ev.profileIds, '["mom"]');
    expect(ev.startMs, DateTime.utc(2026).millisecondsSinceEpoch);
    expect(sent.single.fields['profile_ids'], '["mom"]');
    expect(() => m.makeOp('events', id, {'bogus': 1}), throwsArgumentError);
  });

  test('§8.4.1 an edit after a restart with the clock behind beats the one before it (BUG-9)', () async {
    var now = 5000000;
    Future<Mutator> start() async => Mutator(store: store, clock: await store.openClock('dev1', wallClock: () => now), sink: (_) async {});
    expect(await store.newestStamp(), isNull);
    await (await start()).upsert('notes', 'n1', {'body': 'before'});
    now -= 3600000;
    await (await start()).upsert('notes', 'n1', {'body': 'after'});
    expect((await store.readRow('notes', 'n1'))!['body'], 'after');
  });

  test('a failing sink rolls back the local write', () async {
    final m = Mutator(store: store, clock: HlcClock('dev1'), sink: (_) async => throw StateError('disk full'));
    await expectLater(m.upsert('notes', 'n1', {'body': 'x'}), throwsStateError);
    expect(await db.select(db.notes).get(), isEmpty);
  });

  test('replaceAll swaps in a snapshot and clears other tables', () async {
    await store.applyOp(op('notes', 'n1', {'body': 'old'}, h(1)));
    final other = memoryDb();
    addTearDown(other.close);
    final otherStore = SyncStore(other);
    await otherStore.applyOp(op('events', 'e9', {'title': 'Snap'}, h(5)));
    final snapshot = {for (final t in otherStore.syncedTables) t: await otherStore.readAll(t)};
    await store.replaceAll(snapshot);
    expect(await db.select(db.notes).get(), isEmpty);
    expect((await db.select(db.events).getSingle()).title, 'Snap');
  });

  group('convergence (property-based, SPEC §8.4.8)', () {
    const tables = ['events', 'list_items', 'ledger_entries'];
    Map<String, Object?> randomFields(Random r, String table) => switch (table) {
          'events' => {
              if (r.nextBool()) 'title': ['Swim', 'Dentist', 'Park', 'Nap'][r.nextInt(4)],
              if (r.nextBool()) 'start_ms': r.nextInt(1 << 30),
              if (r.nextBool()) 'all_day': r.nextBool(),
              if (r.nextInt(5) == 0) 'deleted': r.nextBool(),
            },
          'list_items' => {
              if (r.nextBool()) 'text': ['Milk', 'Eggs', 'Bread'][r.nextInt(3)],
              if (r.nextBool()) 'checked': r.nextBool(),
              if (r.nextBool()) 'qty': r.nextInt(10) / 2,
            },
          // Two devices creating the same append-only row with different
          // field sets: the winner must replace the row, not merge into it.
          _ => {
              'delta': r.nextInt(5) + 1,
              if (r.nextBool()) 'reason': 'chore',
              if (r.nextBool()) 'note': ['a', 'b'][r.nextInt(2)],
              if (r.nextInt(3) == 0) 'ref_id': 'r${r.nextInt(2)}',
            },
        };

    for (var seed = 0; seed < kSyncStoreSeeds; seed++) {
      test('seed $seed: 3 replicas converge under reordering, duplication and skew', () async {
        final r = Random(seed);
        final clocks = [
          for (var n = 0; n < 3; n++) HlcClock('node$n', wallClock: () => 1000000 + r.nextInt(5000) - n * 700),
        ];
        final ops = <Op>[];
        for (var i = 0; i < 40; i++) {
          final node = r.nextInt(3);
          final table = tables[r.nextInt(tables.length)];
          final rowId = '$table-${r.nextInt(5)}';
          final fields = randomFields(r, table);
          if (fields.isEmpty) continue;
          // Nodes occasionally observe each other's latest stamp.
          if (ops.isNotEmpty && r.nextBool()) clocks[node].observe(Hlc.parse(ops[r.nextInt(ops.length)].hlc));
          final appendOnly = table == 'ledger_entries';
          final delete = appendOnly && r.nextInt(6) == 0;
          ops.add(Op(
            id: 'op$i',
            table: table,
            rowId: rowId,
            kind: delete ? OpKind.delete : (appendOnly ? OpKind.insertOnly : OpKind.upsert),
            fields: delete ? const {} : fields,
            hlc: clocks[node].tick().pack(),
          ));
        }
        final replicas = [memoryDb(), memoryDb(), memoryDb()];
        try {
          for (final replica in replicas) {
            final delivery = [...ops, ...ops.where((_) => r.nextInt(4) == 0)]..shuffle(r);
            await SyncStore(replica).applyOps(delivery);
          }
          for (final table in tables) {
            final a = await rows(replicas[0], table);
            expect(await rows(replicas[1], table), a, reason: '$table replica 1');
            expect(await rows(replicas[2], table), a, reason: '$table replica 2');
          }
        } finally {
          for (final replica in replicas) {
            await replica.close();
          }
        }
      });
    }
  });
  test('CI-10: the seed count matches SPEC §16.1 (260)', () => expect(kSyncStoreSeeds, 260));

  test('SEC-15: a device-role Mutator enforces the Hub ACL before a local write', () async {
    final db = memoryDb();
    addTearDown(db.close);
    final store = SyncStore(db);
    final kid = Mutator(store: store, clock: HlcClock('kid'), sink: (_) async {}, role: DeviceRole.kidRoom);
    expect(() => kid.makeOp('settings', 's1', {'scope': 'household', 'key': 'k', 'value': '1'}), throwsStateError);
    expect(() => kid.makeOp('weather_reports', Ids.weather, {'data': '{}'}), throwsStateError);
    expect(() => kid.makeOp('ledger_entries', 'l1', {'profile_id': 'p', 'currency': 'star', 'delta': 1}), throwsStateError, reason: 'append-only needs insertOnly');
    expect(kid.makeOp('ledger_entries', 'l1', {'profile_id': 'p', 'currency': 'star', 'delta': 1}, kind: OpKind.insertOnly).table, 'ledger_entries');

    final kitchen = Mutator(store: store, clock: HlcClock('kitchen'), sink: (_) async {}, role: DeviceRole.kitchen);
    expect(() => kitchen.makeOp('weather_reports', Ids.weather, {'data': '{}'}), throwsStateError, reason: 'Hub-only table');
    expect(() => kitchen.makeOp('events', 'e1', {'etag': 'x'}), throwsStateError, reason: 'Hub-only field');
    expect(() => kitchen.makeOp('unknown_role_table', 'x', {}), throwsA(isA<UnknownTableException>()));
  });

}
