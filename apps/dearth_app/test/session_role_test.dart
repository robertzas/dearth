import 'dart:async';

import 'package:dearth_app/core/data/household.dart';
import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Hub role changes update both the persisted session (Welcome) and local
/// Mutator enforcement (SEC-15, SPEC §9.2).
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late DearthDb db;
  late ProviderContainer c;
  setUp(() {
    db = DearthDb(NativeDatabase.memory());
    c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dnode'),
      initialSessionProvider.overrideWithValue(
        const Session(mode: SessionMode.hub, hubUrl: 'http://hub.lan:8080', deviceId: 'd1', token: 't', role: DeviceRole.kidRoom, deviceName: 'Kitchen'),
      ),
      sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: false)),
    ]);
    // Keep the watched providers alive while the op arrives (as the app does).
    addTearDown(c.listen(deviceSettingsProvider, (_, _) {}).close);
    addTearDown(c.listen(mutatorProvider, (_, _) {}).close);
  });
  tearDown(() async {
    c.dispose();
    await db.close();
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('SEC-15: Welcome promotion/demotion updates local Mutator enforcement and persists', () async {
    expect(c.read(mutatorProvider).role, DeviceRole.kidRoom);
    expect(() => c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}), throwsA(isA<StateError>()));

    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: true);
    expect(c.read(sessionProvider).role, DeviceRole.kitchen);
    expect(c.read(sessionProvider).admin, isTrue);
    expect(c.read(mutatorProvider).role, DeviceRole.kitchen);
    expect(c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}).table, 'lists');
    final stored = await c.read(sessionStoreProvider).load();
    expect((stored.role, stored.admin), (DeviceRole.kitchen, true), reason: 'Welcome role/admin persisted');

    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kidRoom, admin: false);
    expect(c.read(mutatorProvider).role, DeviceRole.kidRoom);
    expect(() => c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}), throwsA(isA<StateError>()));
    expect((await c.read(sessionStoreProvider).load()).role, DeviceRole.kidRoom);
  });

  test('SEC-15: a synced devices-row role change updates local Mutator enforcement', () async {
    // Start from a non-restricted session so the row's role is what changes.
    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: false);
    final store = c.read(storeProvider);
    final clock = HlcClock('test');
    // A Hub-admin role update arrives as an op on this device's row.
    await store.applyOpsBulk([
      Op(id: newId(), table: 'devices', rowId: 'd1', kind: OpKind.upsert, fields: {'role': DeviceRole.personal}, hlc: clock.tick().pack()),
    ]);
    await eventually(() => c.read(deviceSettingsProvider).role == DeviceRole.personal, reason: 'device row to arrive');
    await eventually(() => c.read(mutatorProvider).role == DeviceRole.personal, reason: 'mutator to follow the device row');
    expect(c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}).table, 'lists');

    await store.applyOpsBulk([
      Op(id: newId(), table: 'devices', rowId: 'd1', kind: OpKind.upsert, fields: {'role': DeviceRole.kidRoom}, hlc: clock.tick().pack()),
    ]);
    await eventually(() => c.read(mutatorProvider).role == DeviceRole.kidRoom, reason: 'mutator demotion');
    expect(() => c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}), throwsA(isA<StateError>()));
  });

  test('SEC-15: a Welcome demotion to kid_room overrides a stale kitchen devices row', () async {
    final store = c.read(storeProvider);
    final clock = HlcClock('test');
    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kitchen, admin: false);
    await store.applyOpsBulk([
      Op(id: newId(), table: 'devices', rowId: 'd1', kind: OpKind.upsert, fields: {'role': DeviceRole.kitchen}, hlc: clock.tick().pack()),
    ]);
    await eventually(() => c.read(mutatorProvider).role == DeviceRole.kitchen, reason: 'row kitchen');

    await c.read(sessionProvider.notifier).applyHubIdentity(deviceId: 'd1', role: DeviceRole.kidRoom, admin: false);
    expect(c.read(mutatorProvider).role, DeviceRole.kidRoom);
    expect(() => c.read(mutatorProvider).makeOp('lists', 'l1', {'title': 'Groceries'}), throwsA(isA<StateError>()));
  });
}
