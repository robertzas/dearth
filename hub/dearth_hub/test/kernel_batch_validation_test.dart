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

  test('malformed null on a non-nullable column is rejected before apply (no exception, no row)', () async {
    final clock = HlcClock(kid.deviceId, wallClock: () => hubNow);
    final badEvent = makeOp(clock, 'events', 'ev-null-title', {'title': null, 'start_ms': hubNow});
    final (acceptedEvent, rejectedEvent) = await kernel.accept(kid, [badEvent]);
    expect(acceptedEvent, isEmpty);
    expect(rejectedEvent.single.reason, 'bad_field');
    expect(await kernel.store.readRow('events', 'ev-null-title'), isNull);

    await kernel.upsert('chores', 'chore-null-status', {
      'title': 'Null status',
      'assignees': ['p-ava'],
      'stars': 1,
      'jar': 0,
      'sticker': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-null-status', day, 'p-ava');
    final badInstance = makeOp(clock, 'chore_instances', inst, {
      'chore_id': 'chore-null-status',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': null,
      'deleted': false,
    });
    final (acceptedInstance, rejectedInstance) = await kernel.accept(kid, [badInstance]);
    expect(acceptedInstance, isEmpty);
    expect(rejectedInstance.single.reason, 'bad_field');
    expect(await kernel.store.readRow('chore_instances', inst), isNull);
  });

  test('finding 7: coupled chore rules ignore later ops that will not apply (deleted:false candidate)', () async {
    await kernel.upsert('chores', 'chore-leave-bad', {
      'title': 'leave-bad',
      'assignees': ['p-ava'],
      'stars': 0,
      'jar': 0,
      'sticker': false,
      'needs_approval': false,
      'adult': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-leave-bad', day, 'p-ava');
    final completeClock = HlcClock(kid.deviceId, wallClock: () => t0);
    final complete = [
      makeOp(completeClock, 'chore_instances', inst, {
        'chore_id': 'chore-leave-bad',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': t0,
        'completed_by': 'p-ava',
        'reward_stars': 0,
        'reward_jar': 0,
        'reward_sticker': false,
        'reward_needs_approval': false,
        'deleted': false,
      }),
      makeOp(
        completeClock,
        'ledger_entries',
        grantLedgerId('chore_instances', inst, Currency.family),
        {
          'profile_id': null,
          'currency': Currency.family,
          'delta': 1,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': t0,
          'by_profile_id': 'p-ava',
        },
        kind: OpKind.insertOnly,
      ),
    ];
    final (_, rejectedComplete) = await kernel.accept(kid, complete);
    expect(rejectedComplete, isEmpty);
    expect(await bal(null), {Currency.family: 1});

    final laterClock = HlcClock(kid.deviceId, wallClock: () => t0 + 1000);
    final leave = makeOp(laterClock, 'chore_instances', inst, {
      'status': ChoreStatus.pending,
      'completed_ms': null,
      'completed_by': null,
      'approved_by': null,
      'reward_stars': null,
      'reward_jar': null,
      'reward_sticker': null,
      'reward_needs_approval': null,
    });
    final fakeUndo = makeOp(
      laterClock,
      'ledger_entries',
      grantLedgerId('chore_instances', inst, Currency.family, 1),
      {
        'profile_id': null,
        'currency': Currency.family,
        'delta': -1,
        'reason': LedgerReason.undo,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': t0 + 1000,
        'deleted': false,
      },
      kind: OpKind.insertOnly,
    );
    final (acceptedLeave, rejectedLeave) = await kernel.accept(kid, [leave, fakeUndo]);
    expect(acceptedLeave, isEmpty);
    expect({for (final r in rejectedLeave) r.opId: r.reason}, {leave.id: 'acl:approval_requires_adult', fakeUndo.id: 'append_only'});
    expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.done);
    expect(await bal(null), {Currency.family: 1});

    // The same filtering applies to an approval whose paired grant cannot apply.
    await kernel.upsert('chores', 'chore-approve-bad', {
      'title': 'approve-bad',
      'assignees': ['p-ava'],
      'stars': 2,
      'jar': 0,
      'sticker': false,
      'needs_approval': true,
      'adult': false,
      'active': true,
    });
    final approveInst = choreInstanceId('chore-approve-bad', day, 'p-ava');
    await kernel.upsert('chore_instances', approveInst, {
      'chore_id': 'chore-approve-bad',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': ChoreStatus.done,
      'completed_ms': t0,
      'completed_by': 'p-ava',
      'reward_stars': 2,
      'reward_jar': 0,
      'reward_sticker': false,
      'reward_needs_approval': true,
    });
    final approveClock = HlcClock(kitchenAdmin.deviceId, wallClock: () => t0 + 2000);
    final approval = makeOp(approveClock, 'chore_instances', approveInst, {
      'status': ChoreStatus.approved,
      'approved_by': 'p-mom',
    });
    final badGrant = makeOp(
      approveClock,
      'ledger_entries',
      grantLedgerId('chore_instances', approveInst, Currency.star),
      {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 2,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': approveInst,
        'at_ms': t0,
        'deleted': false,
      },
      kind: OpKind.insertOnly,
    );
    final (_, rejectedApproval) = await kernel.accept(kitchenAdmin, [approval, badGrant]);
    expect({for (final r in rejectedApproval) r.opId: r.reason}, {approval.id: 'ledger_grant_invalid', badGrant.id: 'append_only'});
    expect((await kernel.store.readRow('chore_instances', approveInst))!['status'], ChoreStatus.done);
    expect(await kernel.store.readRow('ledger_entries', grantLedgerId('chore_instances', approveInst, Currency.star)), isNull);
  });

  test('finding 7: a later op whose id is already in the log is acknowledged but cannot satisfy a coupled rule', () async {
    await kernel.upsert('chores', 'chore-leave-dup', {
      'title': 'leave-dup',
      'assignees': ['p-ava'],
      'stars': 0,
      'jar': 0,
      'sticker': false,
      'needs_approval': false,
      'adult': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-leave-dup', day, 'p-ava');
    final completeClock = HlcClock(kid.deviceId, wallClock: () => t0);
    final complete = [
      makeOp(completeClock, 'chore_instances', inst, {
        'chore_id': 'chore-leave-dup',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': t0,
        'completed_by': 'p-ava',
        'reward_stars': 0,
        'reward_jar': 0,
        'reward_sticker': false,
        'reward_needs_approval': false,
        'deleted': false,
      }),
      makeOp(
        completeClock,
        'ledger_entries',
        grantLedgerId('chore_instances', inst, Currency.family),
        {
          'profile_id': null,
          'currency': Currency.family,
          'delta': 1,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': t0,
          'by_profile_id': 'p-ava',
        },
        kind: OpKind.insertOnly,
      ),
    ];
    final (_, rejectedComplete) = await kernel.accept(kid, complete);
    expect(rejectedComplete, isEmpty);
    final logged = await kernel.write([kernel.mutator.makeOp('notes', 'seed-note', {'body': 'seed'})]);
    final reusedId = logged.single.op.id;

    final laterClock = HlcClock(kid.deviceId, wallClock: () => t0 + 1000);
    final leave = makeOp(laterClock, 'chore_instances', inst, {
      'status': ChoreStatus.pending,
      'completed_ms': null,
      'completed_by': null,
      'approved_by': null,
      'reward_stars': null,
      'reward_jar': null,
      'reward_sticker': null,
      'reward_needs_approval': null,
    });
    final duplicateUndo = Op(
      id: reusedId,
      table: 'ledger_entries',
      rowId: grantLedgerId('chore_instances', inst, Currency.family, 1),
      kind: OpKind.insertOnly,
      fields: {
        'profile_id': null,
        'currency': Currency.family,
        'delta': -1,
        'reason': LedgerReason.undo,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': t0 + 1000,
      },
      hlc: laterClock.tick().pack(),
    );
    final (acceptedLeave, rejectedLeave) = await kernel.accept(kid, [leave, duplicateUndo]);
    expect(acceptedLeave, [reusedId], reason: 'the already-logged op id is a duplicate ack');
    expect(rejectedLeave.map((r) => (r.opId, r.reason)), [(leave.id, 'acl:approval_requires_adult')]);
    expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.done);
    expect(await bal(null), {Currency.family: 1});

    await kernel.upsert('chores', 'chore-approve-dup', {
      'title': 'approve-dup',
      'assignees': ['p-ava'],
      'stars': 2,
      'jar': 0,
      'sticker': false,
      'needs_approval': true,
      'adult': false,
      'active': true,
    });
    final approveInst = choreInstanceId('chore-approve-dup', day, 'p-ava');
    await kernel.upsert('chore_instances', approveInst, {
      'chore_id': 'chore-approve-dup',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': ChoreStatus.done,
      'completed_ms': t0,
      'completed_by': 'p-ava',
      'reward_stars': 2,
      'reward_jar': 0,
      'reward_sticker': false,
      'reward_needs_approval': true,
    });
    final approveClock = HlcClock(kitchenAdmin.deviceId, wallClock: () => t0 + 2000);
    final approval = makeOp(approveClock, 'chore_instances', approveInst, {
      'status': ChoreStatus.approved,
      'approved_by': 'p-mom',
    });
    final duplicateGrant = Op(
      id: reusedId,
      table: 'ledger_entries',
      rowId: grantLedgerId('chore_instances', approveInst, Currency.star),
      kind: OpKind.insertOnly,
      fields: {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 2,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': approveInst,
        'at_ms': t0,
      },
      hlc: approveClock.tick().pack(),
    );
    final (acceptedApproval, rejectedApproval) = await kernel.accept(kitchenAdmin, [approval, duplicateGrant]);
    expect(acceptedApproval, [reusedId]);
    expect(rejectedApproval.map((r) => (r.opId, r.reason)), [(approval.id, 'ledger_grant_invalid')]);
    expect((await kernel.store.readRow('chore_instances', approveInst))!['status'], ChoreStatus.done);
    expect(await kernel.store.readRow('ledger_entries', grantLedgerId('chore_instances', approveInst, Currency.star)), isNull);
  });
}
