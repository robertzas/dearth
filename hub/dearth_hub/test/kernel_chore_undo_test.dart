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

  /// Mirrors apps/dearth_app kids_ops.dart completeChoreOps for a chore with
  /// 3 stars, 2 jar tokens, a sticker and the family drop.
  List<Op> completeOps(HlcClock clock, String choreId, {required int nowMs}) {
    final instanceId = choreInstanceId(choreId, day, 'p-ava');
    return [
      makeOp(clock, 'chore_instances', instanceId, {
        'chore_id': choreId,
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': nowMs,
        'completed_by': 'p-ava',
        'approved_by': null,
        'deleted': false,
      }),
      for (final (pid, currency, delta) in [
        ('p-ava', Currency.star, 3),
        ('p-ava', Currency.jar, 2),
        ('p-ava', Currency.sticker, 1),
        (null, Currency.family, 1),
      ])
        makeOp(
          clock,
          'ledger_entries',
          grantLedgerId('chore_instances', instanceId, currency),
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
  /// positive grant group, including the family-currency drop.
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
      makeOp(clock, 'chore_instances', instanceId, {
        'status': ChoreStatus.pending,
        'completed_ms': null,
        'completed_by': null,
        'approved_by': null,
      }),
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

      deviceNow = t0 + 1000;
      final undo = undoOps(clock, choreId, ledger: await ledger(), nowMs: deviceNow);
      expect(undo.where((o) => o.fields['currency'] == Currency.family), hasLength(1));
      final (acceptedUndo, rejectedUndo) = await kernel.accept(device, undo);
      expect(rejectedUndo, isEmpty);
      expect(acceptedUndo, [for (final o in undo) o.id]);
      expect((await bal('p-ava')).values.every((v) => v == 0), isTrue);
      expect(await bal(null), {Currency.family: 0});
      expect((await kernel.store.readRow('chore_instances', choreInstanceId(choreId, day, 'p-ava')))!['status'], ChoreStatus.pending);
    }
  });

  test('P1: another device cannot reverse the family grant without an adult', () async {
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

  test('P2: offline-queued grant + undo delivered 5 minutes later is accepted; undo >30s after grant is refused', () async {
    // Both ops were stamped at action time T on the device and reconnect 5
    // minutes later, arriving together.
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

    // The grant was delivered first, then the device stayed offline with the
    // already-made undo until reconnect 5 minutes later.
    deviceNow = t0;
    final splitClock = HlcClock('d-kid-split', wallClock: () => deviceNow);
    final completeSplit = completeOps(splitClock, 'chore-split', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, completeSplit)).$2, isEmpty);
    deviceNow = t0 + 2000;
    final splitLedger = await ledger();
    final undoSplit = undoOps(splitClock, 'chore-split', ledger: splitLedger, nowMs: deviceNow);
    hubNow = t0 + 5 * 60 * 1000;
    expect((await kernel.accept(kid, undoSplit)).$2, isEmpty);
    expect(await bal('p-ava'), {Currency.star: 0, Currency.jar: 0, Currency.sticker: 0});
    expect(await bal(null), {Currency.family: 0});

    // An undo created more than 30 seconds after its grant stays refused.
    deviceNow = t0;
    final oldClock = HlcClock('d-kid-old', wallClock: () => deviceNow);
    final completeOld = completeOps(oldClock, 'chore-old', nowMs: deviceNow);
    hubNow = t0;
    expect((await kernel.accept(kid, completeOld)).$2, isEmpty);
    deviceNow = t0 + 31000;
    final undoOld = undoOps(oldClock, 'chore-old', ledger: await ledger(), nowMs: deviceNow);
    final (_, rejectedOld) = await kernel.accept(kid, undoOld);
    expect(rejectedOld, isNotEmpty);
    expect({for (final r in rejectedOld) r.reason}, {'acl:approval_requires_adult'});
    expect(await bal(null), {Currency.family: 1}, reason: 'the stale reversal wrote no ledger row');
  });
}
