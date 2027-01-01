import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Hub-level chore completion/undo policy (FR-KID-03/13/14, SEC-1): the app's
/// real completeChoreOps + undoChoreOps shapes on least-privilege displays,
/// including offline-queued undo pairs delivered after reconnect.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int hubNow;
  late DearthDb db;
  late HubKernel kernel;

  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const kitchen = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: false);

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

  /// Mirrors apps/dearth_app kids_ops.dart completeChoreOps: a chore with
  /// 3 stars, 2 jar tokens, a sticker and the family drop by default. Uses
  /// the shared field builder so the frozen reward terms match the app.
  List<Op> completeOps(HlcClock clock, String choreId, {required int nowMs, int stars = 3, int jar = 2, bool sticker = true, bool needsApproval = false, int grantRevision = 0}) {
    final instanceId = choreInstanceId(choreId, day, 'p-ava');
    return [
      makeOp(
        clock,
        'chore_instances',
        instanceId,
        choreInstanceCompletionFields(
          choreId: choreId,
          date: day.iso,
          profileId: 'p-ava',
          completedBy: 'p-ava',
          completedMs: nowMs,
          rewardStars: stars,
          rewardJar: jar,
          rewardSticker: sticker,
          rewardNeedsApproval: needsApproval,
        ),
      ),
      for (final (pid, currency, delta) in <(String?, String, int)>[
        if (stars > 0) ('p-ava', Currency.star, stars),
        if (jar > 0) ('p-ava', Currency.jar, jar),
        if (sticker) ('p-ava', Currency.sticker, 1),
        (null, Currency.family, 1),
      ])
        makeOp(
          clock,
          'ledger_entries',
          grantLedgerId('chore_instances', instanceId, currency, grantRevision),
          {
            'profile_id': pid,
            'currency': currency,
            'delta': delta,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': instanceId,
            'at_ms': nowMs,
            'by_profile_id': 'p-ava',
            'note': choreId,
          },
          kind: OpKind.insertOnly,
        ),
    ];
  }

  /// Mirrors apps/dearth_app kids_ops.dart undoChoreOps: reverses every net
  /// positive grant group, including the family-currency drop, and clears the
  /// frozen reward terms through the shared field builder.
  List<Op> undoOps(HlcClock clock, String choreId, {required List<LedgerEntry> ledger, required int nowMs}) {
    final instanceId = choreInstanceId(choreId, day, 'p-ava');
    final mine = [for (final e in ledger) if (!e.deleted && e.refTable == 'chore_instances' && e.refId == instanceId) e];
    final net = <(String?, String), int>{};
    final count = <String, int>{};
    for (final e in mine) {
      net[(e.profileId, e.currency)] = (net[(e.profileId, e.currency)] ?? 0) + e.delta;
      count[e.currency] = (count[e.currency] ?? 0) + 1;
    }
    return [
      makeOp(clock, 'chore_instances', instanceId, choreInstanceUndoFields()),
      for (final MapEntry(key: (pid, currency), value: delta) in net.entries)
        if (delta > 0)
          makeOp(
            clock,
            'ledger_entries',
            grantLedgerId('chore_instances', instanceId, currency, count[currency]!),
            {
              'profile_id': pid,
              'currency': currency,
              'delta': -delta,
              'reason': LedgerReason.undo,
              'ref_table': 'chore_instances',
              'ref_id': instanceId,
              'at_ms': nowMs,
            },
            kind: OpKind.insertOnly,
          ),
    ];
  }

  Future<List<LedgerEntry>> ledger() => db.select(db.ledgerEntries).get();

  Future<void> seedChore(String id) => kernel.upsert('chores', id, {
        'title': id,
        'assignees': ['p-ava'],
        'stars': 3,
        'jar': 2,
        'sticker': true,
        'needs_approval': false,
        'adult': false,
        'active': true,
      });
  Future<Map<String, int>> bal(String? who) async => balances(await ledger(), who);

  Future<List<LedgerEntry>> localLedgerAfter(List<Op> complete) async {
    final localDb = DearthDb(NativeDatabase.memory());
    addTearDown(localDb.close);
    await SyncStore(localDb).applyOpsBulk(complete);
    return localDb.select(localDb.ledgerEntries).get();
  }

  test('P1: kid-room and non-admin kitchen completion + undo restores the family jar without rejection', () async {
    var deviceNow = t0;
    for (final device in [kid, kitchen]) {
      final clock = HlcClock(device.deviceId, wallClock: () => deviceNow);
      final choreId = 'chore-${device.deviceId}';
      await seedChore(choreId);
      deviceNow = t0;
      final complete = completeOps(clock, choreId, nowMs: deviceNow);
      final (acceptedComplete, rejectedComplete) = await kernel.accept(device, complete);
      expect(
        [for (final r in rejectedComplete) '${complete.firstWhere((o) => o.id == r.opId).table}/${complete.firstWhere((o) => o.id == r.opId).rowId}:${r.reason}'],
        isEmpty,
      );
      expect(acceptedComplete, [for (final o in complete) o.id]);
      expect(await bal('p-ava'), {Currency.star: 3, Currency.jar: 2, Currency.sticker: 1});
      expect(await bal(null), {Currency.family: 1});
      final instanceId = choreInstanceId(choreId, day, 'p-ava');
      Future<ChoreInstance> instance() async => (db.select(db.choreInstances)..where((t) => t.id.equals(instanceId))).getSingle();
      final completedRow = await instance();
      expect(
        (completedRow.status, completedRow.rewardStars, completedRow.rewardJar, completedRow.rewardSticker, completedRow.rewardNeedsApproval),
        (ChoreStatus.done, 3, 2, true, false),
        reason: 'completion stores its frozen reward terms',
      );

      deviceNow = t0 + 1000;
      final undo = undoOps(clock, choreId, ledger: await ledger(), nowMs: deviceNow);
      expect(undo.where((o) => o.fields['currency'] == Currency.family), hasLength(1));
      final (acceptedUndo, rejectedUndo) = await kernel.accept(device, undo);
      expect(rejectedUndo, isEmpty);
      expect(acceptedUndo, [for (final o in undo) o.id]);
      expect((await bal('p-ava')).values.every((v) => v == 0), isTrue);
      expect(await bal(null), {Currency.family: 0});
      expect((await kernel.store.readRow('chore_instances', instanceId))!['status'], ChoreStatus.pending);
      final undoneRow = await instance();
      expect(
        (undoneRow.status, undoneRow.rewardStars, undoneRow.rewardJar, undoneRow.rewardSticker, undoneRow.rewardNeedsApproval),
        (ChoreStatus.pending, null, null, null, null),
        reason: 'undo clears the frozen reward terms',
      );
    }
  });

  test('P1: a later completion after undo re-freezes the edited reward terms', () async {
    await seedChore('chore-refreeze');
    var deviceNow = t0;
    final clock = HlcClock(kid.deviceId, wallClock: () => deviceNow);
    final instanceId = choreInstanceId('chore-refreeze', day, 'p-ava');
    Future<ChoreInstance> instance() async => (db.select(db.choreInstances)..where((t) => t.id.equals(instanceId))).getSingle();

    final complete = completeOps(clock, 'chore-refreeze', nowMs: deviceNow);
    expect((await kernel.accept(kid, complete)).$2, isEmpty);
    final completed = await instance();
    expect(
      (completed.status, completed.rewardStars, completed.rewardJar, completed.rewardSticker, completed.rewardNeedsApproval),
      (ChoreStatus.done, 3, 2, true, false),
    );

    deviceNow = t0 + 1000;
    final undo = undoOps(clock, 'chore-refreeze', ledger: await ledger(), nowMs: deviceNow);
    expect((await kernel.accept(kid, undo)).$2, isEmpty);
    final undone = await instance();
    expect(
      (undone.status, undone.rewardStars, undone.rewardJar, undone.rewardSticker, undone.rewardNeedsApproval),
      (ChoreStatus.pending, null, null, null, null),
    );

    await kernel.upsert('chores', 'chore-refreeze', {'stars': 5, 'jar': 1, 'sticker': false});
    deviceNow = t0 + 2000;
    final recomplete = completeOps(clock, 'chore-refreeze', nowMs: deviceNow, stars: 5, jar: 1, sticker: false, grantRevision: 2);
    final (_, rejectedAgain) = await kernel.accept(kid, recomplete);
    expect(rejectedAgain, isEmpty);
    expect(await bal('p-ava'), {Currency.star: 5, Currency.jar: 1, Currency.sticker: 0});
    expect(await bal(null), {Currency.family: 1});
    final refrozen = await instance();
    expect(
      (refrozen.status, refrozen.rewardStars, refrozen.rewardJar, refrozen.rewardSticker, refrozen.rewardNeedsApproval),
      (ChoreStatus.done, 5, 1, false, false),
      reason: 're-completion freezes the edited terms',
    );
  });

  test('P1: another device cannot reverse the family grant without an adult', () async {
    await seedChore('chore-owned');
    var deviceNow = t0;
    final kidClock = HlcClock('d-kid', wallClock: () => deviceNow);
    final kitchenClock = HlcClock('d-kitchen', wallClock: () => deviceNow);
    final complete = completeOps(kidClock, 'chore-owned', nowMs: t0);
    expect([for (final r in (await kernel.accept(kid, complete)).$2) r.reason], isEmpty);

    deviceNow = t0 + 1000;
    final undo = undoOps(kitchenClock, 'chore-owned', ledger: await ledger(), nowMs: deviceNow);
    final (_, rejected) = await kernel.accept(kitchen, undo);
    expect({for (final r in rejected) r.reason}, {'acl:approval_requires_adult'});
    expect(await bal(null), {Currency.family: 1}, reason: 'the family jar stays until its own device undoes');
  });

  test('P2: offline-queued grant + undo delivered together 5 minutes later is accepted; stale or forged old undos are refused', () async {
    await seedChore('chore-queued');
    await seedChore('chore-split');
    await seedChore('chore-forged');
    await seedChore('chore-old');
    // Both ops were stamped at action time T on the device and reconnect 5
    // minutes later, arriving together: both are received now.
    var deviceNow = t0;
    final queuedClock = HlcClock('d-kid-queued', wallClock: () => deviceNow);
    final completeQueued = completeOps(queuedClock, 'chore-queued', nowMs: deviceNow);
    final offlineLedger = await localLedgerAfter(completeQueued);
    deviceNow = t0 + 1000;
    final undoQueued = undoOps(queuedClock, 'chore-queued', ledger: offlineLedger, nowMs: deviceNow);

    hubNow = t0 + 5 * 60 * 1000;
    final (_, rejectedQueued) = await kernel.accept(kid, [...completeQueued, ...undoQueued]);
    expect([for (final r in rejectedQueued) r.reason], isEmpty);
    expect(await bal('p-ava'), {Currency.star: 0, Currency.jar: 0, Currency.sticker: 0});
    expect(await bal(null), {Currency.family: 0});

    // The grant was received first, then the undo arrives 5 minutes later:
    // the Hub-recorded receipt age is beyond the 30 s undo window, so the
    // reversal is refused even though the client made it 2 s after the grant.
    deviceNow = t0;
    final splitClock = HlcClock('d-kid-split', wallClock: () => deviceNow);
    final completeSplit = completeOps(splitClock, 'chore-split', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, completeSplit)).$2, isEmpty);
    deviceNow = t0 + 2000;
    final splitLedger = await ledger();
    final undoSplit = undoOps(splitClock, 'chore-split', ledger: splitLedger, nowMs: deviceNow);
    hubNow = t0 + 5 * 60 * 1000;
    final (_, rejectedSplit) = await kernel.accept(kid, undoSplit.where((o) => o.table == 'ledger_entries').toList());
    expect({for (final r in rejectedSplit) r.reason}, {'acl:approval_requires_adult'});
    expect(await bal(null), {Currency.family: 1}, reason: 'the late reversal wrote no ledger row');

    // Forged old HLC/at_ms near the old grant: client stamps pass the 30 s
    // grant->undo check, but the grant's Hub receipt is already a minute old.
    deviceNow = t0;
    final forgedGrantClock = HlcClock(kid.deviceId, wallClock: () => deviceNow);
    final completeForged = completeOps(forgedGrantClock, 'chore-forged', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, completeForged)).$2, isEmpty);
    hubNow = t0 + 60 * 1000;
    final forgedUndoClock = HlcClock(kid.deviceId, wallClock: () => t0 + 1000);
    final forgedUndo = undoOps(forgedUndoClock, 'chore-forged', ledger: await ledger(), nowMs: t0 + 1000).where((o) => o.table == 'ledger_entries').toList();
    final beforeForged = (await ledger()).length;
    final (_, rejectedForged) = await kernel.accept(kid, forgedUndo);
    expect(rejectedForged, isNotEmpty);
    expect({for (final r in rejectedForged) r.reason}, {'acl:approval_requires_adult'});
    expect((await ledger()).length, beforeForged, reason: 'forged old undo writes no row');
    expect(await bal(null), {Currency.family: 2});

    // An undo created more than 30 seconds after its grant stays refused.
    deviceNow = t0;
    final oldClock = HlcClock('d-kid-old', wallClock: () => deviceNow);
    final completeOld = completeOps(oldClock, 'chore-old', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, completeOld)).$2, isEmpty);
    deviceNow = t0 + 31000;
    final undoOld = undoOps(oldClock, 'chore-old', ledger: await ledger(), nowMs: deviceNow);
    final (_, rejectedOld) = await kernel.accept(kid, undoOld.where((o) => o.table == 'ledger_entries').toList());
    expect(rejectedOld, isNotEmpty);
    expect({for (final r in rejectedOld) r.reason}, {'acl:approval_requires_adult'});
    expect(await bal(null), {Currency.family: 3}, reason: 'the stale reversal wrote no ledger row');
  });

  test('P3: a late undo pair is refused as a whole, so the chore is not reset while its stars stay', () async {
    await seedChore('chore-late-pair');
    var deviceNow = t0;
    final clock = HlcClock('d-kid-late', wallClock: () => deviceNow);
    final complete = completeOps(clock, 'chore-late-pair', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, complete)).$2, isEmpty);
    expect(await bal('p-ava'), {Currency.star: 3, Currency.jar: 2, Currency.sticker: 1});

    deviceNow = t0 + 10000;
    final undo = undoOps(clock, 'chore-late-pair', ledger: await ledger(), nowMs: deviceNow);
    hubNow = t0 + 60000; // delivered after the 30 s Hub-time undo window
    final (accepted, rejected) = await kernel.accept(kid, undo);
    expect(accepted, isEmpty);
    expect(rejected, hasLength(undo.length));
    expect({for (final r in rejected) r.reason}, {'acl:approval_requires_adult'});
    final inst = await kernel.store.readRow('chore_instances', choreInstanceId('chore-late-pair', day, 'p-ava'));
    expect(inst!['status'], ChoreStatus.done, reason: 'the chore stays completed when its reversal is refused');
    expect(await bal('p-ava'), {Currency.star: 3, Currency.jar: 2, Currency.sticker: 1});
    expect(await bal(null), {Currency.family: 1});
  });
}
