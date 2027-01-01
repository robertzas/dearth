import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Finding 1: Hub accept must reject empty/unknown-only insertOnly ops so they
/// never leave a ghost ledger row that blocks the real chore grant.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int now;
  late DearthDb db;
  late HubKernel kernel;

  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const day = LocalDate(2026, 12, 27);

  setUp(() async {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now);
    await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
    await kernel.upsert('chores', 'chore-empty', {
      'title': 'Toys',
      'assignees': ['p-ava'],
      'stars': 3,
      'jar': 2,
      'sticker': true,
      'needs_approval': false,
      'active': true,
    });
    final inst = choreInstanceId('chore-empty', day, 'p-ava');
    await kernel.upsert('chore_instances', inst, {
      'chore_id': 'chore-empty',
      'date': day.iso,
      'profile_id': 'p-ava',
      'status': ChoreStatus.done,
      'completed_ms': now,
      'completed_by': 'p-ava',
    });
  });

  tearDown(() => db.close());

  test('finding 1: Hub rejects empty/unknown-only insertOnly and the later valid chore grant yields the expected balance', () async {
    final clock = HlcClock('d-kid', wallClock: () => now);
    final inst = choreInstanceId('chore-empty', day, 'p-ava');
    final starGrantId = grantLedgerId('chore_instances', inst, Currency.star);
    Op poison(String rowId, Map<String, Object?> fields) => Op(
          id: newId(),
          table: 'ledger_entries',
          rowId: rowId,
          kind: OpKind.insertOnly,
          fields: fields,
          hlc: clock.tick().pack(),
        );

    final empty = poison(starGrantId, const {});
    final unknown = poison('ghost-unknown', const {'from_the_future': 1});
    final (acceptedPoison, rejectedPoison) = await kernel.accept(kid, [empty, unknown]);
    expect(acceptedPoison, isEmpty);
    expect(rejectedPoison.map((r) => r.reason), ['append_only', 'append_only']);
    expect(await kernel.store.readRow('ledger_entries', starGrantId), isNull, reason: 'no ghost row at the natural grant id');
    expect(await kernel.store.readRow('ledger_entries', 'ghost-unknown'), isNull, reason: 'unknown-only insert writes no row');

    Map<String, Object?> grant(String? profile, String currency, int delta) => {
          'profile_id': profile,
          'currency': currency,
          'delta': delta,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': inst,
          'at_ms': now,
          'by_profile_id': 'p-ava',
          'note': 'chore-empty',
        };
    final valid = [
      Op(
        id: newId(),
        table: 'ledger_entries',
        rowId: starGrantId,
        kind: OpKind.insertOnly,
        fields: grant('p-ava', Currency.star, 3),
        hlc: clock.tick().pack(),
      ),
      for (final (profile, currency, delta) in [
        ('p-ava', Currency.jar, 2),
        ('p-ava', Currency.sticker, 1),
        (null, Currency.family, 1),
      ])
        Op(
          id: newId(),
          table: 'ledger_entries',
          rowId: grantLedgerId('chore_instances', inst, currency),
          kind: OpKind.insertOnly,
          fields: grant(profile, currency, delta),
          hlc: clock.tick().pack(),
        ),
    ];
    final (accepted, rejected) = await kernel.accept(kid, valid);
    expect(rejected, isEmpty);
    expect(accepted, hasLength(valid.length));
    expect((await kernel.store.readRow('ledger_entries', starGrantId))!['delta'], 3);
    expect(balances(await db.select(db.ledgerEntries).get(), 'p-ava'), {Currency.star: 3, Currency.jar: 2, Currency.sticker: 1});
    expect(balances(await db.select(db.ledgerEntries).get(), null), {Currency.family: 1});
  });
}
