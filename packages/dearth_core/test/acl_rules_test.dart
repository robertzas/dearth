import 'package:dearth_core/dearth_core.dart';
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Local role ACL parity with the Hub (SEC-15, SPEC §8.4.4): own-device
/// display settings and append-only tombstones.
void main() {
  late DearthDb db;
  late SyncStore store;

  setUp(() {
    db = DearthDb(NativeDatabase.memory());
    store = SyncStore(db);
  });

  tearDown(() => db.close());

  Mutator mutator(String? role, {String? deviceId}) => Mutator(
        store: store,
        clock: HlcClock(role ?? 'local'),
        sink: (_) async {},
        role: role,
        deviceId: deviceId,
      );

  group('own devices row', () {
    for (final role in [DeviceRole.kitchen, DeviceRole.kidRoom, DeviceRole.entry, DeviceRole.personal, DeviceRole.custom]) {
      test('$role may update only its own display settings', () {
        final m = mutator(role, deviceId: 'd-own');
        final op = m.makeOp('devices', 'd-own', {
          'settings': {'toddlerLock': false, 'textScale': 1.15, 'highContrast': true, 'brightness': 'manual', 'brightnessBias': 1},
          'orientation': 'portrait',
          'viewing_distance': 'near',
        });
        expect(op.rowId, 'd-own');
        expect(op.fields['orientation'], 'portrait');
      });

      test('$role may not write another device, authority fields or delete its row', () {
        final m = mutator(role, deviceId: 'd-own');
        expect(() => m.makeOp('devices', 'd-other', {'settings': {'toddlerLock': false}}), throwsStateError);
        for (final fields in <Map<String, Object?>>[
          {'role': DeviceRole.kitchen},
          {'name': 'Renamed'},
          {'owner_profile_id': 'p-mom'},
          {'platform': 'linux'},
          {'model': 'JT215M'},
          {'deleted': true},
          {'settings': {'role': 'admin'}},
          {'settings': 'not json'},
        ]) {
          expect(() => m.makeOp('devices', 'd-own', fields), throwsStateError, reason: '$role $fields');
        }
        expect(() => m.delete('devices', 'd-own'), throwsStateError);
      });

      test('$role without a local deviceId fails closed on devices writes', () {
        final m = mutator(role);
        expect(() => m.makeOp('devices', 'd-own', {'settings': {'toddlerLock': false}}), throwsStateError);
      });
    }

    test('deviceMayWriteOwnRow checks row id, fields and settings JSON keys', () {
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'settings': '{"toddlerLock":false}'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.custom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'orientation': 'auto'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kitchen, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'orientation': 'auto'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.personal, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'tier_override': 't1'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd2', fields: {'settings': '{}'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kitchen, table: 'devices', rowId: 'd1', deviceId: 'd2', fields: {'settings': '{}'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kitchen, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'name': 'x'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.personal, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'owner_profile_id': 'p-mom'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'settings': '{"unknown":1}'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: const {}), isFalse);
    });
  });

  group('append-only rows match the Hub', () {
    test('a role-less local Mutator still refuses deleted, upserts and deletes on append-only rows', () {
      final m = mutator(null);
      expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1, 'deleted': true}, kind: OpKind.insertOnly), throwsStateError);
      expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1}), throwsStateError);
      expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1}, kind: OpKind.delete), throwsStateError);
      expect(() => m.delete('ledger_entries', 'l1'), throwsStateError);
      expect(m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1}, kind: OpKind.insertOnly).fields['deleted'], isNull);
    });

    for (final role in [DeviceRole.kitchen, DeviceRole.kidRoom, DeviceRole.personal]) {
      test('$role cannot stamp deleted on insertOnly or update/delete append-only rows', () {
        final m = mutator(role);
        expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1, 'deleted': true}, kind: OpKind.insertOnly), throwsStateError);
        expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1, 'deleted': false}, kind: OpKind.insertOnly), throwsStateError);
        expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1}), throwsStateError);
        expect(() => m.delete('ledger_entries', 'l1'), throwsStateError);
        expect(m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1}, kind: OpKind.insertOnly).fields['deleted'], isNull);
      });
    }
  });
}
