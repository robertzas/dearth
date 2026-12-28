import 'dart:convert';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// P3/OPS-9: refreshFromHub can run during cold start before the sync socket
/// has processed Welcome. Pending own-device outbox intent must survive that
/// snapshot replay instead of being classified as another device's row.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  Future<(DearthDb, SyncStore, HlcClock, Op)> pendingOwnDevice(DearthDb db) async {
    final store = SyncStore(db);
    final clock = HlcClock('device-node');
    final mutator = Mutator(
      store: store,
      clock: clock,
      role: DeviceRole.kitchen,
      deviceId: 'd1',
      sink: (ops) async {
        await db.batch((b) => b.insertAll(db.outbox, [
              for (final op in ops) OutboxCompanion.insert(opId: op.id, opJson: jsonEncode(op.toJson()), createdMs: 0),
            ]));
      },
    );
    final op = mutator.makeOp('devices', 'd1', {'settings': '{"theme":"dark"}'});
    await mutator.commit([op]);
    return (db, store, clock, op);
  }

  Map<String, Object?> snapshot() => {
        'seq': 7,
        'schema': kSchemaMajor,
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'Home'},
          ],
          'devices': [
            {'id': 'd1', 'name': 'Kitchen', 'role': DeviceRole.kitchen, 'settings': '{}'},
            {'id': 'd2', 'name': 'Hall', 'role': DeviceRole.entry, 'settings': '{}'},
          ],
        },
      };

  HubApi api() => HubApi(
        Uri.parse('http://hub.test'),
        token: 't',
        client: MockClient((req) async {
          if (req.method == 'GET' && req.url.path == '/api/sync/snapshot') {
            return http.Response(jsonEncode(snapshot()), 200, headers: {'content-type': 'application/json'});
          }
          return http.Response('{}', 404);
        }),
      );

  test('P3: refreshFromHub before Welcome keeps a pending own-device settings op in the outbox and replica', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final (_, store, clock, op) = await pendingOwnDevice(db);
    final hubApi = api();
    addTearDown(hubApi.close);
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: hubApi,
      token: 't',
      appVersion: 'test',
      platform: 'test',
      initialRole: DeviceRole.kitchen,
      initialAdmin: false,
      initialDeviceId: 'd1',
    );
    addTearDown(client.dispose);

    expect(client.deviceId, isNull, reason: 'Welcome has not arrived yet');
    expect(await client.refreshFromHub(), isTrue);

    final outbox = await db.select(db.outbox).get();
    expect(outbox.map((r) => r.opId), [op.id], reason: 'the pending own-device op is not dropped');
    final row = await store.readRow('devices', 'd1');
    expect(row?['settings'], '{"theme":"dark"}', reason: 'local display settings replay over the snapshot');
    expect(row?['role'], DeviceRole.kitchen);
  });

  test('P3: with no known device id yet, pending devices ops are kept conservatively for the next Welcome snapshot', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final (_, store, clock, op) = await pendingOwnDevice(db);
    final hubApi = api();
    addTearDown(hubApi.close);
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: hubApi,
      token: 't',
      appVersion: 'test',
      platform: 'test',
      initialRole: DeviceRole.kitchen,
      initialAdmin: false,
    );
    addTearDown(client.dispose);

    expect(await client.refreshFromHub(), isTrue);
    final outbox = await db.select(db.outbox).get();
    expect(outbox.map((r) => r.opId), [op.id]);
    expect((await store.readRow('devices', 'd1'))?['settings'], '{"theme":"dark"}');
  });
}
