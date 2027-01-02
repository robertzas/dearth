import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_app/core/sync/sync_client.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

/// An older build's store: hides tables/columns it does not know yet.
class _NarrowStore extends SyncStore {
  _NarrowStore(super.db, {this.hiddenTables = const {}, this.hiddenColumns = const {}});
  final Set<String> hiddenTables;
  final Map<String, Set<String>> hiddenColumns;

  @override
  bool isSynced(String table) => !hiddenTables.contains(table) && super.isSynced(table);

  @override
  Set<String> columnsOf(String table) {
    final all = super.columnsOf(table);
    final hidden = hiddenColumns[table];
    return hidden == null ? all : all.difference(hidden);
  }

  @override
  bool isDataColumn(String table, String column) {
    if (hiddenColumns[table]?.contains(column) ?? false) return false;
    return super.isDataColumn(table, column);
  }

  @override
  Future<int> applyOpsBulk(List<Op> ops, {int Function(Op op)? seqOf}) async {
    if (hiddenColumns.isEmpty) return super.applyOpsBulk(ops, seqOf: seqOf);
    final originals = <Op, Op>{};
    final filtered = <Op>[];
    for (final op in ops) {
      if (!super.isSynced(op.table)) {
        filtered.add(op);
        continue;
      }
      final hidden = hiddenColumns[op.table];
      if (hidden == null || !hidden.any(op.fields.containsKey)) {
        filtered.add(op);
        continue;
      }
      final copy = Op(
        id: op.id,
        table: op.table,
        rowId: op.rowId,
        kind: op.kind,
        fields: {
          for (final e in op.fields.entries)
            if (!hidden.contains(e.key)) e.key: e.value,
        },
        hlc: op.hlc,
        actor: op.actor,
        schema: op.schema,
      );
      originals[copy] = op;
      filtered.add(copy);
    }
    return super.applyOpsBulk(filtered, seqOf: seqOf == null ? null : (op) => seqOf(originals[op] ?? op));
  }
}

class _FakeHub {
  HttpServer? _server;
  final connections = <WebSocket>[];
  final hellos = <HelloMsg>[];
  int snapshots = 0;
  Map<String, Object?> snapshot = {'seq': 0, 'schema': kSchemaMajor, 'tables': <String, Object?>{}};
  Future<void> Function(WebSocket ws, int index)? onSocket;

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((req) async {
      if (req.uri.path == '/api/sync' && WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        connections.add(ws);
        await onSocket?.call(ws, connections.length);
        return;
      }
      if (req.uri.path == '/api/sync/snapshot') {
        snapshots++;
        req.response.headers.contentType = ContentType.json;
        req.response.write(jsonEncode(snapshot));
        await req.response.close();
        return;
      }
      req.response.statusCode = 404;
      await req.response.close();
    });
  }

  Uri get base => Uri.parse('http://127.0.0.1:${_server!.port}');

  Future<void> close() async {
    for (final ws in connections) {
      await ws.close();
    }
    await _server?.close(force: true);
  }
}

/// Finding 10: skipping an op for an unknown table/column must persist a local
/// marker; a later build/store that can apply it forces one snapshot and clears
/// the marker after successful apply, recovering history beyond the cursor.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late _FakeHub hub;
  final cleanups = <Future<void> Function()>[];

  setUp(() async {
    hub = _FakeHub();
    await hub.start();
  });

  tearDown(() async {
    for (final c in cleanups.reversed) {
      await c();
    }
    cleanups.clear();
    await hub.close();
  });

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 10));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  SyncClient connect(DearthDb db, SyncStore store, String appVersion) {
    final api = HubApi(hub.base, token: 't');
    final client = SyncClient(
      db: db,
      store: store,
      clock: HlcClock('dev'),
      api: api,
      token: 't',
      appVersion: appVersion,
      platform: 'test',
      initialRole: DeviceRole.kitchen,
      initialAdmin: false,
    );
    cleanups.add(() async {
      await client.dispose();
      api.close();
    });
    return client;
  }

  test('finding 10: skipped unknown-table op marks recovery; reopened new binary requests and applies snapshot', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final oldStore = _NarrowStore(db, hiddenTables: {'notes'});
    final hlc = const Hlc(1000, 0, 'hub').pack();
    hub.snapshot = {
      'seq': 10,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'Home'},
        ],
        'notes': [
          {'id': 'n-old', 'body': 'history from before the cursor', 'sync_hlc': hlc, 'sync_clock': jsonEncode({'body': hlc})},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final msg = SyncMessage.decode(data as String);
        if (msg is! HelloMsg) return;
        if (i == 1) {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(OpsMsg(ops: [
            SeqOp(5, Op(id: 'op-future-table', table: 'notes', rowId: 'n-old', kind: OpKind.upsert, fields: const {'body': 'history from before the cursor'}, hlc: hlc)),
          ], upTo: 5, live: true).encode());
        } else {
          hub.hellos.add(msg);
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 10, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(const OpsMsg(ops: [], upTo: 10, live: true).encode());
        }
      });
    };

    final old = connect(db, oldStore, 'old-build');
    old.start();
    await eventually(() => old.state.phase == SyncPhase.live, reason: 'old build live');
    expect(await oldStore.readRow('notes', 'n-old'), isNull, reason: 'unknown table skipped');
    expect(await db.kvGet(SyncClient.cursorKey), '5', reason: 'cursor still advances with a marker persisted');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNotNull);
    await old.stop();

    final fresh = SyncStore(db);
    final newClient = connect(db, fresh, 'new-build');
    newClient.start();
    await eventually(() => newClient.state.phase == SyncPhase.live && hub.snapshots == 1, reason: 'new build snapshot');
    expect(hub.hellos.single.since, 0, reason: 'hello asks for a snapshot instead of the saved cursor');
    expect((await fresh.readRow('notes', 'n-old'))?['body'], 'history from before the cursor');
    expect(await db.kvGet(SyncClient.cursorKey), '10');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNull, reason: 'marker cleared after the snapshot applied');
    await newClient.stop();

    // The marker is gone: another connection with the same binary does not
    // ask for the snapshot again.
    final again = connect(db, fresh, 'new-build');
    again.start();
    await eventually(() => again.state.phase == SyncPhase.live, reason: 'reconnect live');
    expect(hub.snapshots, 1);
  });

  test('finding 4: an intermediate upgrade that still lacks the skipped table keeps the marker and recovers only on a later build', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    await SyncStore(db).applyOpsBulk([
      Op(id: 'seed-home', table: 'households', rowId: Ids.household, kind: OpKind.upsert, fields: const {'name': 'Home'}, hlc: const Hlc(900, 0, 'seed').pack()),
    ]);
    await db.kvSet(SyncClient.replicaRoleKey, DeviceRole.kitchen);
    await db.kvSet(SyncClient.replicaAdminKey, 'false');
    final hlc = const Hlc(1000, 0, 'hub').pack();
    hub.snapshot = {
      'seq': 10,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'Home'},
        ],
        'notes': [
          {'id': 'n-old', 'body': 'history from before the cursor', 'sync_hlc': hlc, 'sync_clock': jsonEncode({'body': hlc})},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final msg = SyncMessage.decode(data as String);
        if (msg is! HelloMsg) return;
        hub.hellos.add(msg);
        if (i == 1) {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(OpsMsg(ops: [
            SeqOp(5, Op(id: 'op-future-table', table: 'notes', rowId: 'n-old', kind: OpKind.upsert, fields: const {'body': 'history from before the cursor'}, hlc: hlc)),
          ], upTo: 5, live: true).encode());
        } else {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 10, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(const OpsMsg(ops: [], upTo: 10, live: true).encode());
        }
      });
    };

    final old = connect(db, _NarrowStore(db, hiddenTables: {'notes'}), 'old-build');
    old.start();
    await eventually(() => old.state.phase == SyncPhase.live, reason: 'old build live');
    expect(await db.kvGet(SyncClient.cursorKey), '5');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNotNull);
    await old.stop();

    // A newer binary that STILL does not know `notes` must not clear the
    // marker or ignore the skipped history through a snapshot.
    final midStore = _NarrowStore(db, hiddenTables: {'notes'});
    final mid = connect(db, midStore, 'mid-build');
    mid.start();
    await eventually(() => mid.state.phase == SyncPhase.live, reason: 'intermediate build live');
    expect(hub.snapshots, 0, reason: 'no recovery snapshot while the table is still unknown');
    expect(hub.hellos.last.since, 5, reason: 'intermediate build keeps the saved cursor');
    expect(await db.kvGet(SyncClient.cursorKey), '10');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNotNull, reason: 'marker survives the app-version change');
    expect(await midStore.readRow('notes', 'n-old'), isNull);
    await mid.stop();

    final fresh = SyncStore(db);
    final newClient = connect(db, fresh, 'later-build');
    newClient.start();
    await eventually(() => newClient.state.phase == SyncPhase.live && hub.snapshots == 1, reason: 'later build snapshot');
    expect(hub.hellos.last.since, 0, reason: 'later build still asks for a snapshot from the beginning');
    expect((await fresh.readRow('notes', 'n-old'))?['body'], 'history from before the cursor');
    expect(await db.kvGet(SyncClient.cursorKey), '10');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNull, reason: 'marker cleared only once the skipped table is understood');
    await newClient.stop();
  });

  test('finding 10: skipped unknown-column op recovers through a snapshot when the store is expanded', () async {
    final db = DearthDb(NativeDatabase.memory());
    addTearDown(db.close);
    final oldStore = _NarrowStore(db, hiddenColumns: {
      'notes': {'pinned'},
    });
    final hlc = const Hlc(1000, 0, 'hub').pack();
    hub.snapshot = {
      'seq': 10,
      'schema': kSchemaMajor,
      'tables': {
        'households': [
          {'id': Ids.household, 'name': 'Home'},
        ],
        'notes': [
          {'id': 'n1', 'body': 'from op', 'pinned': true, 'sync_hlc': hlc, 'sync_clock': jsonEncode({'body': hlc, 'pinned': hlc})},
        ],
      },
    };
    hub.onSocket = (ws, i) async {
      ws.listen((data) {
        final msg = SyncMessage.decode(data as String);
        if (msg is! HelloMsg) return;
        if (i == 1) {
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 1, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(OpsMsg(ops: [
            SeqOp(5, Op(id: 'op-future-column', table: 'notes', rowId: 'n1', kind: OpKind.upsert, fields: const {'body': 'from op', 'pinned': true}, hlc: hlc)),
          ], upTo: 5, live: true).encode());
        } else {
          hub.hellos.add(msg);
          ws.add(const WelcomeMsg(deviceId: 'd1', role: DeviceRole.kitchen, admin: false, seq: 10, hubTimeMs: 0, snapshotRequired: false).encode());
          ws.add(const OpsMsg(ops: [], upTo: 10, live: true).encode());
        }
      });
    };

    final old = connect(db, oldStore, 'same-build');
    old.start();
    await eventually(() => old.state.phase == SyncPhase.live, reason: 'old schema live');
    final oldRow = await oldStore.readRow('notes', 'n1');
    expect(oldRow?['body'], 'from op');
    expect(oldRow?['pinned'], isNot(true));
    expect(await db.kvGet(SyncClient.cursorKey), '5');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNotNull);
    await old.stop();

    // Same binary version, but the real store now knows the column (simulating
    // an expanded schema/store after an upgrade).
    final fresh = SyncStore(db);
    final newClient = connect(db, fresh, 'same-build');
    newClient.start();
    await eventually(() => newClient.state.phase == SyncPhase.live && hub.snapshots == 1, reason: 'expanded store snapshot');
    expect(hub.hellos.single.since, 0);
    final recovered = await fresh.readRow('notes', 'n1');
    expect(recovered?['body'], 'from op');
    expect(recovered?['pinned'] == true || recovered?['pinned'] == 1, isTrue, reason: 'unknown-column value recovered from the snapshot');
    expect(await db.kvGet(SyncClient.cursorKey), '10');
    expect(await db.kvGet(SyncClient.forwardCompatKey), isNull);
  });
}
