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

    test('household with no adult PIN lets an adult actor act without a proof; adding a PIN requires one', () async {
      await seedProfiles();
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), isEmpty);
      expect(await rejections(kitchen, [deviceOp('redemptions', 'r1', {'status': RedemptionStatus.approved}, actor: 'profile:p-mom')]), isEmpty);
      // Now a PIN exists on the Hub: the client-supplied actor alone is refused.
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), ['acl:approval_requires_adult']);
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + 60000);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), isEmpty);
    });

    test('proof expiry is enforced against the Hub wall clock', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      final proof = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + AdultProof.ttl.inMilliseconds);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), isEmpty);
      now += AdultProof.ttl.inMilliseconds + 1;
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$proof')]), ['acl:approval_requires_adult']);
      final fresh = AdultProof.sign(key, profileId: 'p-mom', deviceId: 'd-kitchen', untilMs: now + AdultProof.ttl.inMilliseconds);
      expect(await rejections(kitchen, [deviceOp('chore_instances', 'ci3', {'status': ChoreStatus.approved}, actor: 'profile:p-mom#$fresh')]), isEmpty);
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

  group('ledger adult gate cannot be bypassed by type or reason tricks', () {
    Op entry(String id, Map<String, Object?> fields, {String? actor}) => deviceOp('ledger_entries', id, fields, kind: OpKind.insertOnly, actor: actor);

    test('string and non-integral deltas are rejected before policy, with no row written', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      for (final device in [kid, kitchen]) {
        for (final delta in <Object>['-100', true, -1.5]) {
          final op = entry('l-string', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': delta, 'reason': 'manual'}, actor: 'profile:p-mom');
          expect(await rejections(device, [op]), ['acl:approval_requires_adult'], reason: '$device $delta');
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
      await kernel.write([
        kernel.mutator.makeOp('ledger_entries', 'grant-ci1', {
          'profile_id': 'p-ava',
          'currency': Currency.star,
          'delta': 5,
          'reason': LedgerReason.chore,
          'ref_table': 'chore_instances',
          'ref_id': 'ci1',
        }, kind: OpKind.insertOnly),
      ]);

      final forged = <String, Map<String, Object?>>{
        'redeem-forged-ref': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'missing'},
        'redeem-wrong-cost': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -50, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'redeem-wrong-profile': {'profile_id': 'p-ben', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'redeem-wrong-currency': {'profile_id': 'p-ava', 'currency': Currency.jar, 'delta': -5, 'reason': LedgerReason.redeem, 'ref_table': 'redemptions', 'ref_id': 'r1'},
        'undo-no-grant': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': 'ci-missing'},
        'undo-over-grant': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -6, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': 'ci1'},
        'undo-no-ref': {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo},
      };
      for (final MapEntry(key: rowId, value: fields) in forged.entries) {
        for (final device in [kid, kitchen]) {
          expect(await rejections(device, [entry(rowId, fields)]), ['acl:approval_requires_adult'], reason: '$rowId $device');
          expect(await kernel.store.readRow('ledger_entries', rowId), isNull, reason: '$rowId writes no row');
        }
      }

      // Real relationships are exempt: an approved redemption's natural row
      // and an undo that balances a real grant.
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
          entry('undo-ci1', {'profile_id': 'p-ava', 'currency': Currency.star, 'delta': -5, 'reason': LedgerReason.undo, 'ref_table': 'chore_instances', 'ref_id': 'ci1'}),
        ]),
        isEmpty,
      );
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
}
