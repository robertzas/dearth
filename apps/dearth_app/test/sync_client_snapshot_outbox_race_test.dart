import 'dart:async';
import 'dart:convert';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show ApplyInterceptor, QueryExecutor, QueryInterceptor, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Pauses after the outbox SELECT inside the snapshot transaction, so a local
/// Mutator commit arrives after that read.
class _PauseAfterOutboxRead extends QueryInterceptor {
  bool armed = false;
  bool _paused = false;
  final entered = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<List<Map<String, Object?>>> runSelect(QueryExecutor executor, String statement, List<Object?> args) async {
    final rows = await super.runSelect(executor, statement, args);
    if (armed && !_paused && statement.contains('FROM "outbox"')) {
      _paused = true;
      armed = false;
      entered.complete();
      await gate.future;
    }
    return rows;
  }
}

/// Finding 4: snapshot replacement must read and replay the outbox inside the
/// same transaction as replaceAll, so a concurrent local commit between the
/// old out-of-transaction read and replaceAll cannot be wiped.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('finding 4: local op committed while snapshot is applying survives and its outbox row remains', () async {
    final pause = _PauseAfterOutboxRead();
    final db = DearthDb(NativeDatabase.memory().interceptWith(pause));
    addTearDown(db.close);
    final store = SyncStore(db);
    final clock = HlcClock('dtest');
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
    final oldPending = mutator.makeOp('notes', 'n1', {'body': 'old pending'});
    await mutator.commit([oldPending]);

    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/sync/snapshot') {
          return http.Response(
            jsonEncode({
              'seq': 7,
              'schema': kSchemaMajor,
              'tables': {
                'households': [
                  {'id': Ids.household, 'name': 'Home'},
                ],
                'notes': <Object?>[],
              },
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final client = SyncClient(
      db: db,
      store: store,
      clock: clock,
      api: api,
      token: 't',
      appVersion: 'test',
      platform: 'test',
      initialRole: DeviceRole.kitchen,
      initialAdmin: false,
      initialDeviceId: 'd1',
    );
    addTearDown(client.dispose);

    pause.armed = true;
    final refresh = client.refreshFromHub();
    await pause.entered.future.timeout(const Duration(seconds: 5));

    final newOp = mutator.makeOp('notes', 'n2', {'body': 'committed during snapshot'});
    final localCommit = mutator.commit([newOp]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    pause.gate.complete();

    expect(await refresh.timeout(const Duration(seconds: 5)), isTrue);
    await localCommit.timeout(const Duration(seconds: 5));

    expect((await store.readRow('notes', 'n1'))?['body'], 'old pending', reason: 'pre-snapshot pending intent replayed');
    expect((await store.readRow('notes', 'n2'))?['body'], 'committed during snapshot', reason: 'local commit between read and replacement is not wiped');
    final outbox = await db.select(db.outbox).get();
    expect(outbox.map((r) => r.opId), unorderedEquals([oldPending.id, newOp.id]), reason: 'neither pending outbox row was lost');
    expect(await db.kvGet(SyncClient.cursorKey), '7');
  });
}
