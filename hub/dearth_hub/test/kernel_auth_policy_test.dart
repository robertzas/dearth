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
    test('non-admin personal device may act as its bound adult owner without a proof; others need one', () async {
      await seedProfiles();
      await kernel.upsert('profiles', 'p-mom', {'pin_hash': hashPin('2468', iterations: 1)});
      await kernel.upsert('devices', 'd-phone', {'name': 'Phone', 'role': DeviceRole.personal, 'owner_profile_id': 'p-mom'});
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci1', {'status': ChoreStatus.approved}, actor: 'profile:p-mom')]), isEmpty);
      // Another adult is not the bound owner and needs a Hub proof.
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-dad')]), ['acl:approval_requires_adult']);
      // A proof still works for that other adult.
      final proof = AdultProof.sign(key, profileId: 'p-dad', deviceId: 'd-phone', untilMs: now + 60000);
      expect(await rejections(personal, [deviceOp('chore_instances', 'ci2', {'status': ChoreStatus.approved}, actor: 'profile:p-dad#$proof')]), isEmpty);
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

  group('own devices row', () {
    for (final (role, identity) in [(DeviceRole.kidRoom, kid), (DeviceRole.custom, custom)]) {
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
        expect(await rejections(identity, [deviceOp('devices', id, {'deleted': true})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, {'settings': jsonEncode({'unknown': 1})})]), ['acl:role']);
        expect(await rejections(identity, [deviceOp('devices', id, const {}, kind: OpKind.delete)]), ['acl:role']);
      });
    }
  });
}
