import 'dart:math';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, BatchedStatements, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Counts what crosses to the database's isolate.
class _Trips extends QueryInterceptor {
  int count = 0;
  Future<T> _one<T>(Future<T> f) {
    count++;
    return f;
  }

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) => _one(super.runSelect(executor, statement, args));
  @override
  Future<int> runInsert(QueryExecutor executor, String statement, List<Object?> args) => _one(super.runInsert(executor, statement, args));
  @override
  Future<int> runUpdate(QueryExecutor executor, String statement, List<Object?> args) => _one(super.runUpdate(executor, statement, args));
  @override
  Future<int> runDelete(QueryExecutor executor, String statement, List<Object?> args) => _one(super.runDelete(executor, statement, args));
  @override
  Future<void> runCustom(QueryExecutor executor, String statement, List<Object?> args) => _one(super.runCustom(executor, statement, args));
  @override
  Future<void> runBatched(QueryExecutor executor, BatchedStatements statements) => _one(super.runBatched(executor, statements));
}

const _kitchen = DeviceIdentity(deviceId: 'kitchen', role: DeviceRole.kitchen, admin: false);

/// The Hub writes many ops with few statements (AGENTS.md rule 11), and a batch
/// ends exactly as the same ops sent one by one.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  HubKernel kernel([_Trips? trips]) {
    final db = DearthDb(trips == null ? NativeDatabase.memory() : NativeDatabase.memory().interceptWith(trips));
    addTearDown(db.close);
    // The fixture's local date (2026-12-27) must be near the Hub's today for
    // the chore-grant date window regardless of when the suite runs.
    return HubKernel(db, wallClock: () => DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch);
  }

  Future<Map<String, Object?>> dump(HubKernel k) async => {
        'log': [for (final o in await k.opsSince(0, role: DeviceRole.kitchen, limit: 100000)) o.toJson().toString()],
        for (final t in k.store.syncedTables) t: {for (final r in await k.store.readAll(t)) r['id']: r},
      };

  var stamp = 0;
  Op op(String table, String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor, String? hlc}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: fields, hlc: hlc ?? Hlc(1000 + stamp++, 0, 'kitchen').pack(), actor: actor);

  test('SPEC §7.2: a moving household of 2,000 rows is written in a few statements', () async {
    final trips = _Trips();
    final k = kernel(trips);
    final heard = <SeqOp>[];
    k.addListener((ops, _) => heard.addAll(ops));
    await k.maxSeq(); // opens the database
    trips.count = 0;

    final rows = [for (var i = 0; i < 2000; i++) {'id': 'e$i', 'title': 'Event $i', 'start_ms': i}];
    expect(await k.importSnapshot({'schema': kSchemaMajor, 'tables': {'events': rows}}), 2000);

    expect(trips.count, lessThan(30), reason: 'it was three for every row');
    expect([for (final o in heard) o.seq], [for (var i = 1; i <= 2000; i++) i]);
    expect(await k.store.readAll('events'), hasLength(2000));
    expect((await k.store.readRow('events', 'e1999'))!['sync_seq'], 2000);
  });

  test('SPEC §8.4.3: a full push of 500 ops is taken in a few statements', () async {
    final trips = _Trips();
    final k = kernel(trips);
    await k.maxSeq();
    trips.count = 0;
    final (accepted, rejected) = await k.accept(_kitchen, [for (var i = 0; i < 500; i++) op('notes', 'n$i', {'body': 'b$i'})]);
    expect((accepted.length, rejected.length), (500, 0));
    expect(trips.count, lessThan(10));
  });

  group('SPEC §8.4.3: a batch ends as its ops sent one by one', () {
    Future<void> same(List<Op> ops) async {
      final whole = kernel(), single = kernel();
      final (accepted, rejected) = await whole.accept(_kitchen, ops);
      final oneByOne = <String>[], refused = <String>[];
      for (final o in ops) {
        final (a, r) = await single.accept(_kitchen, [o]);
        oneByOne.addAll(a);
        refused.addAll([for (final x in r) '${x.opId} ${x.reason}']);
      }
      expect(accepted, oneByOne);
      expect([for (final x in rejected) '${x.opId} ${x.reason}'], refused);
      expect(await dump(whole), await dump(single));
    }

    test('rules that read what the batch itself wrote', () async {
      Op jar(String id, int delta, String reason) => op('ledger_entries', id, {
            'profile_id': 'ava',
            'currency': Currency.jar,
            'delta': delta,
            'reason': reason,
            'ref_table': 'rewards',
            'ref_id': 'rw-jar',
          }, kind: OpKind.insertOnly);
      const day = LocalDate(2026, 12, 27);
      final instance = choreInstanceId('chore-jar', day, 'ava');
      final twice = op('notes', 'n1', {'body': 'sent twice'});
      final ops = [
        // The first profile is anyone's to make; from then on it decides.
        op('profiles', 'mum', {'name': 'Mum', 'role': ProfileRole.adult}, actor: 'profile:mum'),
        op('profiles', 'ava', {'name': 'Ava', 'role': ProfileRole.child}, actor: 'profile:mum'),
        op('profiles', 'ava', {'role': ProfileRole.adult}, actor: 'profile:ava'),
        op('rewards', 'rw-jar', {'title': 'Jar surprise', 'kind': 'surprise', 'currency': Currency.jar, 'cost': 0, 'active': true}),
        op('chores', 'chore-jar', {'title': 'Jar', 'assignees': '["ava"]', 'stars': 0, 'jar': 10, 'sticker': false, 'active': true}),
        op('chore_instances', 'c1', {'status': ChoreStatus.approved}, actor: 'profile:mum'),
        op('chore_instances', 'c2', {'status': ChoreStatus.approved}, actor: 'profile:ava'),
        op('chore_instances', instance, {'chore_id': 'chore-jar', 'date': day.iso, 'profile_id': 'ava', 'status': ChoreStatus.done, 'completed_ms': 1000, 'completed_by': 'ava'}),
        op('ledger_entries', grantLedgerId('chore_instances', instance, Currency.jar), {
          'profile_id': 'ava',
          'currency': Currency.jar,
          'delta': 10,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': instance,
          'at_ms': 1000,
        }, kind: OpKind.insertOnly),
        jar('open1', -10, LedgerReason.jarReveal),
        jar('open2', -10, LedgerReason.jarReveal),
        twice,
        op('weather_reports', Ids.weather, {'data': '{}'}),
        op('notes', 'n2', {'body': 'no clock'}, hlc: 'nonsense'),
        twice,
        op('notes', 'n1', {'body': 'newer'}),
      ];
      await same(ops);
      final k = kernel();
      final (_, rejected) = await k.accept(_kitchen, ops);
      expect({for (final r in rejected) ops.firstWhere((o) => o.id == r.opId).rowId: r.reason}, {
        'ava': 'acl:approval_requires_adult',
        'c2': 'acl:approval_requires_adult',
        'open2': 'acl:approval_requires_adult',
        Ids.weather: 'hub_only',
        'n2': 'bad_hlc',
      });
    });

    for (var seed = 0; seed < 20; seed++) {
      test('seed $seed', () async {
        final r = Random(seed);
        final ops = <Op>[];
        for (var i = 0; i < 80; i++) {
          final hlc = Hlc(1000 + r.nextInt(20), r.nextInt(2), 'n${r.nextInt(3)}').pack();
          final actor = r.nextBool() ? 'profile:p${r.nextInt(3)}' : null;
          final row = '${r.nextInt(4)}';
          ops.add(switch (r.nextInt(5)) {
            0 => op('profiles', 'p${r.nextInt(3)}', {'name': 'N$i', if (r.nextBool()) 'role': r.nextBool() ? ProfileRole.adult : ProfileRole.child}, actor: actor, hlc: hlc),
            1 => op('ledger_entries', 'l${r.nextInt(12)}', {'profile_id': 'p0', 'currency': Currency.jar, 'delta': r.nextInt(12) - 6, 'reason': LedgerReason.jarReveal}, kind: OpKind.insertOnly, actor: actor, hlc: hlc),
            2 => op('notes', row, const {}, kind: OpKind.delete, hlc: hlc),
            3 when ops.isNotEmpty => ops[r.nextInt(ops.length)],
            _ => op('notes', row, {if (r.nextBool()) 'body': 'b$i', if (r.nextBool()) 'pinned': r.nextBool()}, hlc: hlc),
          });
        }
        await same(ops);
      });
    }
  });

  test('SPEC §8.4.6: of the weather reports in one write, the log keeps the last', () async {
    final k = kernel();
    Op weather(int n) => k.mutator.makeOp('weather_reports', Ids.weather, {'data': '{"n":$n}', 'fetched_ms': n});
    await k.write([weather(1)]);
    await k.write([weather(2), k.mutator.makeOp('notes', 'n1', {'body': 'kept'}), weather(3)]);
    expect([for (final o in await k.opsSince(0, role: DeviceRole.kitchen)) o.op.fields['fetched_ms'] ?? o.op.fields['body']], ['kept', 3]);
    expect((await k.store.readRow('weather_reports', Ids.weather))!['fetched_ms'], 3);
  });

  test('SPEC §8.4.3: a sequence number is never given twice, even after the log was emptied', () async {
    final k = kernel();
    List<Op> notes(int n) => [for (var i = 0; i < n; i++) k.mutator.makeOp('notes', 'n$i', {'body': newId()})];
    await k.write(notes(3));
    await k.db.delete(k.db.opLog).go();
    expect([for (final o in await k.write(notes(2))) o.seq], [4, 5]);
    expect([for (final o in await k.write(notes(1))) o.seq], [6]);
  });

  test('a write that fails half-way leaves nothing behind, in the log or the tables', () async {
    final k = kernel();
    final heard = <SeqOp>[];
    k.addListener((ops, _) => heard.addAll(ops));
    await expectLater(k.write([for (var i = 0; i < 600; i++) op('notes', 'n$i', {'body': 'b'}), op('no_such_table', 'x', {'a': 1})]), throwsA(isA<UnknownTableException>()));
    expect(await k.maxSeq(), 0);
    expect(await k.store.readAll('notes'), isEmpty);
    expect(heard, isEmpty);
  });
}
