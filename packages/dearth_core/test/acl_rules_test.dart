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

  group('kid-room/custom own devices row', () {
    for (final role in [DeviceRole.kidRoom, DeviceRole.custom]) {
      test('$role may update its own display settings and toddler lock', () {
        final m = mutator(role, deviceId: 'd-kid');
        final op = m.makeOp('devices', 'd-kid', {
          'settings': {'toddlerLock': false, 'textScale': 1.15, 'highContrast': true, 'brightness': 'manual', 'brightnessBias': 1},
          'orientation': 'portrait',
          'viewing_distance': 'near',
        });
        expect(op.rowId, 'd-kid');
        expect(op.fields['orientation'], 'portrait');
      });

      test('$role may not write another device, role/name/owner or delete its row', () {
        final m = mutator(role, deviceId: 'd-kid');
        expect(() => m.makeOp('devices', 'd-other', {'settings': {'toddlerLock': false}}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'role': DeviceRole.kitchen}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'name': 'Renamed'}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'owner_profile_id': 'p-mom'}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'platform': 'linux'}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'deleted': true}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'settings': {'role': 'admin'}}), throwsStateError);
        expect(() => m.makeOp('devices', 'd-kid', {'settings': 'not json'}), throwsStateError);
        expect(() => m.delete('devices', 'd-kid'), throwsStateError);
      });

      test('$role without a local deviceId fails closed on devices writes', () {
        final m = mutator(role);
        expect(() => m.makeOp('devices', 'd-kid', {'settings': {'toddlerLock': false}}), throwsStateError);
      });
    }

    test('other roles keep their normal devices table access', () {
      final m = mutator(DeviceRole.kitchen, deviceId: 'd-kitchen');
      expect(m.makeOp('devices', 'd-kitchen', {'orientation': 'landscape'}).rowId, 'd-kitchen');
    });

    test('deviceMayWriteOwnRow checks row id, fields and settings JSON keys', () {
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'settings': '{"toddlerLock":false}'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.custom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'orientation': 'auto'}), isTrue);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd2', fields: {'settings': '{}'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'name': 'x'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'settings': '{"unknown":1}'}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kidRoom, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: const {}), isFalse);
      expect(deviceMayWriteOwnRow(role: DeviceRole.kitchen, table: 'devices', rowId: 'd1', deviceId: 'd1', fields: {'name': 'x'}), isFalse);
    });
  });

  group('append-only rows match the Hub', () {
    test('a role-less local Mutator still refuses deleted on append-only inserts', () {
      final m = mutator(null);
      expect(() => m.makeOp('ledger_entries', 'l1', {'profile_id': 'p-ava', 'delta': 1, 'deleted': true}, kind: OpKind.insertOnly), throwsStateError);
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
