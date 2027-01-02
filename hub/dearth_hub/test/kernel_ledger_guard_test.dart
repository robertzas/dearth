import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Wave-5 Hub policy regressions (SPEC §8.4.4, SEC-1): positive ledger grants
/// cannot be forged by paired devices, insertOnly is refused on mutable
/// tables, tombstones cannot be resurrected without an adult, and the
/// legitimate chore/routine/game flows still pass.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final key = 'k' * 64;
  late int now;
  late DearthDb db;
  late HubKernel kernel;
  final clocks = <String, HlcClock>{};

  const kitchen = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: false);
  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const custom = DeviceIdentity(deviceId: 'd-custom', role: DeviceRole.custom, admin: false);
  const adults = [kitchen, kid, custom];

  HlcClock clockFor(DeviceIdentity d) => clocks.putIfAbsent(d.deviceId, () {
        final c = HlcClock(d.deviceId, wallClock: () => now + 5000);
        if (kernel.clock.last != Hlc.zero(kernel.clock.node)) c.observe(kernel.clock.last);
        return c;
      });

  Op deviceOp(DeviceIdentity d, String table, String rowId, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) =>
      Op(id: newId(), table: table, rowId: rowId, kind: kind, fields: fields, hlc: clockFor(d).tick().pack(), actor: actor);

  Future<List<String>> rejections(DeviceIdentity d, List<Op> ops) async {
    final (_, rejected) = await kernel.accept(d, ops);
    return [for (final r in rejected) r.reason];
  }

  Future<void> seedAdult() async {
    await kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
    await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
  }

  String adultActor() {
    final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: kitchen.deviceId, untilMs: now + 60000);
    return 'profile:p-mom#$proof';
  }

  const day = LocalDate(2026, 12, 27);

  Future<String> seedChoreInstance(
    String choreId, {
    int stars = 5,
    int jar = 2,
    bool sticker = true,
    bool adult = false,
    bool needsApproval = false,
    String status = ChoreStatus.done,
    String? profileId = 'p-ava',
  }) async {
    await kernel.upsert('chores', choreId, {
      'title': choreId,
      'assignees': [?profileId],
      'stars': stars,
      'jar': jar,
      'sticker': sticker,
      'adult': adult,
      'needs_approval': needsApproval,
      'active': true,
    });
    final id = choreInstanceId(choreId, day, profileId);
    await kernel.upsert('chore_instances', id, {
      'chore_id': choreId,
      'date': day.iso,
      'profile_id': profileId,
      'status': status,
      'completed_ms': now,
      'completed_by': profileId ?? 'p-ava',
    });
    return id;
  }

  Future<Map<String, int>> balance(String? profile) async => balances(await db.select(db.ledgerEntries).get(), profile);

  bool truthy(Object? v) => v == true || v == 1;

  setUp(() {
    clocks.clear();
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now, proofKey: key);
  });

  tearDown(() => db.close());

  group('P1: positive ledger grants cannot be forged', () {
    test('kid-room, custom and non-admin kitchen cannot mint arbitrary star/jar/family/heart entries', () async {
      await seedAdult();
      final forged = <String, Map<String, Object?>>{
        'forge-star': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 99, 'reason': 'manual', 'at_ms': now},
        'forge-jar': {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': 50, 'reason': LedgerReason.chore, 'at_ms': now},
        'forge-family': {'profile_id': null, 'currency': Currency.family, 'delta': 20, 'reason': 'manual', 'at_ms': now},
        'forge-sticker': {'profile_id': 'p-ava', 'currency': Currency.sticker, 'delta': 10, 'reason': LedgerReason.routine, 'at_ms': now},
        'forge-heart': {'profile_id': 'p-ava', 'currency': Currency.heart, 'delta': 5, 'reason': 'manual', 'at_ms': now},
      };
      for (final MapEntry(key: rowId, value: fields) in forged.entries) {
        for (final d in adults) {
          final op = deviceOp(d, 'ledger_entries', rowId, fields, kind: OpKind.insertOnly, actor: 'profile:p-mom');
          expect(await rejections(d, [op]), isNotEmpty, reason: '$rowId $d');
          expect(await kernel.store.readRow('ledger_entries', rowId), isNull, reason: '$rowId writes no row');
        }
      }
      expect(await balance('p-ava'), isEmpty);
      expect(await balance(null), isEmpty);

      // The Hub's own writes remain trusted (demo seed, imports, integrations).
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'hub-grant', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 50, 'reason': 'demo'}, kind: OpKind.insertOnly),
      ]);
      expect((await kernel.store.readRow('ledger_entries', 'hub-grant'))!['delta'], 50);
    });

    test('SEC-1: delta-less or malformed ledger entries are rejected and cannot poison redemption debits or chore grants', () async {
      await seedAdult();
      await kernel.upsert('rewards', 'rw-sec1', {'title': 'Ice cream', 'cost': 5, 'currency': Currency.star, 'active': true});
      await kernel.upsert('redemptions', 'req-sec1', {'reward_id': 'rw-sec1', 'profile_id': 'p-ava', 'cost': 5, 'status': RedemptionStatus.pending, 'requested_ms': now});
      final poisonId = stableId('redeem', ['req-sec1']);
      final poisonFields = <String, Object?>{
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'reason': LedgerReason.redeem,
        'ref_table': 'redemptions',
        'ref_id': 'req-sec1',
        'at_ms': now,
      };

      // An omitted or null delta previously stored 0 and skipped every check.
      expect(await rejections(kid, [deviceOp(kid, 'ledger_entries', poisonId, poisonFields, kind: OpKind.insertOnly)]), ['ledger_grant_invalid']);
      expect(await kernel.store.readRow('ledger_entries', poisonId), isNull);
      expect(
        await rejections(kid, [deviceOp(kid, 'ledger_entries', 'null-delta', {...poisonFields, 'delta': null}, kind: OpKind.insertOnly)]),
        ['ledger_grant_invalid'],
      );
      expect(await kernel.store.readRow('ledger_entries', 'null-delta'), isNull);
      expect(
        await rejections(kid, [
          deviceOp(kid, 'ledger_entries', 'bad-reason', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 1, 'reason': 'mint', 'at_ms': now}, kind: OpKind.insertOnly),
        ]),
        ['ledger_grant_invalid'],
      );
      expect(
        await rejections(kid, [
          deviceOp(kid, 'ledger_entries', 'no-reason', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 1, 'at_ms': now}, kind: OpKind.insertOnly),
        ]),
        ['ledger_grant_invalid'],
      );
      expect(
        await rejections(kid, [
          deviceOp(kid, 'ledger_entries', 'no-currency', {'profile_id': 'p-ava', 'delta': 1, 'reason': 'manual', 'at_ms': now}, kind: OpKind.insertOnly),
        ]),
        ['ledger_grant_invalid'],
      );

      // A legacy Hub-written delta-less poison row still exists on some Hubs:
      // the adult approval must not commit an approved redemption without a
      // real debit.
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'legacy-redeem-poison', {...poisonFields}, kind: OpKind.insertOnly),
      ]);
      expect((await kernel.store.readRow('ledger_entries', 'legacy-redeem-poison'))!['delta'], 0);
      final actor = adultActor();
      final approval = [
        deviceOp(kitchen, 'redemptions', 'req-sec1', {'status': RedemptionStatus.approved, 'decided_by': 'p-mom', 'decided_ms': now}, actor: actor),
        deviceOp(
          kitchen,
          'ledger_entries',
          poisonId,
          {...poisonFields, 'delta': -5, 'by_profile_id': 'p-mom'},
          kind: OpKind.insertOnly,
          actor: actor,
        ),
      ];
      final (_, rejectedApproval) = await kernel.accept(kitchen, approval);
      expect(rejectedApproval, isNotEmpty);
      expect((await kernel.store.readRow('redemptions', 'req-sec1'))!['status'], RedemptionStatus.pending, reason: 'no approved redemption without its debit');
      expect(await kernel.store.readRow('ledger_entries', poisonId), isNull);

      // A delta-less chore-reference row is rejected; an old zero-delta poison
      // row does not shift the natural grant revision and block the reward.
      final inst = await seedChoreInstance('chore-zero-poison');
      final fakeRef = deviceOp(kid, 'ledger_entries', 'fake-chore-ref', {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [fakeRef]), ['ledger_grant_invalid']);
      expect(await kernel.store.readRow('ledger_entries', 'fake-chore-ref'), isNull);

      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'legacy-chore-poison', {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': now,
        }, kind: OpKind.insertOnly),
      ]);
      final grant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 5,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [grant]), isEmpty);
      expect((await balance('p-ava'))[Currency.star], 5);
    });

    test('chore/routine grants require the real source row, natural id and reward rules', () async {
      await seedAdult();
      final inst = await seedChoreInstance('chore-rules');
      Map<String, Object?> choreFields(String refId, {String? profile = 'p-ava', String currency = Currency.star, int delta = 5, String reason = LedgerReason.chore, int? at}) => {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': reason,
            'ref_table': 'chore_instances',
            'ref_id': refId,
            'at_ms': at ?? now,
          };
      final missing = grantLedgerId('chore_instances', 'missing', Currency.star);
      final natural = grantLedgerId('chore_instances', inst, Currency.star);
      final bad = <String, Map<String, Object?>>{
        'missing-source': {'id': missing, ...choreFields('missing')},
        'wrong-natural-id': {'id': 'forged-natural-id', ...choreFields(inst)},
        'wrong-delta': {'id': grantLedgerId('chore_instances', inst, Currency.jar), ...choreFields(inst, currency: Currency.jar, delta: 99)},
        'wrong-profile': {'id': natural, ...choreFields(inst, profile: 'p-ben')},
        'family-with-profile': {'id': grantLedgerId('chore_instances', inst, Currency.family), ...choreFields(inst, currency: Currency.family, delta: 1)},
        'bad-currency': {'id': grantLedgerId('chore_instances', inst, Currency.heart), ...choreFields(inst, currency: Currency.heart, delta: 1)},
        'wrong-ref-table': {'id': natural, ...choreFields(inst), 'ref_table': 'routines'},
      };
      for (final MapEntry(key: label, value: fields) in bad.entries) {
        final rowId = fields['id']! as String;
        final opFields = Map<String, Object?>.from(fields)..remove('id');
        for (final d in [kid, kitchen, custom]) {
          expect(await rejections(d, [deviceOp(d, 'ledger_entries', rowId, opFields, kind: OpKind.insertOnly)]), contains('ledger_grant_invalid'), reason: '$label $d');
          expect(await kernel.store.readRow('ledger_entries', rowId), isNull, reason: '$label writes no row');
        }
      }
      // Missing/inactive/adult/approval-gated definition or instance source.
      final pendingInst = await seedChoreInstance('chore-pending', status: ChoreStatus.pending);
      final pendingOp = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', pendingInst, Currency.star), choreFields(pendingInst), kind: OpKind.insertOnly);
      expect(await rejections(kid, [pendingOp]), ['ledger_grant_invalid']);
      final needsInst = await seedChoreInstance('chore-needs-ok', needsApproval: true);
      final needsOp = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', needsInst, Currency.star), choreFields(needsInst), kind: OpKind.insertOnly);
      expect(await rejections(kid, [needsOp]), ['ledger_grant_invalid']);
      final adultInst = await seedChoreInstance('chore-adult', adult: true);
      final adultOp = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', adultInst, Currency.star), choreFields(adultInst), kind: OpKind.insertOnly);
      expect(await rejections(kid, [adultOp]), ['ledger_grant_invalid']);
      // Routine grants need a real active routine and completed natural run.
      final run = routineRunId('routine-missing', day, 'p-ava');
      Op routineGrant(String ref, String currency, int delta, {String profile = 'p-ava'}) => deviceOp(
            kid,
            'ledger_entries',
            grantLedgerId('routine_runs', ref, currency),
            {
              'profile_id': profile,
              'currency': currency,
              'delta': delta,
              'reason': LedgerReason.routine,
              'ref_table': 'routine_runs',
              'ref_id': ref,
              'at_ms': now,
            },
            kind: OpKind.insertOnly,
          );
      expect(await rejections(kid, [routineGrant(run, Currency.star, 1)]), ['ledger_grant_invalid']);

      // Adult manual positive grants still work with a Hub-minted proof.
      final manual = deviceOp(kitchen, 'ledger_entries', 'adult-heart', {'profile_id': 'p-ava', 'currency': Currency.heart, 'delta': 1, 'reason': 'manual', 'at_ms': now}, kind: OpKind.insertOnly, actor: adultActor());
      expect(await rejections(kitchen, [manual]), isEmpty);
      expect((await kernel.store.readRow('ledger_entries', 'adult-heart'))!['delta'], 1);
      final kidWithProof = deviceOp(kid, 'ledger_entries', 'kid-heart', {'profile_id': 'p-ava', 'currency': Currency.heart, 'delta': 1, 'reason': 'manual', 'at_ms': now}, kind: OpKind.insertOnly, actor: adultActor());
      expect(await rejections(kid, [kidWithProof]), ['acl:approval_requires_adult']);
      expect(await kernel.store.readRow('ledger_entries', 'kid-heart'), isNull);
    });

    test('legitimate kid chore completion, approved chore, and routine completion flows are accepted', () async {
      await seedAdult();
      final inst = choreInstanceId('chore-toys', day, 'p-ava');
      final complete = <Op>[
        deviceOp(kid, 'chore_instances', inst, {
          'chore_id': 'chore-toys',
          'date': day.iso,
          'profile_id': 'p-ava',
          'status': ChoreStatus.done,
          'completed_ms': now,
          'completed_by': 'p-ava',
          'approved_by': null,
          'deleted': false,
        }),
      ];
      await kernel.upsert('chores', 'chore-toys', {
        'title': 'Toys',
        'assignees': ['p-ava'],
        'stars': 3,
        'jar': 2,
        'sticker': true,
        'active': true,
      });
      for (final (profile, currency, delta) in [('p-ava', Currency.star, 3), ('p-ava', Currency.jar, 2), ('p-ava', Currency.sticker, 1), (null, Currency.family, 1)]) {
        complete.add(deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, currency), {
          'profile_id': profile,
          'currency': currency,
          'delta': delta,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': now,
          'by_profile_id': 'p-ava',
          'note': 'Toys',
        }, kind: OpKind.insertOnly));
      }
      final (accepted, rejected) = await kernel.accept(kid, complete);
      expect(rejected, isEmpty);
      expect(accepted, hasLength(complete.length));
      expect(await balance('p-ava'), {Currency.star: 3, Currency.jar: 2, Currency.sticker: 1});
      expect(await balance(null), {Currency.family: 1});

      // Approval-required chore: kid completes, adult approves and gains grant.
      final approvalInst = choreInstanceId('chore-approval', day, 'p-ava');
      await kernel.upsert('chores', 'chore-approval', {
        'title': 'Potty',
        'assignees': ['p-ava'],
        'stars': 2,
        'jar': 0,
        'sticker': false,
        'needs_approval': true,
        'active': true,
      });
      final waiting = deviceOp(kid, 'chore_instances', approvalInst, {
        'chore_id': 'chore-approval',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
        'deleted': false,
      });
      expect(await rejections(kid, [waiting]), isEmpty);
      final staff = [
        deviceOp(kitchen, 'chore_instances', approvalInst, {'status': ChoreStatus.approved, 'approved_by': 'p-mom'}, actor: adultActor()),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', approvalInst, Currency.star), {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'delta': 2,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': approvalInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', approvalInst, Currency.family), {
          'profile_id': null,
          'currency': Currency.family,
          'delta': 1,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': approvalInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly),
      ];
      final (approvedAck, rejectedStaff) = await kernel.accept(kitchen, staff);
      expect([for (final r in rejectedStaff) r.reason], isEmpty);
      expect(approvedAck, hasLength(staff.length));
      expect(await balance('p-ava'), {Currency.star: 5, Currency.jar: 2, Currency.sticker: 1});
      expect(await balance(null), {Currency.family: 2});

      // Routine completion grants star + family once.
      await kernel.upsert('routines', 'routine-bed', {
        'title': 'Bedtime',
        'kind': 'bedtime',
        'profile_ids': ['p-ava'],
        'steps': [
          {'id': 's1', 'title': 'Bath'},
          {'id': 's2', 'title': 'Pajamas'},
        ],
        'rrule': 'FREQ=DAILY',
        'anchor_date': day.iso,
        'active': true,
      });
      final runId = routineRunId('routine-bed', day, 'p-ava');
      final routine = [
        deviceOp(kid, 'routine_runs', runId, {
          'routine_id': 'routine-bed',
          'date': day.iso,
          'profile_id': 'p-ava',
          'done_steps': '["s1","s2"]',
          'status': 'done',
          'started_ms': now,
          'completed_ms': now,
          'deleted': false,
        }),
        for (final (profile, currency) in [('p-ava', Currency.star), (null, Currency.family)])
          deviceOp(kid, 'ledger_entries', grantLedgerId('routine_runs', runId, currency), {
            'profile_id': profile,
            'currency': currency,
            'delta': 1,
            'reason': LedgerReason.routine,
            'ref_table': 'routine_runs',
            'ref_id': runId,
            'at_ms': now,
            'by_profile_id': 'p-ava',
          }, kind: OpKind.insertOnly),
      ];
      final (_, rejectedRoutine) = await kernel.accept(kid, routine);
      expect(rejectedRoutine, isEmpty);
      expect(await balance('p-ava'), {Currency.star: 6, Currency.jar: 2, Currency.sticker: 1});
      expect(await balance(null), {Currency.family: 3});
    });

    test('P1: a completion cannot grant twice without an undo, undo then re-grant works, and dates outside the window reject', () async {
      await seedAdult();
      final inst = await seedChoreInstance('chore-net');
      Map<String, Object?> starGrant() => {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': 5,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': inst,
            'at_ms': now,
          };
      final g0 = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star), starGrant(), kind: OpKind.insertOnly);
      expect(await rejections(kid, [g0]), isEmpty);
      final g1 = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star, 1), starGrant(), kind: OpKind.insertOnly);
      expect(await rejections(kid, [g1]), ['ledger_grant_invalid'], reason: 'net is already above zero');
      expect((await balance('p-ava'))[Currency.star], 5);
      final undo = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star, 1), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': -5,
        'reason': LedgerReason.undo,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [undo]), isEmpty);
      final g2 = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star, 2), starGrant(), kind: OpKind.insertOnly);
      expect(await rejections(kid, [g2]), isEmpty, reason: 'a fresh completion after undo grants again');
      expect((await balance('p-ava'))[Currency.star], 5);

      // Routine grants have the same one-net-grant rule.
      await kernel.upsert('routines', 'r-net', {
        'title': 'Net',
        'kind': 'custom',
        'profile_ids': ['p-ava'],
        'steps': [
          {'id': 's1', 'title': 'Step one'},
        ],
        'rrule': 'FREQ=DAILY',
        'anchor_date': day.iso,
        'active': true,
      });
      final runId = routineRunId('r-net', day, 'p-ava');
      final run = deviceOp(kid, 'routine_runs', runId, {
        'routine_id': 'r-net',
        'date': day.iso,
        'profile_id': 'p-ava',
        'done_steps': '["s1"]',
        'status': 'done',
        'started_ms': now,
        'completed_ms': now,
        'deleted': false,
      });
      Map<String, Object?> routineStar() => {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': 1,
            'reason': LedgerReason.routine,
            'ref_table': 'routine_runs',
            'ref_id': runId,
            'at_ms': now,
          };
      final rg0 = deviceOp(kid, 'ledger_entries', grantLedgerId('routine_runs', runId, Currency.star), routineStar(), kind: OpKind.insertOnly);
      expect(await rejections(kid, [run, rg0]), isEmpty);
      final rg1 = deviceOp(kid, 'ledger_entries', grantLedgerId('routine_runs', runId, Currency.star, 1), routineStar(), kind: OpKind.insertOnly);
      expect(await rejections(kid, [rg1]), ['ledger_grant_invalid']);
      expect((await balance('p-ava'))[Currency.star], 6);

      // A completion dated ~1000 days ago cannot mint stars.
      final oldDay = day.addDays(-1000);
      await kernel.upsert('chores', 'chore-old', {
        'title': 'Old',
        'assignees': ['p-ava'],
        'stars': 5,
        'jar': 0,
        'sticker': false,
        'active': true,
      });
      final oldInst = choreInstanceId('chore-old', oldDay, 'p-ava');
      await kernel.upsert('chore_instances', oldInst, {
        'chore_id': 'chore-old',
        'date': oldDay.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
      });
      final oldGrant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', oldInst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 5,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': oldInst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [oldGrant]), ['ledger_grant_invalid']);
      expect((await balance('p-ava'))[Currency.star], 6, reason: 'old-date grant wrote no stars');
    });

    test('P2: completing a chore freezes its reward terms across edits and deactivation; forged frozen terms reject', () async {
      await seedAdult();
      await kernel.upsert('chores', 'chore-five', {
        'title': 'Five',
        'assignees': ['p-ava'],
        'stars': 5,
        'jar': 2,
        'sticker': true,
        'needs_approval': false,
        'adult': false,
        'active': true,
      });
      final inst = choreInstanceId('chore-five', day, 'p-ava');
      final complete = <Op>[
        deviceOp(kid, 'chore_instances', inst, {
          'chore_id': 'chore-five',
          'date': day.iso,
          'profile_id': 'p-ava',
          'status': ChoreStatus.done,
          'completed_ms': now,
          'completed_by': 'p-ava',
          'approved_by': null,
          'reward_stars': 5,
          'reward_jar': 2,
          'reward_sticker': true,
          'reward_needs_approval': false,
          'deleted': false,
        }),
        for (final (profile, currency, delta) in [('p-ava', Currency.star, 5), ('p-ava', Currency.jar, 2), ('p-ava', Currency.sticker, 1), (null, Currency.family, 1)])
          deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, currency), {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': inst,
            'at_ms': now,
            'by_profile_id': 'p-ava',
          }, kind: OpKind.insertOnly),
      ];
      // Grown-up edits the chore down to 3 stars before the child reconnects.
      await kernel.upsert('chores', 'chore-five', {'stars': 3});
      expect(await rejections(kid, complete), isEmpty);
      expect(await balance('p-ava'), {Currency.star: 5, Currency.jar: 2, Currency.sticker: 1});
      expect(await balance(null), {Currency.family: 1});
      expect((await kernel.store.readRow('chore_instances', inst))!['reward_stars'], 5);

      // Approval waits while the chore is deactivated; the valid approval and
      // its frozen grant still commit together.
      await kernel.upsert('chores', 'chore-approve-off', {
        'title': 'ApproveOff',
        'assignees': ['p-ava'],
        'stars': 4,
        'jar': 0,
        'sticker': false,
        'needs_approval': true,
        'adult': false,
        'active': true,
      });
      final waitingInst = choreInstanceId('chore-approve-off', day, 'p-ava');
      final waiting = deviceOp(kid, 'chore_instances', waitingInst, {
        'chore_id': 'chore-approve-off',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
        'approved_by': null,
        'reward_stars': 4,
        'reward_jar': 0,
        'reward_sticker': false,
        'reward_needs_approval': true,
        'deleted': false,
      });
      expect(await rejections(kid, [waiting]), isEmpty);
      await kernel.upsert('chores', 'chore-approve-off', {'active': false});
      final actor = adultActor();
      final staff = [
        deviceOp(kitchen, 'chore_instances', waitingInst, {'status': ChoreStatus.approved, 'approved_by': 'p-mom'}, actor: actor),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', waitingInst, Currency.star), {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'delta': 4,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': waitingInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly, actor: actor),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', waitingInst, Currency.family), {
          'profile_id': null,
          'currency': Currency.family,
          'delta': 1,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': waitingInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly, actor: actor),
      ];
      expect(await rejections(kitchen, staff), isEmpty);
      expect((await kernel.store.readRow('chore_instances', waitingInst))!['status'], ChoreStatus.approved);
      expect(await balance('p-ava'), {Currency.star: 9, Currency.jar: 2, Currency.sticker: 1});

      // A kid cannot forge frozen reward terms that the chore never had.
      await kernel.upsert('chores', 'chore-forge-freeze', {
        'title': 'ForgeFreeze',
        'assignees': ['p-ava'],
        'stars': 2,
        'jar': 0,
        'sticker': false,
        'active': true,
      });
      final forgeInst = choreInstanceId('chore-forge-freeze', day, 'p-ava');
      final forged = deviceOp(kid, 'chore_instances', forgeInst, {
        'chore_id': 'chore-forge-freeze',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
        'reward_stars': 999,
        'reward_jar': 0,
        'reward_sticker': false,
        'reward_needs_approval': false,
      });
      expect(await rejections(kid, [forged]), ['ledger_grant_invalid']);
      expect(await kernel.store.readRow('chore_instances', forgeInst), isNull);
    });

    test('SEC-1: completion without frozen terms cannot claim an old reward version or bypass approval', () async {
      await seedAdult();
      // Originally 5 stars with no approval; later edited to 1 star and
      // approval required before the child completes.
      await kernel.upsert('chores', 'chore-history', {
        'title': 'History',
        'assignees': ['p-ava'],
        'stars': 5,
        'jar': 1,
        'sticker': true,
        'needs_approval': false,
        'active': true,
      });
      await kernel.upsert('chores', 'chore-history', {'stars': 1, 'jar': 0, 'sticker': false, 'needs_approval': true});
      final inst = choreInstanceId('chore-history', day, 'p-ava');
      final complete = deviceOp(kid, 'chore_instances', inst, {
        'chore_id': 'chore-history',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
      });
      final oldGrant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 5,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      final (_, rejected) = await kernel.accept(kid, [complete, oldGrant]);
      expect([for (final r in rejected) r.reason], ['ledger_grant_invalid']);
      expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.done);
      expect(await balance('p-ava'), isEmpty, reason: 'no historical 5-star reward without approval');
      // The edited 1-star grant is also refused while approval is required.
      final editedGrant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', inst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 1,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': inst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [editedGrant]), ['ledger_grant_invalid']);

      // A legacy no-frozen completion still grants the current definition.
      await kernel.upsert('chores', 'chore-current', {
        'title': 'Current',
        'assignees': ['p-ava'],
        'stars': 3,
        'jar': 0,
        'sticker': false,
        'needs_approval': false,
        'active': true,
      });
      final curInst = choreInstanceId('chore-current', day, 'p-ava');
      final curComplete = deviceOp(kid, 'chore_instances', curInst, {
        'chore_id': 'chore-current',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
      });
      final curGrant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', curInst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 3,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': curInst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [curComplete, curGrant]), isEmpty);
      expect((await balance('p-ava'))[Currency.star], 3);

      // A completion with current frozen terms still grants and keeps them.
      await kernel.upsert('chores', 'chore-frozen', {
        'title': 'Frozen',
        'assignees': ['p-ava'],
        'stars': 4,
        'jar': 1,
        'sticker': true,
        'needs_approval': false,
        'active': true,
      });
      final frozenInst = choreInstanceId('chore-frozen', day, 'p-ava');
      final frozenComplete = deviceOp(kid, 'chore_instances', frozenInst, {
        'chore_id': 'chore-frozen',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
        'reward_stars': 4,
        'reward_jar': 1,
        'reward_sticker': true,
        'reward_needs_approval': false,
      });
      final frozenGrant = deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', frozenInst, Currency.star), {
        'profile_id': 'p-ava',
        'currency': Currency.star,
        'delta': 4,
        'reason': LedgerReason.chore,
        'ref_table': 'chore_instances',
        'ref_id': frozenInst,
        'at_ms': now,
      }, kind: OpKind.insertOnly);
      expect(await rejections(kid, [frozenComplete, frozenGrant]), isEmpty);
      expect((await balance('p-ava'))[Currency.star], 7);
    });

    test('FR-KID-13/SEC-1: jar reveal only opens a child’s own full jar with a real surprise reward', () async {
      await seedAdult();
      await kernel.upsert('profiles', 'p-ben', {'name': 'Ben', 'role': ProfileRole.child});
      await kernel.upsert('rewards', 'rw-surprise', {'title': 'Park trip', 'kind': 'surprise', 'currency': Currency.jar, 'cost': 0, 'active': true});
      await kernel.upsert('rewards', 'rw-store', {'title': 'Ice cream', 'kind': 'store', 'currency': Currency.star, 'cost': 5, 'active': true});
      await kernel.upsert('settings', Ids.setting('household', 'kids.jarSize'), {'scope': 'household', 'key': 'kids.jarSize', 'value': '10'});
      await kernel.upsert('devices', kid.deviceId, {'name': 'Ava room', 'role': DeviceRole.kidRoom, 'owner_profile_id': 'p-ava'});
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'jar-ava-9', {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': 9, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
        kernel.mutator.makeOp('ledger_entries', 'jar-ben-10', {'profile_id': 'p-ben', 'currency': Currency.jar, 'delta': 10, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
      ]);
      Map<String, Object?> reveal({String profile = 'p-ava', int delta = -10, String refTable = 'rewards', String refId = 'rw-surprise', String currency = Currency.jar}) => {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': LedgerReason.jarReveal,
            'ref_table': refTable,
            'ref_id': refId,
            'at_ms': now,
          };
      Op jarOp(DeviceIdentity d, String id, Map<String, Object?> fields, {String? actor}) => deviceOp(d, 'ledger_entries', id, fields, kind: OpKind.insertOnly, actor: actor);
      const denied = ['acl:approval_requires_adult'];

      // Sibling's jar and an adult's jar cannot be opened from this kid room.
      expect(await rejections(kid, [jarOp(kid, 'sibling-jar', reveal(profile: 'p-ben'))]), denied);
      expect(await kernel.store.readRow('ledger_entries', 'sibling-jar'), isNull);
      expect(await rejections(kid, [jarOp(kid, 'adult-jar', reveal(profile: 'p-mom'))]), denied);
      // A sibling actor cannot open another child's jar either.
      expect(await rejections(kid, [jarOp(kid, 'actor-mismatch', reveal(), actor: 'profile:p-ben')]), denied);
      // Missing/unknown/non-surprise reward references are refused.
      expect(await rejections(kid, [jarOp(kid, 'no-reward', reveal(refId: 'missing-reward'))]), denied);
      expect(await rejections(kid, [jarOp(kid, 'bad-ref-table', reveal(refTable: 'chores'))]), denied);
      expect(await rejections(kid, [jarOp(kid, 'store-reward', reveal(refId: 'rw-store'))]), denied);
      // Under-full jar, wrong capacity delta and over-balance are refused.
      expect(await rejections(kid, [jarOp(kid, 'underfull', reveal())]), denied);
      expect(await rejections(kid, [jarOp(kid, 'wrong-delta', reveal(delta: -9))]), denied);
      expect(await rejections(kid, [jarOp(kid, 'wrong-currency', reveal(currency: Currency.star))]), denied);
      expect((await balance('p-ava'))[Currency.jar], 9);

      // Filling it to capacity lets the kid open her own jar for a surprise.
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'jar-ava-1', {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': 1, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
      ]);
      expect(await rejections(kid, [jarOp(kid, 'over-balance', reveal(delta: -11))]), denied);
      expect(await rejections(kid, [jarOp(kid, 'own-full', reveal())]), isEmpty);
      expect((await balance('p-ava'))[Currency.jar], 0);
      expect(await rejections(kid, [jarOp(kid, 'empty-again', reveal())]), denied);

      // A custom least-privilege display with the same owner is also bound.
      await kernel.upsert('devices', custom.deviceId, {'name': 'Kitchen kid', 'role': DeviceRole.custom, 'owner_profile_id': 'p-ava'});
      expect(await rejections(custom, [jarOp(custom, 'custom-sibling', reveal(profile: 'p-ben'))]), denied);
    });

    test('FR-KID-13/SEC-1: an unbound kid-room display cannot reveal another child’s full jar', () async {
      await seedAdult();
      await kernel.upsert('profiles', 'p-ben', {'name': 'Ben', 'role': ProfileRole.child});
      await kernel.upsert('rewards', 'rw-surprise', {'title': 'Park trip', 'kind': 'surprise', 'currency': Currency.jar, 'cost': 0, 'active': true});
      await kernel.upsert('settings', Ids.setting('household', 'kids.jarSize'), {'scope': 'household', 'key': 'kids.jarSize', 'value': '10'});
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'jar-ava-10', {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': 10, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
        kernel.mutator.makeOp('ledger_entries', 'jar-ben-10', {'profile_id': 'p-ben', 'currency': Currency.jar, 'delta': 10, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
      ]);
      Op reveal(DeviceIdentity d, String id, String profile, {String? actor}) => deviceOp(d, 'ledger_entries', id, {
            'profile_id': profile,
            'currency': Currency.jar,
            'delta': -10,
            'reason': LedgerReason.jarReveal,
            'ref_table': 'rewards',
            'ref_id': 'rw-surprise',
            'at_ms': now,
          }, kind: OpKind.insertOnly, actor: actor);
      const denied = ['acl:approval_requires_adult'];

      // No owner_profile_id binding: fail closed for both the sibling's and
      // even the named child's jar, with no client-claimed actor exemption.
      expect(await rejections(kid, [reveal(kid, 'unbound-ben', 'p-ben')]), denied);
      expect(await rejections(kid, [reveal(kid, 'unbound-ben-actor', 'p-ben', actor: 'profile:p-ben')]), denied);
      expect(await rejections(kid, [reveal(kid, 'unbound-ava', 'p-ava')]), denied);
      expect(await kernel.store.readRow('ledger_entries', 'unbound-ben'), isNull);

      // Once the Hub binds the display to Ava, her own full jar opens normally.
      await kernel.upsert('devices', kid.deviceId, {'name': 'Ava room', 'role': DeviceRole.kidRoom, 'owner_profile_id': 'p-ava'});
      expect(await rejections(kid, [reveal(kid, 'bound-ava', 'p-ava')]), isEmpty);
      expect(await rejections(kid, [reveal(kid, 'bound-ben', 'p-ben')]), denied);
      expect((await balance('p-ava'))[Currency.jar], 0);
      expect((await balance('p-ben'))[Currency.jar], 10);
    });

    test('P2: clearing frozen reward terms while still done or approved is refused; undo clears only when leaving complete', () async {
      await seedAdult();
      await kernel.upsert('chores', 'chore-freeze-clear', {
        'title': 'FreezeClear',
        'assignees': ['p-ava'],
        'stars': 5,
        'jar': 0,
        'sticker': false,
        'needs_approval': true,
        'adult': false,
        'active': true,
      });
      final waitingInst = choreInstanceId('chore-freeze-clear', day, 'p-ava');
      final complete = deviceOp(kid, 'chore_instances', waitingInst, {
        'chore_id': 'chore-freeze-clear',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
        'approved_by': null,
        'reward_stars': 5,
        'reward_jar': 0,
        'reward_sticker': false,
        'reward_needs_approval': true,
        'deleted': false,
      });
      expect(await rejections(kid, [complete]), isEmpty);

      Future<void> expectFrozen(String status) async {
        final row = (await kernel.store.readRow('chore_instances', waitingInst))!;
        expect(row['status'], status);
        expect(row['reward_stars'], 5);
        expect(row['reward_jar'], 0);
        expect(truthy(row['reward_sticker']), isFalse);
        expect(truthy(row['reward_needs_approval']), isTrue);
      }

      final allNull = <String, Object?>{
        'status': ChoreStatus.done,
        'reward_stars': null,
        'reward_jar': null,
        'reward_sticker': null,
        'reward_needs_approval': null,
      };
      expect(await rejections(kid, [deviceOp(kid, 'chore_instances', waitingInst, allNull)]), ['ledger_grant_invalid']);
      expect(await rejections(kid, [deviceOp(kid, 'chore_instances', waitingInst, const {'reward_stars': null})]), ['ledger_grant_invalid']);
      await expectFrozen(ChoreStatus.done);

      final actor = adultActor();
      final staff = [
        deviceOp(kitchen, 'chore_instances', waitingInst, {'status': ChoreStatus.approved, 'approved_by': 'p-mom'}, actor: actor),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', waitingInst, Currency.star), {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'delta': 5,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': waitingInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly, actor: actor),
        deviceOp(kitchen, 'ledger_entries', grantLedgerId('chore_instances', waitingInst, Currency.family), {
          'profile_id': null,
          'currency': Currency.family,
          'delta': 1,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': waitingInst,
          'at_ms': now,
          'by_profile_id': 'p-mom',
        }, kind: OpKind.insertOnly, actor: actor),
      ];
      expect(await rejections(kitchen, staff), isEmpty);
      await expectFrozen(ChoreStatus.approved);

      expect(await rejections(kid, [deviceOp(kid, 'chore_instances', waitingInst, {...allNull, 'status': ChoreStatus.approved})]), ['ledger_grant_invalid']);
      await expectFrozen(ChoreStatus.approved);

      final undoPayload = <String, Object?>{
        'status': ChoreStatus.pending,
        'completed_ms': null,
        'completed_by': null,
        'approved_by': null,
        'reward_stars': null,
        'reward_jar': null,
        'reward_sticker': null,
        'reward_needs_approval': null,
      };
      // Leaving complete without the ledger reversal stays refused and keeps
      // the frozen terms; only the authorized undo clears them.
      expect(await rejections(kid, [deviceOp(kid, 'chore_instances', waitingInst, undoPayload)]), ['acl:approval_requires_adult']);
      await expectFrozen(ChoreStatus.approved);

      await kernel.upsert('chores', 'chore-freeze-undo', {
        'title': 'FreezeUndo',
        'assignees': ['p-ava'],
        'stars': 3,
        'jar': 1,
        'sticker': true,
        'needs_approval': false,
        'adult': false,
        'active': true,
      });
      final undoInst = choreInstanceId('chore-freeze-undo', day, 'p-ava');
      const earned = [('p-ava', Currency.star, 3), ('p-ava', Currency.jar, 1), ('p-ava', Currency.sticker, 1), (null, Currency.family, 1)];
      final completion = <Op>[
        deviceOp(kid, 'chore_instances', undoInst, {
          'chore_id': 'chore-freeze-undo',
          'date': day.iso,
          'profile_id': 'p-ava',
          'status': ChoreStatus.done,
          'completed_ms': now,
          'completed_by': 'p-ava',
          'approved_by': null,
          'reward_stars': 3,
          'reward_jar': 1,
          'reward_sticker': true,
          'reward_needs_approval': false,
          'deleted': false,
        }),
        for (final (profile, currency, delta) in earned)
          deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', undoInst, currency), {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': undoInst,
            'at_ms': now,
            'by_profile_id': 'p-ava',
          }, kind: OpKind.insertOnly),
      ];
      expect(await rejections(kid, completion), isEmpty);
      expect(await rejections(kid, [deviceOp(kid, 'chore_instances', undoInst, undoPayload)]), ['acl:approval_requires_adult']);
      expect((await kernel.store.readRow('chore_instances', undoInst))!['reward_stars'], 3);

      final undoWithReversal = <Op>[
        deviceOp(kid, 'chore_instances', undoInst, undoPayload),
        for (final (profile, currency, delta) in earned)
          deviceOp(kid, 'ledger_entries', grantLedgerId('chore_instances', undoInst, currency, 1), {
            'profile_id': profile,
            'currency': currency,
            'delta': -delta,
            'reason': LedgerReason.undo,
            'ref_table': 'chore_instances',
            'ref_id': undoInst,
            'at_ms': now,
          }, kind: OpKind.insertOnly),
      ];
      expect(await rejections(kid, undoWithReversal), isEmpty);
      final cleared = (await kernel.store.readRow('chore_instances', undoInst))!;
      expect(cleared['status'], ChoreStatus.pending);
      expect(cleared['reward_stars'], isNull);
      expect(cleared['reward_jar'], isNull);
      expect(cleared['reward_sticker'], isNull);
      expect(cleared['reward_needs_approval'], isNull);
    });

    test('SEC-1: routine run grants require assigned kid, real step ids, due date and active-on-date routine', () async {
      await seedAdult();
      await kernel.upsert('profiles', 'p-ben', {'name': 'Ben', 'role': ProfileRole.child});
      Future<void> seedRoutine(
        String id, {
        List<String> profileIds = const ['p-ava'],
        String rrule = 'FREQ=DAILY',
        String? anchor,
        bool active = true,
      }) =>
          kernel.upsert('routines', id, {
            'title': id,
            'kind': 'custom',
            'profile_ids': profileIds,
            'steps': [
              {'id': 's1', 'title': 'One'},
              {'id': 's2', 'title': 'Two'},
            ],
            'rrule': rrule,
            'anchor_date': anchor ?? day.iso,
            'active': active,
          });
      (Op, Op) pair(String routineId, String profileId, {String done = '["s1","s2"]', LocalDate? on}) {
        final date = on ?? day;
        final runId = routineRunId(routineId, date, profileId);
        return (
          deviceOp(kid, 'routine_runs', runId, {
            'routine_id': routineId,
            'date': date.iso,
            'profile_id': profileId,
            'done_steps': done,
            'status': 'done',
            'started_ms': now,
            'completed_ms': now,
            'deleted': false,
          }),
          deviceOp(kid, 'ledger_entries', grantLedgerId('routine_runs', runId, Currency.star), {
            'profile_id': profileId,
            'currency': Currency.star,
            'delta': 1,
            'reason': LedgerReason.routine,
            'ref_table': 'routine_runs',
            'ref_id': runId,
            'at_ms': now,
          }, kind: OpKind.insertOnly),
        );
      }

      Future<void> refusedPair(String label, String routineId, String profileId, {String done = '["s1","s2"]'}) async {
        final (run, grant) = pair(routineId, profileId, done: done);
        final (_, rejected) = await kernel.accept(kid, [run, grant]);
        expect(rejected.map((r) => r.opId), unorderedEquals([run.id, grant.id]), reason: label);
        expect(await kernel.store.readRow('routine_runs', run.rowId), isNull, reason: label);
        expect(await kernel.store.readRow('ledger_entries', grant.rowId), isNull, reason: label);
      }

      await seedRoutine('r-unassigned');
      await refusedPair('unassigned kid', 'r-unassigned', 'p-ben');

      await seedRoutine('r-fake-step');
      await refusedPair('fake step id', 'r-fake-step', 'p-ava', done: '["s1","fake"]');

      await seedRoutine('r-not-due', rrule: 'FREQ=WEEKLY;BYDAY=MO', anchor: '2026-12-21');
      expect(isDueOn('FREQ=WEEKLY;BYDAY=MO', const LocalDate(2026, 12, 21), day), isFalse, reason: 'fixture day is a Sunday');
      await refusedPair('routine not due on date', 'r-not-due', 'p-ava');

      await seedRoutine('r-inactive');
      await kernel.upsert('routines', 'r-inactive', {'active': false});
      await refusedPair('routine deactivated on date', 'r-inactive', 'p-ava');

      // An empty profile_ids list means every kid, and a valid completion grants.
      await seedRoutine('r-all-kids', profileIds: const []);
      final (run, grant) = pair('r-all-kids', 'p-ben');
      final (_, rejectedValid) = await kernel.accept(kid, [run, grant]);
      expect(rejectedValid, isEmpty);
      expect((await balance('p-ben'))[Currency.star], 1);
    });

    test('P3: two devices recording the same completion accept both copies of the grant', () async {
      await seedAdult();
      final inst = await seedChoreInstance('chore-together');
      const kid2 = DeviceIdentity(deviceId: 'd-kid2', role: DeviceRole.kidRoom, admin: false);
      List<Op> grants(DeviceIdentity d) => [
            for (final (profile, currency, delta) in [('p-ava', Currency.star, 5), ('p-ava', Currency.jar, 2), ('p-ava', Currency.sticker, 1), (null, Currency.family, 1)])
              deviceOp(d, 'ledger_entries', grantLedgerId('chore_instances', inst, currency), {
                'profile_id': profile,
                'currency': currency,
                'delta': delta,
                'reason': LedgerReason.chore,
                'ref_table': 'chore_instances',
                'ref_id': inst,
                'at_ms': now,
                'by_profile_id': 'p-ava',
              }, kind: OpKind.insertOnly),
          ];
      expect(await rejections(kid, grants(kid)), isEmpty);
      expect(await rejections(kid2, grants(kid2)), isEmpty, reason: 'same natural grant rows converge insert-only');
      expect(await balance('p-ava'), {Currency.star: 5, Currency.jar: 2, Currency.sticker: 1});
      expect(await balance(null), {Currency.family: 1});
    });
  });

  group('P2: insertOnly is refused on mutable tables', () {
    test('insertOnly on chore_instances/redemptions/notes leaves the row and clocks unchanged', () async {
      await seedAdult();
      final inst = await seedChoreInstance('chore-insert');
      await kernel.upsert('redemptions', 'red-insert', {
        'reward_id': 'rw',
        'profile_id': 'p-ava',
        'cost': 4,
        'status': RedemptionStatus.approved,
        'decided_by': 'p-mom',
        'decided_ms': now,
      });
      final beforeChore = await kernel.store.readRow('chore_instances', inst);
      final beforeRedemption = await kernel.store.readRow('redemptions', 'red-insert');
      final oldHlc = Hlc(now - 100000, 0, 'old').pack();
      for (final d in [kid, custom, kitchen]) {
        final ops = [
          Op(id: newId(), table: 'chore_instances', rowId: inst, kind: OpKind.insertOnly, fields: const {}, hlc: oldHlc),
          Op(id: newId(), table: 'chore_instances', rowId: inst, kind: OpKind.insertOnly, fields: const {'status': ChoreStatus.done}, hlc: oldHlc),
          Op(id: newId(), table: 'redemptions', rowId: 'red-insert', kind: OpKind.insertOnly, fields: const {}, hlc: oldHlc),
          Op(id: newId(), table: 'notes', rowId: 'n-insert', kind: OpKind.insertOnly, fields: const {'body': 'x'}, hlc: oldHlc),
        ];
        for (final op in ops) {
          expect(await rejections(d, [op]), ['bad_op_kind'], reason: '${d.role} ${op.table}');
        }
      }
      expect(await kernel.store.readRow('chore_instances', inst), beforeChore);
      expect(await kernel.store.readRow('redemptions', 'red-insert'), beforeRedemption);
      expect(await kernel.store.readRow('notes', 'n-insert'), isNull);

      // Append-only tables still take insertOnly from paired roles.
      expect(
        await rejections(kid, [
          deviceOp(kid, 'feeling_entries', 'feel-1', {'profile_id': 'p-ava', 'feeling': 'happy', 'at_ms': now}, kind: OpKind.insertOnly),
        ]),
        isEmpty,
      );
      expect(await kernel.store.readRow('feeling_entries', 'feel-1'), isNotNull);
    });
  });

  group('P1/P2: tombstone resurrection needs an adult', () {
    test('deleted:false on tombstoned chore_instances/redemptions/profiles is refused for kid/custom/kitchen unless adult proof', () async {
      await seedAdult();
      final inst = await seedChoreInstance('chore-dead');
      await kernel.upsert('redemptions', 'red-dead', {'reward_id': 'rw', 'profile_id': 'p-ava', 'cost': 4, 'status': RedemptionStatus.pending});
      await kernel.delete('chore_instances', inst);
      await kernel.delete('redemptions', 'red-dead');
      await kernel.delete('profiles', 'p-ava');
      expect(truthy((await kernel.store.readRow('chore_instances', inst))!['deleted']), isTrue);
      expect(truthy((await kernel.store.readRow('redemptions', 'red-dead'))!['deleted']), isTrue);
      expect(truthy((await kernel.store.readRow('profiles', 'p-ava'))!['deleted']), isTrue);

      for (final table in ['chore_instances', 'redemptions', 'profiles']) {
        final rowId = table == 'chore_instances' ? inst : (table == 'redemptions' ? 'red-dead' : 'p-ava');
        for (final d in [kid, custom, kitchen]) {
          final expected = table == 'profiles' && d != kitchen ? ['acl:role'] : ['acl:approval_requires_adult'];
          expect(await rejections(d, [deviceOp(d, table, rowId, const {'deleted': false})]), expected, reason: '$table $d');
          expect(truthy((await kernel.store.readRow(table, rowId))!['deleted']), isTrue, reason: '$table $d stays tombstoned');
        }
      }

      final actor = adultActor();
      expect(await rejections(kitchen, [deviceOp(kitchen, 'chore_instances', inst, const {'deleted': false}, actor: actor)]), isEmpty);
      expect(await rejections(kitchen, [deviceOp(kitchen, 'redemptions', 'red-dead', const {'deleted': false}, actor: actor)]), isEmpty);
      expect(await rejections(kitchen, [deviceOp(kitchen, 'profiles', 'p-ava', const {'deleted': false}, actor: actor)]), isEmpty);
      expect(truthy((await kernel.store.readRow('chore_instances', inst))!['deleted']), isFalse);
      expect(truthy((await kernel.store.readRow('redemptions', 'red-dead'))!['deleted']), isFalse);
      expect(truthy((await kernel.store.readRow('profiles', 'p-ava'))!['deleted']), isFalse);
    });
  });
}
