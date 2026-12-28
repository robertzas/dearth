import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Redemption approval validates frozen reward terms at the pending -> approved
/// transition so a reward edited/deleted while pending can never leave an
/// approved redemption without its paired stars debit (FR-KID-13/14, SEC-1).
void main() {
  const proofKey = 'kkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkkk';
  late int now;
  late DearthDb db;
  late HubKernel kernel;
  late HlcClock devClock;

  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const kitchen = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: false);

  setUp(() async {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now, proofKey: proofKey);
    devClock = HlcClock('d-kitchen', wallClock: () => now);
    await kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hashPin('2468', iterations: 1)});
    await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
    await kernel.write([
      kernel.mutator.makeOp('ledger_entries', 'g-stars', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 10, 'reason': LedgerReason.chore}, kind: OpKind.insertOnly),
    ]);
  });

  tearDown(() => db.close());

  Op op(String table, String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: fields, hlc: devClock.tick().pack(), actor: actor);

  String adultActor() {
    final proof = AdultProof.sign(proofKey, profileId: 'p-mom', deviceId: kitchen.deviceId, untilMs: now + 60000);
    return 'profile:p-mom#$proof';
  }

  Future<void> request(String id, String rewardId, {int cost = 5}) async {
    final (_, rejected) = await kernel.accept(kid, [
      op('redemptions', id, {
        'reward_id': rewardId,
        'profile_id': 'p-ava',
        'cost': cost,
        'status': RedemptionStatus.pending,
        'requested_ms': now,
      }),
    ]);
    expect(rejected, isEmpty);
  }

  /// decideRedemptionOps-shaped pair: status update then the stars debit.
  List<Op> approvalOps(String redemptionId, {int cost = 5}) => [
        op('redemptions', redemptionId, {
          'status': RedemptionStatus.approved,
          'decided_by': 'p-mom',
          'decided_ms': now,
        }, actor: adultActor()),
        op(
          'ledger_entries',
          stableId('redeem', [redemptionId]),
          {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': -cost,
            'reason': LedgerReason.redeem,
            'ref_table': 'redemptions',
            'ref_id': redemptionId,
            'at_ms': now,
            'by_profile_id': 'p-mom',
          },
          kind: OpKind.insertOnly,
          actor: adultActor(),
        ),
      ];

  Future<String?> statusOf(String id) async => (await kernel.store.readRow('redemptions', id))?['status'] as String?;

  test('reward cost edited or deleted while pending rejects approval and leaves no approved row/debit', () async {
    await kernel.upsert('rewards', 'rw-cost', {'title': 'Ice cream', 'cost': 5, 'currency': Currency.star});
    await request('req-cost', 'rw-cost');
    // Adult edits the reward from 5 to 4 while the request is pending.
    await kernel.upsert('rewards', 'rw-cost', {'cost': 4});
    final (_, rejected) = await kernel.accept(kitchen, approvalOps('req-cost'));
    expect(rejected, isNotEmpty);
    expect([for (final r in rejected) r.reason], contains('redemption_terms_changed'));
    expect(await statusOf('req-cost'), RedemptionStatus.pending, reason: 'no approved row');
    expect(await kernel.store.readRow('ledger_entries', stableId('redeem', ['req-cost'])), isNull);
    expect(balances(await db.select(db.ledgerEntries).get(), 'p-ava')[Currency.star], 10);

    // Deleting the reward before approval is refused the same way, even when
    // the approval status op arrives alone.
    await kernel.upsert('rewards', 'rw-delete', {'title': 'Park', 'cost': 5, 'currency': Currency.star});
    await request('req-delete', 'rw-delete');
    await kernel.delete('rewards', 'rw-delete');
    final statusOnly = op('redemptions', 'req-delete', {
      'status': RedemptionStatus.approved,
      'decided_by': 'p-mom',
      'decided_ms': now,
    }, actor: adultActor());
    final (_, rejectedDelete) = await kernel.accept(kitchen, [statusOnly]);
    expect([for (final r in rejectedDelete) r.reason], ['redemption_terms_changed']);
    expect(await statusOf('req-delete'), RedemptionStatus.pending);
    expect(await kernel.store.readRow('ledger_entries', stableId('redeem', ['req-delete'])), isNull);

    // Inactive reward is refused too.
    await kernel.upsert('rewards', 'rw-off', {'title': 'Movie', 'cost': 5, 'currency': Currency.star});
    await request('req-off', 'rw-off');
    await kernel.upsert('rewards', 'rw-off', {'active': false});
    final (_, rejectedOff) = await kernel.accept(kitchen, approvalOps('req-off'));
    expect([for (final r in rejectedOff) r.reason], contains('redemption_terms_changed'));
    expect(await statusOf('req-off'), RedemptionStatus.pending);

    // A reward switched from stars to another currency is refused as well.
    await kernel.upsert('rewards', 'rw-currency', {'title': 'Zoo', 'cost': 5, 'currency': Currency.star});
    await request('req-currency', 'rw-currency');
    await kernel.upsert('rewards', 'rw-currency', {'currency': Currency.family});
    final (_, rejectedCurrency) = await kernel.accept(kitchen, approvalOps('req-currency'));
    expect([for (final r in rejectedCurrency) r.reason], contains('redemption_terms_changed'));
    expect(await statusOf('req-currency'), RedemptionStatus.pending);
    expect(await kernel.store.readRow('ledger_entries', stableId('redeem', ['req-currency'])), isNull);
  });

  test('unchanged reward approves with exactly one matching debit', () async {
    await kernel.upsert('rewards', 'rw-ok', {'title': 'Extra story', 'cost': 5, 'currency': Currency.star});
    await request('req-ok', 'rw-ok');
    final (accepted, rejected) = await kernel.accept(kitchen, approvalOps('req-ok'));
    expect(rejected, isEmpty);
    expect(accepted, hasLength(2));
    expect(await statusOf('req-ok'), RedemptionStatus.approved);
    final debit = await kernel.store.readRow('ledger_entries', stableId('redeem', ['req-ok']));
    expect(debit, isNotNull);
    expect(debit!['delta'], -5);
    expect(balances(await db.select(db.ledgerEntries).get(), 'p-ava')[Currency.star], 5);

    // An approval cannot rewrite the frozen request terms to match a changed reward.
    await kernel.upsert('rewards', 'rw-rewrite', {'title': 'Reward', 'cost': 5, 'currency': Currency.star});
    await request('req-rewrite', 'rw-rewrite');
    final rewrite = op('redemptions', 'req-rewrite', {
      'status': RedemptionStatus.approved,
      'decided_by': 'p-mom',
      'decided_ms': now,
      'cost': 4,
    }, actor: adultActor());
    final (_, rejectedRewrite) = await kernel.accept(kitchen, [rewrite]);
    expect([for (final r in rejectedRewrite) r.reason], ['redemption_terms_changed']);
    expect(await statusOf('req-rewrite'), RedemptionStatus.pending);
  });
}
