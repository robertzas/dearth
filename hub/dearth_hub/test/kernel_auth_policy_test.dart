import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Hub kernel adult-actor policy, destructive-op gating and own-device rows
/// (SEC-1/SEC-3/SEC-15, SPEC §8.4.4).
void main() {
  final key = 'k' * 64;
  late int now;
  late DearthDb db;
  late HubKernel kernel;
  late HlcClock devClock;

  setUp(() {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now, proofKey: key);
    devClock = HlcClock('dev', wallClock: () => now);
  });

  tearDown(() => db.close());

  const kitchen = DeviceIdentity(deviceId: 'd-kitchen', role: DeviceRole.kitchen, admin: false);
  const personal = DeviceIdentity(deviceId: 'd-phone', role: DeviceRole.personal, admin: false);
  const kid = DeviceIdentity(deviceId: 'd-kid', role: DeviceRole.kidRoom, admin: false);
  const custom = DeviceIdentity(deviceId: 'd-custom', role: DeviceRole.custom, admin: false);

  Op deviceOp(String table, String rowId, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) =>
      Op(id: newId(), table: table, rowId: rowId, kind: kind, fields: fields, hlc: devClock.tick().pack(), actor: actor);

  Future<List<String>> rejections(DeviceIdentity device, List<Op> ops) async {
    final (_, rejected) = await kernel.accept(device, ops);
    return [for (final r in rejected) r.reason];
  }

  Future<void> seedProfiles() async {
    await kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult});
    await kernel.upsert('profiles', 'p-dad', {'name': 'Dad', 'role': ProfileRole.adult});
  }

  group('adult proof policy', () {
    test('personal devices need a Hub-minted proof; devices.owner_profile_id grants no authority', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      // A personal device may not self-assign the owner binding on its row.
      const phone2 = DeviceIdentity(deviceId: 'd-phone2', role: DeviceRole.personal, admin: false);
      expect(await rejections(phone2, [deviceOp('devices', 'd-phone2', {'owner_profile_id': 'p-mom'})]), ['acl:role']);
      // Even when the Hub itself has written the binding, the client-supplied
      // actor still needs a proof (SEC-1: no writable-column exemption).
      await kernel.upsert('devices', 'd-phone', {'name': 'Phone', 'role': DeviceRole.personal, 'owner_profile_id': 'p-mom'});
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), ['acl:approval_requires_adult']);
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-dad')]), ['acl:approval_requires_adult']);
      // A proof bound to this device and profile still works.
      final proof = AdultProof.sign(key, profileId: 'p-dad', deviceId: 'd-phone', untilMs: now + 60000);
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci3', {'status': ChoreStatus.approved}, actor: 'profile:p-dad#$proof')]), isEmpty);
    });

    test('household with no adult PIN lets an adult actor act without a proof on non-restricted roles; adding a PIN requires one', () async {
      await seedProfiles();
      const entry = DeviceIdentity(deviceId: 'd-entry', role: DeviceRole.entry, admin: false);
      // No PIN configured: kitchen, entry and personal displays are open by
      // design (grownUpOpenProvider); a supplied adult actor needs no proof.
      for (final (i, device) in [kitchen, entry, personal].indexed) {
        expect(await rejections(device, [deviceOp('chore_instances', 'ci-nopin-$i', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), isEmpty, reason: device.role);
      }
      // Restricted roles never become adult actors, even without a PIN.
      expect(await rejections(kid, [deviceOp('chore_instances', 'ci-nopin-kid', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), ['acl:approval_requires_adult']);
      expect(await rejections(custom, [deviceOp('chore_instances', 'ci-nopin-custom', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), ['acl:approval_requires_adult']);
      // Chore/reward/routine definitions also stay open in a PIN-less household.
      expect(
        await rejections(personal, [
          deviceOp('chores', 'chore-nopin', {'title': 'Toys', 'stars': 1, 'jar': 0, 'sticker': false, 'needs_approval': false, 'active': true}, actor: 'profile:p-mom'),
        ]),
        isEmpty,
      );
      expect(await rejections(kitchen, [deviceOp('redemptions', 'r1', {'status': RedemptionStatus.approved}, actor: 'profile:p-mom')]), isEmpty);
      // Now a PIN exists on the Hub: the client-supplied actor alone is refused
      // on every non-restricted role, including personal devices.
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      for (final (i, device) in [kitchen, entry, personal].indexed) {
        expect(await rejections(device, [deviceOp('chore_instances', 'ci-pin-$i', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), ['acl:approval_requires_adult'], reason: device.role);
      }
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + 60000);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), isEmpty);
      final personalProof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-phone', untilMs: now + 60000);
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci3', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$personalProof')]), isEmpty);
    });

    test('proof creation window plus delivery grace is enforced against the Hub wall clock', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      final t0 = now;
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: t0 + AdultProof.ttl.inMilliseconds);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), isEmpty);
      // Past the 2-minute creation window but inside the delivery grace: an
      // op queued in the offline outbox still applies.
      now = t0 + AdultProof.ttl.inMilliseconds + 1;
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), isEmpty);
      // Past the grace, the proof is dead.
      now = t0 + AdultProof.ttl.inMilliseconds + AdultProof.deliveryGrace.inMilliseconds;
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci3', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), ['acl:approval_requires_adult']);
      final fresh = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + AdultProof.ttl.inMilliseconds);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci4', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$fresh')]), isEmpty);
    });

    test('P2: a valid approval delivered three minutes after the proof was minted is accepted with its grant', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      const day = LocalDate(2026, 12, 27);
      await kernel.upsert('chores', 'chore-delay', {
        'title': 'Delay',
        'assignees': ['p-ava'],
        'stars': 2,
        'jar': 0,
        'sticker': false,
        'needs_approval': true,
        'active': true,
      });
      await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
      final inst = choreInstanceId('chore-delay', day, 'p-ava');
      await kernel.upsert('chore_instances', inst, {
        'chore_id': 'chore-delay',
        'date': day.iso,
        'profile_id': 'p-ava',
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': 'p-ava',
      });
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + AdultProof.ttl.inMilliseconds);
      final actor = 'profile:p-mom#$proof';
      now += 3 * 60 * 1000;
      final (accepted, rejected) = await kernel.accept(kitchen, [
        deviceOp('chore_instances', inst, {'status': ChoreStatus.approved, 'approved_by': 'p-mom'}, actor: actor),
        deviceOp(
          'ledger_entries',
          grantLedgerId('chore_instances', inst, Currency.star),
          {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': 2,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': inst,
            'at_ms': now,
            'by_profile_id': 'p-mom',
          },
          kind: OpKind.insertOnly,
          actor: actor,
        ),
      ]);
      expect([for (final r in rejected) r.reason], isEmpty);
      expect(accepted, hasLength(2));
      expect((await kernel.store.readRow('chore_instances', inst))!['status'], ChoreStatus.approved);
      expect(balances(await db.select(db.ledgerEntries).get(), 'p-ava')[Currency.star], 2);
    });

    test('kid-room and custom devices are never adult actors, even with a proof', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kid', untilMs: now + 60000);
      expect(await rejections(kid, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), ['acl:approval_requires_adult']);
      final customProof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-custom', untilMs: now + 60000);
      expect(await rejections(custom, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$customProof')]), ['acl:approval_requires_adult']);
    });

    test('admin devices remain trusted without an actor', () async {
      await seedProfiles();
      const admin = DeviceIdentity(deviceId: 'd-admin', role: DeviceRole.kitchen, admin: true);
      expect(await rejections(admin, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved})]), isEmpty);
    });
  });

  group('deletes and tombstones go through the adult gate', () {
    test('profiles delete, deleted:true and archived:true need an adult actor/proof', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      for (final op in [
        deviceOp('profiles', 'p-dad', const {}, kind: OpKind.delete),
        deviceOp('profiles', 'p-dad', {'deleted': true}),
        deviceOp('profiles', 'p-dad', {'deleted': false}),
        deviceOp('profiles', 'p-dad', {'archived': true}),
      ]) {
        expect(await rejections(kitchen, [op]), ['acl:approval_requires_adult'], reason: op.toString());
      }
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + 60000);
      expect(await rejections(kitchen, [deviceOp('profiles', 'p-dad', {'archived': true}, actor: 'profile:p-mom#$proof')]), isEmpty);
      expect(await rejections(kitchen, [deviceOp('profiles', 'p-dad', {'deleted': true}, actor: 'profile:p-mom#$proof')]), isEmpty);
    });

    test('redemptions and chore_instances deletes/tombstones need an adult; kid-room/custom are refused', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      for (final table in ['redemptions', 'chore_instances']) {
        expect(await rejections(kitchen, [deviceOp(table, 'row1', const {}, kind: OpKind.delete)]), ['acl:approval_requires_adult'], reason: '$table delete');
        expect(await rejections(kitchen, [deviceOp(table, 'row1', {'deleted': true})]), ['acl:approval_requires_adult'], reason: '$table deleted field');
        expect(await rejections(kid, [deviceOp(table, 'row1', const {}, kind: OpKind.delete)]), ['acl:approval_requires_adult'], reason: 'kid $table delete');
        expect(await rejections(custom, [deviceOp(table, 'row1', {'deleted': true})]), ['acl:approval_requires_adult'], reason: 'custom $table deleted');
      }
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + 60000);
      expect(await rejections(kitchen, [deviceOp('redemptions', 'row2', const {}, kind: OpKind.delete, actor: 'profile:p-mom#$proof')]), isEmpty);
    });
  });

  group('chores, rewards and routines definitions need an adult once a PIN exists', () {
    const day = LocalDate(2026, 12, 27);

    Future<String> seedAdultPin() async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      return AdultProof.sign(key, profileId: 'p-mom', deviceId: kitchen.deviceId, untilMs: now + 60000);
    }

    test('a proof-less kitchen token cannot change or delete definitions or mint a forged grant; an adult proof can', () async {
      final proof = await seedAdultPin();
      await kernel.upsert('chores', 'chore-def', {
        'title': 'Toys',
        'assignees': ['p-ava'],
        'stars': 1,
        'jar': 0,
        'sticker': false,
        'needs_approval': true,
        'active': true,
      });
      await kernel.upsert('rewards', 'reward-def', {'title': 'Ice cream', 'kind': 'store', 'cost': 5, 'currency': Currency.star, 'active': true});
      await kernel.upsert('routines', 'routine-def', {
        'title': 'Bedtime',
        'kind': 'bedtime',
        'profile_ids': ['p-ava'],
        'steps': '[]',
        'rrule': 'FREQ=DAILY',
        'anchor_date': day.iso,
        'active': true,
      });

      final forbidden = <Op>[
        deviceOp('chores', 'chore-def', {'stars': 100000, 'needs_approval': false, 'active': true}),
        deviceOp('chores', 'chore-new', {'title': 'Mint', 'stars': 100000, 'needs_approval': false, 'active': true}),
        deviceOp('chores', 'chore-def', const {}, kind: OpKind.delete),
        deviceOp('chores', 'chore-def', {'deleted': true}),
        deviceOp('rewards', 'reward-def', {'cost': 0, 'currency': Currency.family, 'active': true}),
        deviceOp('rewards', 'reward-new', {'title': 'Mint', 'kind': 'store', 'cost': 0, 'currency': Currency.star, 'active': true}),
        deviceOp('rewards', 'reward-def', const {}, kind: OpKind.delete),
        deviceOp('rewards', 'reward-def', {'deleted': true}),
        deviceOp('routines', 'routine-def', {'title': 'Hacked', 'active': true}),
        deviceOp('routines', 'routine-new', {'title': 'Mint', 'kind': 'custom', 'profile_ids': jsonEncode(['p-ava']), 'steps': '[]', 'rrule': 'FREQ=DAILY', 'active': true}),
        deviceOp('routines', 'routine-def', const {}, kind: OpKind.delete),
        deviceOp('routines', 'routine-def', {'deleted': true}),
      ];
      for (final op in forbidden) {
        expect(await rejections(kitchen, [op]), ['acl:approval_requires_adult'], reason: op.toString());
      }
      expect((await kernel.store.readRow('chores', 'chore-def'))!['stars'], 1);
      expect((await kernel.store.readRow('chores', 'chore-def'))!['needs_approval'], 1);
      expect((await kernel.store.readRow('rewards', 'reward-def'))!['cost'], 5);
      expect((await kernel.store.readRow('routines', 'routine-def'))!['title'], 'Bedtime');
      expect(await kernel.store.readRow('chores', 'chore-new'), isNull);
      expect(await kernel.store.readRow('rewards', 'reward-new'), isNull);
      expect(await kernel.store.readRow('routines', 'routine-new'), isNull);

      // The exploit chain: forged frozen completion terms and a matching
      // grant are refused, as is a direct manual star mint.
      final inst = choreInstanceId('chore-def', day, 'p-ava');
      expect(
        await rejections(kitchen, [
          deviceOp('chore_instances', inst, {
            'chore_id': 'chore-def',
            'date': day.iso,
            'profile_id': 'p-ava',
            'status': ChoreStatus.done,
            'completed_ms': now,
            'completed_by': 'p-ava',
            'reward_stars': 100000,
            'reward_jar': 0,
            'reward_sticker': false,
            'reward_needs_approval': false,
          }),
        ]),
        ['ledger_grant_invalid'],
      );
      expect(
        await rejections(kitchen, [
          deviceOp(
            'ledger_entries',
            'forged-grant',
            {
              'profile_id': 'p-ava',
              'currency': Currency.star,
              'delta': 100000,
              'reason': LedgerReason.chore,
              'ref_table': 'chore_instances',
              'ref_id': inst,
              'at_ms': now,
            },
            kind: OpKind.insertOnly,
            actor: 'profile:p-mom',
          ),
        ]),
        ['ledger_grant_invalid'],
      );
      expect(
        await rejections(kitchen, [
          deviceOp(
            'ledger_entries',
            'forged-manual',
            {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 100000, 'reason': 'manual', 'at_ms': now},
            kind: OpKind.insertOnly,
            actor: 'profile:p-mom',
          ),
        ]),
        ['acl:approval_requires_adult'],
      );
      expect(await kernel.store.readRow('ledger_entries', 'forged-grant'), isNull);
      expect(await kernel.store.readRow('ledger_entries', 'forged-manual'), isNull);

      // A Hub-minted adult proof edits/creates/deletes definitions and can
      // explicitly grant stars (manual adjustments).
      final actor = 'profile:p-mom#$proof';
      expect(
        await rejections(kitchen, [
          deviceOp('chores', 'chore-def', {'stars': 2, 'needs_approval': false, 'active': true}, actor: actor),
          deviceOp('rewards', 'reward-new', {'title': 'Park', 'kind': 'store', 'cost': 3, 'currency': Currency.star, 'active': true}, actor: actor),
          deviceOp('routines', 'routine-def', const {}, kind: OpKind.delete, actor: actor),
          deviceOp(
            'ledger_entries',
            'adult-grant',
            {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 5, 'reason': 'manual', 'at_ms': now},
            kind: OpKind.insertOnly,
            actor: actor,
          ),
        ]),
        isEmpty,
      );
      expect((await kernel.store.readRow('chores', 'chore-def'))!['stars'], 2);
      expect((await kernel.store.readRow('rewards', 'reward-new'))!['cost'], 3);
      expect((await kernel.store.readRow('routines', 'routine-def'))!['deleted'], 1);
      expect((await kernel.store.readRow('ledger_entries', 'adult-grant'))!['delta'], 5);
    });

    test('First-Then/Choice board rows are still made without a PIN but putting them away needs an adult', () async {
      final proof = await seedAdultPin();
      final boardId = kidBoardId('p-ava');
      final board = deviceOp('routines', boardId, {
        'title': 'First, then',
        'kind': BoardKind.firstThen.id,
        'profile_ids': jsonEncode(['p-ava']),
        'steps': jsonEncode([
          {'id': 'a', 'title': 'Brush teeth', 'emoji': '🪥'},
          {'id': 'b', 'title': 'Story', 'emoji': '📖'},
        ]),
        'anchor_date': day.iso,
        'active': false,
        'deleted': false,
      });
      expect(await rejections(kitchen, [board]), isEmpty);
      expect((await kernel.store.readRow('routines', boardId))!['kind'], BoardKind.firstThen.id);
      expect(await rejections(kitchen, [deviceOp('routines', boardId, const {}, kind: OpKind.delete)]), ['acl:approval_requires_adult']);
      final actor = 'profile:p-mom#$proof';
      expect(await rejections(kitchen, [deviceOp('routines', boardId, const {}, kind: OpKind.delete, actor: actor)]), isEmpty);
      expect((await kernel.store.readRow('routines', boardId))!['deleted'], 1);
    });

    test('destructive deletes on family content need adult proof once a PIN exists; list items stay family-editable', () async {
      final proof = await seedAdultPin();
      await kernel.upsert('events', 'ev1', {'title': 'Swim', 'start_ms': now});
      await kernel.upsert('lists', 'l1', {'title': 'Shopping'});
      await kernel.upsert('notes', 'n1', {'body': 'Hi'});
      await kernel.upsert('recipes', 'r1', {'title': 'Soup'});
      await kernel.upsert('photo_items', 'p1', {'source_id': 's1', 'remote_id': 'r1.jpg'});
      await kernel.upsert('list_items', 'i1', {'list_id': 'l1', 'text': 'Milk'});
      final actor = 'profile:p-mom#$proof';
      for (final (table, id) in [('events', 'ev1'), ('lists', 'l1'), ('notes', 'n1'), ('recipes', 'r1'), ('photo_items', 'p1')]) {
        expect(await rejections(kitchen, [deviceOp(table, id, const {}, kind: OpKind.delete)]), ['acl:approval_requires_adult'], reason: '$table delete');
        expect(await rejections(kitchen, [deviceOp(table, id, {'deleted': true})]), ['acl:approval_requires_adult'], reason: '$table tombstone');
        expect(await kernel.store.readRow(table, id), isNotNull);
        expect(await rejections(kitchen, [deviceOp(table, id, const {}, kind: OpKind.delete, actor: actor)]), isEmpty, reason: '$table adult delete');
      }
      expect(await rejections(kitchen, [deviceOp('list_items', 'i1', const {}, kind: OpKind.delete)]), isEmpty);
      expect((await kernel.store.readRow('list_items', 'i1'))!['deleted'], 1);
    });

    test('a PIN-less household can still delete family content and edit definitions', () async {
      await seedProfiles();
      await kernel.upsert('notes', 'n1', {'body': 'Hi'});
      expect(await rejections(kitchen, [deviceOp('notes', 'n1', const {}, kind: OpKind.delete)]), isEmpty);
      expect(await rejections(personal, [deviceOp('chores', 'c1', {'title': 'Toys', 'stars': 2, 'active': true})]), isEmpty);
    });
  });

  group('profiles need an adult for every edit', () {
    test('first-run bootstrap works, but rename/avatar/kid_stage without a proof is rejected', () async {
      // No profiles yet: the first one may be created by the paired app.
      expect(await rejections(kitchen, [deviceOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult})]), isEmpty);
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      await kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child, 'kid_stage': KidStage.little});
      for (final fields in <Map<String, Object?>>[
        {'name': 'Mallory'},
        {'avatar_blob': jsonEncode({'sha': 'a' * 64, 'aspect': 1})},
        {'kid_stage': KidStage.prek},
        {'birthday': '2019-01-01'},
        {'emoji': '😈'},
      ]) {
        expect(await rejections(kitchen, [deviceOp('profiles', 'p-ava', fields, actor: 'profile:p-mom')]), ['acl:approval_requires_adult'], reason: '$fields');
      }
      final row = await kernel.store.readRow('profiles', 'p-ava');
      expect(row!['name'], 'Ava');
      expect(row['kid_stage'], KidStage.little);
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + 60000);
      expect(await rejections(kitchen, [deviceOp('profiles', 'p-ava', {'name': 'Ava B.'}, actor: 'profile:p-mom#$proof')]), isEmpty);
      expect((await kernel.store.readRow('profiles', 'p-ava'))!['name'], 'Ava B.');
    });
  });

  group('first-run profile bootstrap', () {
    test('accepts an ordinary first profile with explicit deleted:false/archived:false', () async {
      expect(
        await rejections(kitchen, [deviceOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'deleted': false, 'archived': false})]),
        isEmpty,
      );
      final row = await kernel.store.readRow('profiles', 'p-mom');
      expect(row!['name'], 'Mom');
      expect(row['deleted'], 0);
    });

    test('actor id not yet in profiles also bootstraps with deleted:false', () async {
      expect(
        await rejections(kitchen, [deviceOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'deleted': false}, actor: 'profile:p-mom')]),
        isEmpty,
      );
    });

    test('first-run bootstrap still rejects deleted:true, archived:true and delete', () async {
      for (final op in [
        deviceOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'deleted': true}),
        deviceOp('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'archived': true}),
        deviceOp('profiles', 'p-mom', const {}, kind: OpKind.delete),
      ]) {
        expect(await rejections(kitchen, [op]), ['acl:approval_requires_adult'], reason: op.toString());
        expect(await kernel.store.readRow('profiles', 'p-mom'), isNull);
      }
    });
  });

  group('ledger adult gate cannot be bypassed by type or reason tricks', () {
    Op entry(String id, Map<String, Object?> fields, {String? actor}) => deviceOp('ledger_entries', id, fields, kind: OpKind.insertOnly, actor: actor);

    const day = LocalDate(2026, 12, 27);

    Future<String> seedChoreInstance(
      String choreId, {
      int stars = 5,
      int jar = 0,
      bool sticker = false,
      String? profileId = 'p-ava',
      String? completedBy = 'p-ava',
      bool adult = false,
    }) async {
      await kernel.upsert('chores', choreId, {
        'title': choreId,
        'assignees': [?profileId],
        'stars': stars,
        'jar': jar,
        'sticker': sticker,
        'adult': adult,
        'active': true,
      });
      final instanceId = choreInstanceId(choreId, day, profileId);
      await kernel.upsert('chore_instances', instanceId, {
        'chore_id': choreId,
        'date': day.iso,
        'profile_id': profileId,
        'status': ChoreStatus.done,
        'completed_ms': now,
        'completed_by': ?completedBy,
      });
      return instanceId;
    }

    test('string and non-integral deltas are rejected before policy, with no row written', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      for (final device in [kid, kitchen]) {
        for (final delta in <Object>['-100', true, -1.5]) {
          final op = entry('l-string', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': delta, 'reason': 'manual'}, actor: 'profile:p-mom');
          expect(await rejections(device, [op]), ['ledger_grant_invalid'], reason: '$device $delta');
          expect(await kernel.store.readRow('ledger_entries', 'l-string'), isNull, reason: 'rejected op writes no row');
        }
      }
      // An integral JSON double is normalized to int and still gated.
      expect(
        await rejections(kitchen, [entry('l-double', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5.0, 'reason': 'manual'}, actor: 'profile:p-mom')]),
        ['acl:approval_requires_adult'],
      );
      expect(await kernel.store.readRow('ledger_entries', 'l-double'), isNull);
    });

    test('forged redeem and undo entries need an adult unless they match Hub state', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      await kernel.upsert('rewards', 'rw1', {'title': 'Ice cream', 'cost': 5, 'currency': Currency.star});
      await kernel.upsert('redemptions', 'r1', {'reward_id': 'rw1', 'profile_id': 'p-ava', 'cost': 5, 'status': RedemptionStatus.approved, 'decided_by': 'p-mom', 'decided_ms': now});
      final instanceId = await seedChoreInstance('chore-ci1');
      final grantId = grantLedgerId('chore_instances', instanceId, Currency.star);
      expect(
        await rejections(kid, [
          entry(grantId, {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': 5,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': instanceId,
            'at_ms': now,
          }),
        ]),
        isEmpty,
      );

      final forged = <String, Map<String, Object?>>{
        'redeem-forged-ref': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'missing'},
        'redeem-wrong-cost': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -50, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'redeem-wrong-profile': {'profile_id': 'p-ben', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'redeem-wrong-currency': {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'undo-no-grant': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': 'ci-missing', 'at_ms': now},
        'undo-over-grant': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -6, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': instanceId, 'at_ms': now},
        'undo-no-ref': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo, 'at_ms': now},
      };
      for (final MapEntry(key: rowId, value: fields) in forged.entries) {
        for (final device in [kid, kitchen]) {
          expect(await rejections(device, [entry(rowId, fields)]), ['acl:approval_requires_adult'], reason: '$rowId $device');
          expect(await kernel.store.readRow('ledger_entries', rowId), isNull, reason: '$rowId writes no row');
        }
      }

      // Real relationships are exempt: an approved redemption's natural row
      // and an undo that is the exact same-device reversal of a recent grant.
      final redeemId = stableId('redeem', ['r1']);
      expect(
        await rejections(kid, [
          entry(redeemId, {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'}),
        ]),
        isEmpty,
      );
      // A second debit against the same approved redemption is gated again.
      expect(
        await rejections(kitchen, [
          entry('redeem-again', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'}, actor: 'profile:p-mom'),
        ]),
        ['acl:approval_requires_adult'],
      );
      expect(await kernel.store.readRow('ledger_entries', 'redeem-again'), isNull);
      expect(
        await rejections(kid, [
          entry(grantLedgerId('chore_instances', instanceId, Currency.star, 1), {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': -5,
            'reason': LedgerReason.undo,
            'ref_table': 'chore_instances',
            'ref_id': instanceId,
            'at_ms': now,
          }),
        ]),
        isEmpty,
      );
    });

    test('redeem: requests are bound to a reward and approved terms cannot be mutated without an adult', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'seed-redeem-stars', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': 10, 'reason': 'demo', 'at_ms': now}, kind: OpKind.insertOnly),
      ]);
      await kernel.upsert('rewards', 'rw1', {'title': 'Ice cream', 'cost': 5, 'currency': Currency.star});
      await kernel.upsert('rewards', 'rw-off', {'title': 'Old', 'cost': 2, 'currency': Currency.star, 'active': false});

      final badRequests = <String, Map<String, Object?>>{
        'req-wrong-cost': {'reward_id': 'rw1', 'profile_id': 'p-ava', 'cost': 1, 'status': RedemptionStatus.pending},
        'req-missing-reward': {'reward_id': 'rw-missing', 'profile_id': 'p-ava', 'cost': 5, 'status': RedemptionStatus.pending},
        'req-inactive-reward': {'reward_id': 'rw-off', 'profile_id': 'p-ava', 'cost': 2, 'status': RedemptionStatus.pending},
        'req-bad-status': {'reward_id': 'rw1', 'profile_id': 'p-ava', 'cost': 5, 'status': 'weird'},
        'req-cost-no-reward': {'profile_id': 'p-ava', 'cost': 5, 'status': RedemptionStatus.pending},
      };
      for (final MapEntry(key: id, value: fields) in badRequests.entries) {
        for (final device in [kid, kitchen]) {
          expect(await rejections(device, [deviceOp('redemptions', id, fields)]), ['acl:approval_requires_adult'], reason: '$id $device');
          expect(await kernel.store.readRow('redemptions', id), isNull, reason: '$id writes no row');
        }
      }
      // A matching pending request is the kid's legitimate flow.
      expect(
        await rejections(kid, [
          deviceOp('redemptions', 'req-ok', {'reward_id': 'rw1', 'profile_id': 'p-ava', 'cost': 5, 'status': RedemptionStatus.pending, 'requested_ms': now}),
        ]),
        isEmpty,
      );

      await kernel.upsert('rewards', 'rw2', {'title': 'Park', 'cost': 4, 'currency': Currency.star});
      await kernel.upsert('redemptions', 'r-appr', {'reward_id': 'rw2', 'profile_id': 'p-ava', 'cost': 4, 'status': RedemptionStatus.approved, 'decided_by': 'p-mom', 'decided_ms': now});
      for (final fields in <Map<String, Object?>>[
        {'cost': 1},
        {'profile_id': 'p-ben'},
        {'reward_id': 'rw1'},
        {'status': RedemptionStatus.pending},
        {'status': RedemptionStatus.declined},
        {'requested_ms': 1},
      ]) {
        expect(await rejections(kid, [deviceOp('redemptions', 'r-appr', fields)]), ['acl:approval_requires_adult'], reason: '$fields');
        expect(await rejections(kitchen, [deviceOp('redemptions', 'r-appr', fields)]), ['acl:approval_requires_adult'], reason: 'kitchen $fields');
      }
      final unchanged = await kernel.store.readRow('redemptions', 'r-appr');
      expect(unchanged!['cost'], 4);
      expect(unchanged['profile_id'], 'p-ava');
      expect(unchanged['reward_id'], 'rw2');
      expect(unchanged['status'], RedemptionStatus.approved);

      // A 0-cost approval cannot be mutated into a paid debit later.
      await kernel.upsert('redemptions', 'r-zero', {'reward_id': 'rw1', 'profile_id': 'p-ava', 'cost': 0, 'status': RedemptionStatus.approved, 'decided_by': 'p-mom', 'decided_ms': now});
      expect(await rejections(kid, [deviceOp('redemptions', 'r-zero', {'cost': 5})]), ['acl:approval_requires_adult']);
      expect((await kernel.store.readRow('redemptions', 'r-zero'))!['cost'], 0);
      final zeroDebit = stableId('redeem', ['r-zero']);
      expect(
        await rejections(kid, [
          entry(zeroDebit, {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-zero'}),
        ]),
        ['acl:approval_requires_adult'],
      );
      expect(await kernel.store.readRow('ledger_entries', zeroDebit), isNull);

      // Wrong natural row id, missing/pending approval, profile, cost and
      // currency mismatches are all gated with no row written.
      await kernel.upsert('redemptions', 'r-pending', {'reward_id': 'rw2', 'profile_id': 'p-ava', 'cost': 4, 'status': RedemptionStatus.pending});
      final okDebit = stableId('redeem', ['r-appr']);
      final badDebits = <String, (String, Map<String, Object?>)>{
        'redeem-wrong-id': ('bad-row-id', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-appr'}),
        'redeem-missing-redemption': (stableId('redeem', ['r-none']), {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-none'}),
        'redeem-pending': (stableId('redeem', ['r-pending']), {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-pending'}),
        'redeem-wrong-profile': (okDebit, {'profile_id': 'p-ben', 'currency': Currency.star, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-appr'}),
        'redeem-wrong-delta': (okDebit, {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-appr'}),
        'redeem-currency-mismatch': (okDebit, {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-appr'}),
      };
      for (final MapEntry(key: id, value: (rowId, fields)) in badDebits.entries) {
        expect(await rejections(kid, [entry(rowId, fields)]), ['acl:approval_requires_adult'], reason: id);
        expect(await kernel.store.readRow('ledger_entries', rowId), isNull, reason: '$id writes no row');
      }
      expect(
        await rejections(kid, [
          entry(okDebit, {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -4, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r-appr'}),
        ]),
        isEmpty,
      );
    });

    test('undo: sibling, other-device, family/profile, old, partial and duplicate undos need an adult', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      const sibling = DeviceIdentity(deviceId: 'd-sib', role: DeviceRole.kidRoom, admin: false);

      Map<String, Object?> grant(String? profile, String currency, int delta, String refId) => {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': LedgerReason.chore,
            'ref_table': 'chore_instances',
            'ref_id': refId,
            'at_ms': now,
          };

      // A sibling's recent grant (written by the sibling's device).
      final siblingInstance = await seedChoreInstance('chore-sib', profileId: 'p-ben', completedBy: 'p-ben');
      final siblingGrant = grantLedgerId('chore_instances', siblingInstance, Currency.star);
      expect(await rejections(sibling, [entry(siblingGrant, grant('p-ben', Currency.star, 5, siblingInstance))]), isEmpty);
      final siblingUndo = grantLedgerId('chore_instances', siblingInstance, Currency.star, 1);
      for (final device in [kid, kitchen]) {
        expect(
          await rejections(device, [
            entry(siblingUndo, {'profile_id': 'p-ben', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': siblingInstance, 'at_ms': now}),
          ]),
          ['acl:approval_requires_adult'],
          reason: 'sibling undo $device',
        );
        expect(await kernel.store.readRow('ledger_entries', siblingUndo), isNull);
      }

      // An exact same-device reversal of the family grant is the completion's
      // own undo, but another device or a non-null profile cannot take from
      // the family pool without an adult.
      final familyInstance = await seedChoreInstance('chore-family', stars: 0);
      final familyGrant = grantLedgerId('chore_instances', familyInstance, Currency.family);
      expect(await rejections(kid, [entry(familyGrant, grant(null, Currency.family, 1, familyInstance))]), isEmpty);
      final familyUndo = grantLedgerId('chore_instances', familyInstance, Currency.family, 1);
      Map<String, Object?> familyUndoFields({String? profile, int delta = -1}) => {
            'profile_id': profile,
            'currency': Currency.family,
            'delta': delta,
            'reason': LedgerReason.undo,
            'ref_table': 'chore_instances',
            'ref_id': familyInstance,
            'at_ms': now,
          };
      expect(await rejections(kitchen, [entry(familyUndo, familyUndoFields())]), ['acl:approval_requires_adult'], reason: 'family other device');
      expect(await rejections(kid, [entry(familyUndo, familyUndoFields(profile: 'p-ava'))]), ['acl:approval_requires_adult'], reason: 'family profile');
      expect(await rejections(kid, [entry(familyUndo, familyUndoFields(delta: -2))]), ['acl:approval_requires_adult'], reason: 'family over grant');
      expect(await kernel.store.readRow('ledger_entries', familyUndo), isNull);
      expect(await rejections(kid, [entry(familyUndo, familyUndoFields())]), isEmpty);
      expect(await kernel.store.readRow('ledger_entries', familyUndo), isNotNull);
      final duplicateFamilyUndo = grantLedgerId('chore_instances', familyInstance, Currency.family, 2);
      expect(await rejections(kid, [entry(duplicateFamilyUndo, familyUndoFields())]), ['acl:approval_requires_adult'], reason: 'family duplicate undo');
      expect(await kernel.store.readRow('ledger_entries', duplicateFamilyUndo), isNull);

      // Own grant: another device cannot undo it, wrong row id/partial/old
      // undos are refused, and no refused op writes a row.
      final ownInstance = await seedChoreInstance('chore-own');
      final ownGrant = grantLedgerId('chore_instances', ownInstance, Currency.star);
      expect(await rejections(kid, [entry(ownGrant, grant('p-ava', Currency.star, 5, ownInstance))]), isEmpty);
      final ownUndo = grantLedgerId('chore_instances', ownInstance, Currency.star, 1);
      Map<String, Object?> ownUndoFields(int delta, {int? at}) => {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': delta,
            'reason': LedgerReason.undo,
            'ref_table': 'chore_instances',
            'ref_id': ownInstance,
            'at_ms': at ?? now,
          };
      expect(await rejections(kitchen, [entry(ownUndo, ownUndoFields(-5))]), ['acl:approval_requires_adult'], reason: 'other device');
      expect(await rejections(kid, [entry('undo-wrong-id', ownUndoFields(-5))]), ['acl:approval_requires_adult']);
      expect(await rejections(kid, [entry(ownUndo, ownUndoFields(-2))]), ['acl:approval_requires_adult'], reason: 'partial undo');
      expect(await kernel.store.readRow('ledger_entries', ownUndo), isNull);
      expect(await kernel.store.readRow('ledger_entries', 'undo-wrong-id'), isNull);

      final start = now;

      expect(await rejections(kid, [entry(ownUndo, ownUndoFields(-5))]), isEmpty);
      expect(await kernel.store.readRow('ledger_entries', ownUndo), isNotNull);
      final duplicateUndo = grantLedgerId('chore_instances', ownInstance, Currency.star, 2);
      expect(await rejections(kid, [entry(duplicateUndo, ownUndoFields(-5))]), ['acl:approval_requires_adult'], reason: 'duplicate undo');
      expect(await kernel.store.readRow('ledger_entries', duplicateUndo), isNull);

      // An undo older than the 30 s window is refused, even when the client
      // forges at_ms inside the window: the op HLC and Hub time bound it too.
      final oldInstance = await seedChoreInstance('chore-old');
      final oldGrant = grantLedgerId('chore_instances', oldInstance, Currency.star);
      expect(await rejections(kid, [entry(oldGrant, grant('p-ava', Currency.star, 5, oldInstance))]), isEmpty);
      final oldUndo = grantLedgerId('chore_instances', oldInstance, Currency.star, 1);
      now = start + 31000;
      expect(
        await rejections(kid, [
          entry(oldUndo, {
            'profile_id': 'p-ava',
            'currency': Currency.star,
            'delta': -5,
            'reason': LedgerReason.undo,
            'ref_table': 'chore_instances',
            'ref_id': oldInstance,
            'at_ms': start + 1000,
          }),
        ]),
        ['acl:approval_requires_adult'],
        reason: 'old undo',
      );
      expect(await kernel.store.readRow('ledger_entries', oldUndo), isNull);
    });
  });

  group('calendar_sources ownership', () {
    test('H1: paired devices cannot change a feed URL or writable; only the Hub/admin can', () async {
      await seedProfiles();
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: kitchen.deviceId, untilMs: now + 60000);
      final actor = 'profile:p-mom#$proof';
      final id = await kernel.create('calendar_sources', {'kind': 'ics', 'name': 'School', 'url': 'https://school.test/cal.ics', 'writable': false, 'enabled': true});
      // Device edits must sort after the Hub-created row to apply under LWW.
      devClock.observe(kernel.clock.last);
      // A device creating a source with only Hub-owned fields is refused outright.
      final (_, createdRejected) = await kernel.accept(kitchen, [
        deviceOp('calendar_sources', 'device-feed', {'kind': 'ics', 'url': 'http://127.0.0.1:8080/cal.ics', 'writable': true}, actor: actor),
      ]);
      expect(createdRejected.map((r) => r.reason), ['acl:fields']);
      expect(await kernel.store.readRow('calendar_sources', 'device-feed'), isNull);
      // On an existing source url and writable are stripped while allowed fields still apply.
      final (accepted, rejected) = await kernel.accept(kitchen, [
        deviceOp('calendar_sources', id, {'name': 'Renamed', 'url': 'http://127.0.0.1:8080/cal.ics', 'writable': true}, actor: actor),
      ]);
      expect(rejected, isEmpty);
      expect(accepted, hasLength(1));
      final row = await kernel.store.readRow('calendar_sources', id);
      expect(row!['name'], 'Renamed');
      expect(row['url'], 'https://school.test/cal.ics');
      expect(row['writable'], 0);
      // The same Hub-field-only overwrite is rejected rather than accepted empty.
      expect(await rejections(personal, [deviceOp('calendar_sources', id, {'url': 'http://127.0.0.1:8080/cal.ics', 'writable': true})]), ['acl:fields']);
      final unchanged = await kernel.store.readRow('calendar_sources', id);
      expect(unchanged!['url'], 'https://school.test/cal.ics');
      expect(unchanged['writable'], 0);
      // Hub-origin writes (admin actions, OAuth sync) still set both.
      await kernel.upsert('calendar_sources', id, {'url': 'https://school.test/new.ics', 'writable': true});
      final updated = await kernel.store.readRow('calendar_sources', id);
      expect(updated!['url'], 'https://school.test/new.ics');
      expect(updated['writable'], 1);
    });
  });

  group('own devices row', () {
    for (final (role, identity) in [
      (DeviceRole.kitchen, kitchen),
      (DeviceRole.personal, personal),
      (DeviceRole.kidRoom, kid),
      (DeviceRole.custom, custom),
    ]) {
      test('$role may write its own display settings, never role/name/owner or another row', () async {
        final id = identity.deviceId;
        await kernel.upsert('devices', id, {'name': 'Playroom', 'role': role});
        await kernel.upsert('devices', 'd-other', {'name': 'Other', 'role': role});
        expect(
          await rejections(identity, [
            deviceOp('devices', id, {
              'settings': jsonEncode({'toddlerLock': false, 'textScale': 1.15, 'highContrast': true, 'brightness': 'manual'}),
              'orientation': 'portrait',
            }),
          ]),
          isEmpty,
        );
        expect(await rejections(identity, [deviceOp('devices', 'd-other', {'settings': jsonEncode({'toddlerLock': false})})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'role': DeviceRole.kitchen})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'name': 'Renamed'})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'owner_profile_id': 'p-mom'})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'platform': 'linux'})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'model': 'JT215M'})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'deleted': true})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'settings': jsonEncode({'unknown': 1})})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, const {}, kind: OpKind.delete)]), ['acl:role']);
        final row = await kernel.store.readRow('devices', id);
        expect(row!['name'], 'Playroom');
        expect(row['role'], role);
        expect(row['deleted'], 0);
      });
    }
  });

  group('settings and integration config are grown-up actions', () {
    Future<String> seedAdultPin() async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      return AdultProof.sign(key, profileId: 'p-mom', deviceId: kitchen.deviceId, untilMs: now + 60000);
    }

    Op settingOp(String key, Object? value, {String? rowId, Map<String, Object?> extra = const {}}) => deviceOp(
          'settings',
          rowId ?? Ids.setting('household', key),
          {'scope': 'household', 'key': key, 'value': jsonEncode(value), ...extra},
        );

    test('hub.updates needs an admin device with adult proof; a locked display cannot trigger self-install', () async {
      final proof = await seedAdultPin();
      final rowId = Ids.setting('household', SettingKeys.hubUpdates);
      final fields = {'scope': 'household', 'key': SettingKeys.hubUpdates, 'value': jsonEncode({'mode': HubUpdateMode.auto})};
      expect(await rejections(kitchen, [settingOp(SettingKeys.hubUpdates, {'mode': HubUpdateMode.auto})]), ['acl:approval_requires_adult']);
      expect(await rejections(personal, [settingOp(SettingKeys.hubUpdates, {'mode': HubUpdateMode.auto})]), ['acl:approval_requires_adult']);
      // A valid adult proof still does not grant Hub-wide update authority.
      expect(
        await rejections(kitchen, [deviceOp('settings', rowId, fields, actor: 'profile:p-mom#$proof')]),
        ['acl:role'],
        reason: 'only an admin device may change how the Hub updates',
      );
      const admin = DeviceIdentity(deviceId: 'd-admin', role: DeviceRole.kitchen, admin: true);
      final adminProof = AdultProof.sign(key, profileId: 'p-mom', deviceId: admin.deviceId, untilMs: now + 60000);
      expect(await rejections(admin, [deviceOp('settings', rowId, fields, actor: 'profile:p-mom#$adminProof')]), isEmpty);
      final row = await kernel.store.readRow('settings', rowId);
      expect(row!['value'], jsonEncode({'mode': HubUpdateMode.auto}));
      // Mismatched row id/field key cannot route a non-admin write through the allowlist or admin check.
      final learned = {'scope': 'household', 'key': SettingKeys.learnedIcons, 'value': jsonEncode({'x': 'y'})};
      expect(await rejections(kitchen, [deviceOp('settings', rowId, learned)]), ['acl:approval_requires_adult']);
      expect(
        await rejections(kitchen, [deviceOp('settings', Ids.setting('household', SettingKeys.learnedIcons), {...learned, 'key': SettingKeys.hubUpdates})]),
        ['acl:approval_requires_adult'],
      );
    });

    test('other sensitive settings refuse without an adult actor and accept a valid proof', () async {
      final proof = await seedAdultPin();
      for (final key in [SettingKeys.toybox, SettingKeys.screensaver, SettingKeys.nightSchedule, SettingKeys.calendarReminders, SettingKeys.calendarVirtual, SettingKeys.weatherRefresh, SettingKeys.listsGoogleTasks]) {
        expect(await rejections(kitchen, [settingOp(key, {'changed': true})]), ['acl:approval_requires_adult'], reason: key);
      }
      final ops = [
        for (final (key, value) in [(SettingKeys.toybox, {'budget': 15}), (SettingKeys.screensaver, {'photoSeconds': 30}), (SettingKeys.calendarReminders, {Ids.familyCalendar: [15]})])
          deviceOp('settings', Ids.setting('household', key), {'scope': 'household', 'key': key, 'value': jsonEncode(value)}, actor: 'profile:p-mom#$proof'),
      ];
      expect(await rejections(kitchen, ops), isEmpty, reason: 'an unlocked grown-up display can still change household settings');
    });

    test('locked quick-add still saves learned icons, but not via tombstones or mismatches', () async {
      await seedAdultPin();
      final rowId = Ids.setting('household', SettingKeys.learnedIcons);
      final fields = {'scope': 'household', 'key': SettingKeys.learnedIcons, 'value': jsonEncode({'swim': '🏊'})};
      expect(await rejections(kitchen, [deviceOp('settings', rowId, fields)]), isEmpty);
      expect((await kernel.store.readRow('settings', rowId))!['value'], jsonEncode({'swim': '🏊'}));
      expect(await rejections(kitchen, [deviceOp('settings', rowId, fields, kind: OpKind.delete)]), ['acl:approval_requires_adult']);
      expect(await rejections(kitchen, [deviceOp('settings', rowId, {...fields, 'deleted': true})]), ['acl:approval_requires_adult']);
      expect(await rejections(kitchen, [deviceOp('settings', rowId, {...fields, 'scope': 'profile'})]), ['acl:approval_requires_adult']);
    });

    test('household and integration tables need adult proof too (calendar_sources/photo_sources authority)', () async {
      final proof = await seedAdultPin();
      final unsigned = [
        deviceOp('households', Ids.household, {'timezone': 'Europe/Paris'}),
        deviceOp('calendar_sources', 'cal-1', {'enabled': false}),
        deviceOp('photo_sources', 'ps-1', {'enabled': false}),
      ];
      for (final op in unsigned) {
        expect(await rejections(kitchen, [op]), ['acl:approval_requires_adult'], reason: op.toString());
      }
      final signed = [
        deviceOp('households', Ids.household, {'timezone': 'Europe/Paris'}, actor: 'profile:p-mom#$proof'),
        deviceOp('calendar_sources', 'cal-1', {'enabled': false}, actor: 'profile:p-mom#$proof'),
        deviceOp('photo_sources', 'ps-1', {'enabled': false}, actor: 'profile:p-mom#$proof'),
      ];
      expect(await rejections(kitchen, signed), isEmpty);
    });
  });
}
