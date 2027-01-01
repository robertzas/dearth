import 'dart:async';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// Role changes force a snapshot in both directions (SEC-15, SPEC §9.2):
/// a promoted device receives previously hidden tables, and a demoted device
/// loses household tables and PIN hashes from its local replica.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-role-snap-');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, autoApprove: true, jobsEnabled: false),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  test('§9.2/SEC-15: offline kid-room → kitchen → kid-room role changes converge tables and strip hashes', () async {
    final pair = HubApi(hub.url);
    addTearDown(pair.close);
    final paired = await pair.pairingStatus(await pair.startPairing(name: 'Kid display', platform: 'test', role: DeviceRole.kidRoom));
    expect(paired.approved, isTrue);
    expect(paired.role, DeviceRole.kidRoom);
    final token = paired.token!;
    final id = paired.deviceId!;

    final hash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('recipes', 'r1', {'title': 'Soup'});
    await hub.context.kernel.upsert('photo_sources', 'ps1', {'kind': 'folder', 'name': 'NAS'});
    await hub.context.kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': hash});

    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('kid');
    final apis = <HubApi>[];
    final clients = <SyncClient>[];

    SyncClient connect({required String initialRole}) {
      final api = HubApi(hub.url, token: token);
      apis.add(api);
      final client = SyncClient(
        db: db,
        store: store,
        clock: clock,
        api: api,
        token: token,
        appVersion: 'test',
        platform: 'test',
        initialRole: initialRole,
        initialAdmin: false,
      );
      clients.add(client);
      client.start();
      return client;
    }

    addTearDown(() async {
      for (final c in clients) {
        await c.dispose();
      }
      for (final a in apis) {
        a.close();
      }
    });

    // First sync as kid_room: only kid-visible tables, and profiles hash stripped.
    var client = connect(initialRole: DeviceRole.kidRoom);
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'kid-room bootstrap');
    expect(await store.readRow('households', Ids.household), isNotNull);
    expect(await store.readRow('lists', 'l1'), isNull);
    expect(await store.readRow('recipes', 'r1'), isNull);
    expect(await store.readRow('photo_sources', 'ps1'), isNull);
    expect((await store.readRow('profiles', 'p-mom'))?['pin_hash'], isNull);
    expect(await db.kvGet(SyncClient.replicaRoleKey), DeviceRole.kidRoom);

    // Offline promotion: the device is away when its role changes; its next
    // hello still says kid_room, so the Hub forces a snapshot.
    await client.stop();
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kitchen);
    client = connect(initialRole: DeviceRole.kidRoom);
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'promotion snapshot');
    expect((await store.readRow('lists', 'l1'))?['title'], 'Groceries', reason: 'promoted device now receives lists');
    expect((await store.readRow('recipes', 'r1'))?['title'], 'Soup', reason: 'promoted device now receives recipes');
    expect(await store.readRow('photo_sources', 'ps1'), isNotNull);
    expect((await store.readRow('profiles', 'p-mom'))?['pin_hash'], hash);
    expect(await db.kvGet(SyncClient.replicaRoleKey), DeviceRole.kitchen);
    expect(await db.kvGet(SyncClient.replicaAdminKey), 'false');

    // Offline demotion: a kitchen replica reconnects after auth becomes
    // kid_room; the snapshot replaces every table and drops the PIN hash.
    await client.stop();
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom);
    client = connect(initialRole: DeviceRole.kitchen);
    await eventually(() => client.state.phase == SyncPhase.live, reason: 'demotion snapshot');
    expect(await store.readRow('households', Ids.household), isNotNull);
    expect(await store.readRow('lists', 'l1'), isNull, reason: 'non-kid tables cleared on demotion');
    expect(await store.readRow('recipes', 'r1'), isNull);
    expect(await store.readRow('photo_sources', 'ps1'), isNull);
    expect((await store.readRow('profiles', 'p-mom'))?['pin_hash'], isNull, reason: 'old PIN hash stripped from the replica');
    expect(await db.kvGet(SyncClient.replicaRoleKey), DeviceRole.kidRoom);
  });
}
