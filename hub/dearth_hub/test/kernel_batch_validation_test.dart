import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Finding 7: coupled chore rules must validate over the whole logical push,
/// even when accept flushes writes in parts of 500.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int hubNow;
  late DearthDb db;
  late HubKernel kernel;

  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const kitchenAdmin = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: true);
  const day = LocalDate(2026, 12, 27);
  final t0 = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;

  setUp(() async {
    hubNow = t0;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => hubNow, proofKey: 'k' * 64);
    await kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
  });

  tearDown(() => db.close());

  Op makeOp(HlcClock clock, String table, String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: fields, hlc: clock.tick().pack(), actor: actor);

  Future<Map<String, int>> bal(String? who) async => balances(await db.select(db.ledgerEntries).get(), who);

  test('finding 7: 501-op push with a status change at 0 and its matching undo at 500 matches unsplit semantics', () async {
    await kernel.upsert('chores', 'chore-leave', {
      'title': 'chore-leave',
      'assignees': ['p-ava'],
      'stars': 3,
      'jar': 0,
      'sticker': false,
      'needs_approval': false,
      'adult': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-leave', day, 'p-ava');
    var deviceNow = t0;
    final clock = HlcClock(kid.deviceId, wallClock: () => deviceNow);
    final complete = [
      makeOp(clock, 'chore_instances', inst, {
        'chore_id': 'chore-leave',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': deviceNow,
        'completed_by': 'p-ava',
        'deleted': false,
      }),
      makeOp(
        clock,
        'ledger_entries',
        grantLedgerId('chore_instances', inst, Currency.star),
        {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'delta': 3,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': deviceNow,
          'by_profile_id': 'p-ava',
        },
        kind: OpKind.insertOnly,
      ),
    ];
    final (acceptedComplete, rejectedComplete) = await kernel.accept(kid, complete);
    expect(rejectedComplete, isEmpty);
    expect(acceptedComplete, hasLength(2));
    expect(await bal('p-ava'), {Currency.star: 3});

    deviceNow = t0 + 1000;
    final leave = makeOp(clock, 'chore_instances', inst, {
      'status': ChoreStatus.pending,
      'completed_ms': null,
      'completed_by': null,
      'approved_by': null,
    });
    final fillers = [
      for (var i = 0; i < 499; i++)
        makeOp(
          clock,
          'game_events',
          'filler-$i',
          {'profile_id': 'p-ava', 'game': 'bubbles'},
          kind: OpKind.insertOnly,
        ),
    ];
    final undo = makeOp(
      clock,
      'ledger_entries',
      grantLedgerId('chore_instances', inst, Currency.star, 1),
      {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': -3,
        'reason': LedgerReason.undo,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': deviceNow,
      },
      kind: OpKind.insertOnly,
    );
    final batch = [leave, ...fillers, undo];
    expect(batch, hasLength(501));
    expect(batch.last.id, undo.id);

    final (accepted, rejected) = await kernel.accept(kid, batch);
    expect(rejected, isEmpty, reason: 'the undo at index 500 satisfies the leave at index 0');
    expect(accepted, hasLength(batch.length));
    expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.pending);
    expect(await bal('p-ava'), {Currency.star: 0});
  });

  test('finding 7: approval at 0 with an invalid grant at 500 is rejected as a whole', () async {
    await kernel.upsert('chores', 'chore-approval', {
      'title': 'chore-approval',
      'assignees': ['p-ava'],
      'stars': 2,
      'jar': 0,
      'sticker': false,
      'needs_approval': true,
      'adult': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-approval', day, 'p-ava');
    await kernel.upsert('chore_instances', inst, {
      'chore_id': 'chore-approval',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': ChoreStatus.done,
      'completed_ms': t0,
      'completed_by': 'p-ava',
    });
    final clock = HlcClock(kitchenAdmin.deviceId, wallClock: () => hubNow + 5000);
    final approval = makeOp(clock, 'chore_instances', inst, {
      'status': ChoreStatus.approved,
      'approved_by': 'p-mom',
    });
    final fillers = [
      for (var i = 0; i < 499; i++) makeOp(clock, 'notes', 'approval-filler-$i', {'body': 'f$i'}),
    ];
    final badGrant = makeOp(
      clock,
      'ledger_entries',
      grantLedgerId('chore_instances', inst, Currency.star),
      {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 99,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': hubNow,
      },
      kind: OpKind.insertOnly,
    );
    final batch = [approval, ...fillers, badGrant];
    expect(batch, hasLength(501));

    final (accepted, rejected) = await kernel.accept(kitchenAdmin, batch);
    expect(accepted, hasLength(499), reason: 'only the 499 filler ops are accepted');
    expect(rejected.map((r) => r.opId), unorderedEquals([approval.id, badGrant.id]));
    expect(rejected.map((r) => r.reason), everyElement('ledger_grant_invalid'));
    expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.done,
        reason: 'the approval did not commit without its valid grant');
    expect(await db.select(db.ledgerEntries).get(), isEmpty);
    expect(await bal('p-ava'), isEmpty);
  });

  test('finding 7: approval at 0 with a valid grant at 500 is accepted as an unsplit batch', () async {
    await kernel.upsert('chores', 'chore-valid-far', {
      'title': 'chore-valid-far',
      'assignees': ['p-ava'],
      'stars': 2,
      'jar': 0,
      'sticker': false,
      'needs_approval': true,
      'adult': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-valid-far', day, 'p-ava');
    await kernel.upsert('chore_instances', inst, {
      'chore_id': 'chore-valid-far',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': ChoreStatus.done,
      'completed_ms': t0,
      'completed_by': 'p-ava',
    });
    final clock = HlcClock(kitchenAdmin.deviceId, wallClock: () => hubNow + 5000);
    final approval = makeOp(clock, 'chore_instances', inst, {
      'status': ChoreStatus.approved,
      'approved_by': 'p-mom',
    });
    final fillers = [
      for (var i = 0; i < 499; i++) makeOp(clock, 'notes', 'valid-filler-$i', {'body': 'f$i'}),
    ];
    final goodGrant = makeOp(
      clock,
      'ledger_entries',
      grantLedgerId('chore_instances', inst, Currency.star),
      {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 2,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': hubNow,
      },
      kind: OpKind.insertOnly,
    );
    final batch = [approval, ...fillers, goodGrant];
    final (accepted, rejected) = await kernel.accept(kitchenAdmin, batch);
    expect(rejected, isEmpty, reason: '${[for (final r in rejected) '${r.opId == approval.id ? 'approval' : r.opId == goodGrant.id ? 'grant' : r.opId}:${r.reason}']}');
    expect(accepted, hasLength(501));
    expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.approved);
    expect(await bal('p-ava'), {Currency.star: 2});
  });
}
