import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/api/core_routes.dart' show debugSnapshotBeforeRecord;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _admin = {'x-dearth-admin': 'test-admin', 'content-type': 'application/json'};

class _Display {
  _Display(this.hub, this.token);
  final DearthHub hub;
  final String token;
  late WebSocketChannel ws;
  final messages = StreamController<SyncMessage>.broadcast();
  final received = <SeqOp>[];
  final closed = Completer<void>();
  int seq = 0;
  int? closeCode;
  final clock = HlcClock('dev');

  Future<WelcomeMsg> connect({int since = 0, String? role, bool? admin}) async {
    ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${hub.port}/api/sync'));
    ws.stream.listen(
      (f) {
        final m = SyncMessage.decode(f as String);
        if (m is OpsMsg) {
          seq = m.upTo;
          received.addAll(m.ops);
        }
        messages.add(m);
      },
      onDone: () {
        closeCode = ws.closeCode;
        if (!closed.isCompleted) closed.complete();
      },
      onError: (Object _) {
        if (!closed.isCompleted) closed.complete();
      },
      cancelOnError: true,
    );
    final welcome = messages.stream.firstWhere((m) => m is WelcomeMsg || m is ErrorMsg);
    ws.sink.add(HelloMsg(token: token, since: since, role: role, admin: admin).encode());
    final w = await welcome.timeout(const Duration(seconds: 5));
    if (w is ErrorMsg) throw StateError('hello rejected: ${w.code}');
    return w as WelcomeMsg;
  }

  Future<AckMsg> push(List<Op> ops) async {
    final ack = messages.stream.firstWhere((m) => m is AckMsg).timeout(const Duration(seconds: 5));
    ws.sink.add(PushMsg(batch: newId(), ops: ops).encode());
    return await ack as AckMsg;
  }

  Op op(String table, String id, Map<String, Object?> fields) =>
      Op(id: newId(), table: table, rowId: id, kind: OpKind.upsert, fields: fields, hlc: clock.tick().pack());

  Future<void> close() async {
    await ws.sink.close();
    await messages.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;
  late DearthHub hub;

  Uri u(String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');

  Future<Map<String, Object?>> postJson(String path, Map<String, Object?> body, {Map<String, String> headers = _admin}) async {
    final r = await http.post(u(path), headers: headers, body: jsonEncode(body));
    expect(r.statusCode, lessThan(300), reason: '$path → ${r.statusCode} ${r.body}');
    return jsonDecode(r.body) as Map<String, Object?>;
  }

  Future<(String token, String id)> pair(String name, {String role = DeviceRole.kitchen, bool admin = false}) async {
    final enroll = await postJson('/api/admin/enroll', {'name': name, 'role': role, 'admin': admin});
    final claimed = await postJson('/api/pair/claim', {'code': enroll['code'], 'platform': 'test'}, headers: const {'content-type': 'application/json'});
    return (claimed['token']! as String, claimed['deviceId']! as String);
  }

  Future<void> eventually(FutureOr<bool> Function() check, {String? reason}) async {
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (!await check()) {
      if (DateTime.now().isAfter(deadline)) fail('Timed out waiting${reason == null ? '' : ' for $reason'}');
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-connections-test');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false, fakeProviders: true),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('§8.4.6: cursor 0 gets a snapshot even when the op log is empty', () async {
    final (token, _) = await pair('Kitchen');
    await hub.context.kernel.upsert('households', Ids.household, {'name': 'The Parkers'});
    // Simulate compaction / a restored or seeded household with no op log rows.
    await hub.db.customStatement('DELETE FROM op_log');
    expect(await hub.context.kernel.maxSeq(), 0);

    final fresh = _Display(hub, token);
    addTearDown(fresh.close);
    final w = await fresh.connect();
    expect(w.snapshotRequired, isTrue, reason: 'cursor 0 always bootstraps, even with maxSeq 0');
    expect(w.seq, 0);
    final snap = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'})).body) as Map<String, Object?>;
    expect(((snap['tables']! as Map<String, Object?>)['households']! as List), isNotEmpty);

    // A device whose saved cursor was reset to 0 for repair reconnects the same way.
    final reconnect = _Display(hub, token);
    addTearDown(reconnect.close);
    final w2 = await reconnect.connect();
    expect(w2.snapshotRequired, isTrue);
  });

  test('§9.2/SEC-15: role/admin changes while connected update Hub enforcement and reconnect the display', () async {
    final (token, id) = await pair('Kitchen');
    final d = _Display(hub, token);
    addTearDown(d.close);
    final first = await d.connect();
    expect((first.role, first.admin), (DeviceRole.kitchen, false));
    expect(first.snapshotRequired, isTrue);

    // Direct auth changes still enforce on the very next push because the
    // session re-resolves its identity from auth.
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom);
    final demoted = await d.push([d.op('lists', 'l1', {'title': 'Groceries'})]);
    expect(demoted.rejected.single.reason, 'acl:role');
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kitchen);
    final promoted = await d.push([d.op('lists', 'l1', {'title': 'Groceries'})]);
    expect(promoted.accepted, hasLength(1));

    // The admin route drops sessions for a role change; 4001 makes the app
    // reconnect rather than showing the unpaired screen.
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    await eventually(() => d.closed.isCompleted, reason: 'the session to close on role change');
    expect(d.closeCode, 4001);

    final d2 = _Display(hub, token);
    addTearDown(d2.close);
    final second = await d2.connect(since: await hub.context.kernel.maxSeq());
    expect(second.role, DeviceRole.kidRoom);
    expect(second.admin, isFalse);
    expect(second.snapshotRequired, isTrue, reason: 'a role change forces a snapshot, even for a live cursor');

    // Admin promotion/demotion over the same route refreshes Welcome and the
    // admin-token check sees the new flag.
    expect((await http.get(u('/api/admin/status'), headers: {'authorization': 'Bearer $token'})).statusCode, 403);
    await postJson('/api/admin/devices/$id', {'admin': true});
    await eventually(() => d2.closed.isCompleted, reason: 'the session to close on admin change');
    expect(d2.closeCode, 4001);
    final d3 = _Display(hub, token);
    addTearDown(d3.close);
    final third = await d3.connect(since: await hub.context.kernel.maxSeq());
    expect((third.role, third.admin), (DeviceRole.kidRoom, true));
    expect((await http.get(u('/api/admin/status'), headers: {'authorization': 'Bearer $token'})).statusCode, 200);

    await postJson('/api/admin/devices/$id', {'admin': false});
    await eventually(() => d3.closed.isCompleted, reason: 'the session to close on admin demotion');
    final d4 = _Display(hub, token);
    addTearDown(d4.close);
    final fourth = await d4.connect(since: await hub.context.kernel.maxSeq());
    expect(fourth.admin, isFalse);
    expect((await http.get(u('/api/admin/status'), headers: {'authorization': 'Bearer $token'})).statusCode, 403);
  });

  test('§9.2/SEC-15: offline role changes force a snapshot both ways from the hello replica identity', () async {
    final (token, id) = await pair('Kid display', role: DeviceRole.kidRoom);
    final hash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('recipes', 'r1', {'title': 'Soup'});
    await hub.context.kernel.upsert('profiles', 'p1', {'name': 'Mom', 'role': 'adult', 'pin_hash': hash});

    Future<Map<String, Object?>> snapshot() async =>
        jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'})).body) as Map<String, Object?>;
    Future<Map<String, Object?>> tables() async => (await snapshot())['tables']! as Map<String, Object?>;

    // A kid-room replica starts out without lists/recipes and without hashes.
    final d = _Display(hub, token);
    addTearDown(d.close);
    final first = await d.connect(role: DeviceRole.kidRoom, admin: false);
    expect(first.snapshotRequired, isTrue);
    final kidTables = await tables();
    expect(kidTables, isNot(contains('lists')));
    expect(kidTables, isNot(contains('recipes')));
    expect(((kidTables['profiles']! as List).single as Map)['pin_hash'], isNull);

    // Offline promotion: auth changes while the device is away; its hello
    // says its replica was built as kid_room, so the Hub forces a snapshot.
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kitchen);
    final d2 = _Display(hub, token);
    addTearDown(d2.close);
    final promoted = await d2.connect(since: await hub.context.kernel.maxSeq(), role: DeviceRole.kidRoom, admin: false);
    expect(promoted.role, DeviceRole.kitchen);
    expect(promoted.snapshotRequired, isTrue, reason: 'promotion must deliver previously hidden tables');
    final promotedTables = await tables();
    expect((promotedTables['lists']! as List).cast<Map<String, Object?>>(), contains(containsPair('title', 'Groceries')));
    expect((promotedTables['recipes']! as List).cast<Map<String, Object?>>(), contains(containsPair('title', 'Soup')));
    final promotedRows = (promotedTables['profiles']! as List).cast<Map<String, Object?>>();
    expect(promotedRows.map((r) => r['id']), contains('p1'));
    expect(promotedRows.firstWhere((r) => r['id'] == 'p1')['pin_hash'], hash);

    // Offline demotion: a replica built as kitchen reconnects after auth
    // becomes kid_room; its snapshot must hide those tables and the PIN hash.
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom);
    final d3 = _Display(hub, token);
    addTearDown(d3.close);
    final demoted = await d3.connect(since: await hub.context.kernel.maxSeq(), role: DeviceRole.kitchen, admin: false);
    expect(demoted.role, DeviceRole.kidRoom);
    expect(demoted.snapshotRequired, isTrue, reason: 'demotion must clear rows the role may no longer hold');
    final demotedTables = await tables();
    expect(demotedTables, isNot(contains('lists')));
    expect(demotedTables, isNot(contains('recipes')));
    expect(((demotedTables['profiles']! as List).single as Map)['pin_hash'], isNull);
  });

  test('§9.2/SEC-15: an admin role change while a device is offline marks its next hello for a snapshot', () async {
    final (token, id) = await pair('Old client');
    final seq = await hub.context.kernel.maxSeq();
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    final d = _Display(hub, token);
    addTearDown(d.close);
    // No replica identity in hello (older app): the Hub's marker still wins.
    final w = await d.connect(since: seq);
    expect(w.role, DeviceRole.kidRoom);
    expect(w.snapshotRequired, isTrue);
  });

  test('§9.2/SEC-15: enroll replaces promotes a device, updates its synced row, closes its socket and snapshots once', () async {
    final (token, id) = await pair('Kid display', role: DeviceRole.kidRoom);
    await hub.context.kernel.upsert('devices', id, {'orientation': 'landscape', 'settings': '{"theme":"evening"}'});
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('recipes', 'r1', {'title': 'Soup'});
    final hash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('profiles', 'p1', {'name': 'Mom', 'role': 'adult', 'pin_hash': hash});

    final live = _Display(hub, token);
    addTearDown(live.close);
    final before = await live.connect(since: await hub.context.kernel.maxSeq());
    expect(before.role, DeviceRole.kidRoom);

    // Admin brings the same device id back with a new role and name.
    final enroll = await postJson('/api/admin/enroll', {'name': 'Promoted', 'role': DeviceRole.kitchen, 'replaces': id});
    final claimed = await postJson('/api/pair/claim', {'code': enroll['code'], 'platform': 'android'}, headers: const {'content-type': 'application/json'});
    expect(claimed['deviceId'], id);
    expect((claimed['role'], claimed['name']), (DeviceRole.kitchen, 'Promoted'));
    expect(claimed['token'], isNot(token));

    await eventually(() => live.closed.isCompleted, reason: 'the old session closes when the device is re-keyed');
    expect(live.closeCode, 4001);
    expect((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'})).statusCode, 401, reason: 'old token stops');
    final row = await hub.context.kernel.store.readRow('devices', id);
    expect((row!['role'], row['name']), (DeviceRole.kitchen, 'Promoted'));
    expect(row['orientation'], 'landscape', reason: 'returning display keeps its row settings');
    expect(row['settings'], '{"theme":"evening"}');

    final seq = await hub.context.kernel.maxSeq();
    final d2 = _Display(hub, claimed['token']! as String);
    addTearDown(d2.close);
    final promoted = await d2.connect(since: seq);
    expect(promoted.role, DeviceRole.kitchen);
    expect(promoted.snapshotRequired, isTrue, reason: 'the enrollment role change forces a snapshot');
    final tables = ((jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer ${claimed['token']}'})).body) as Map<String, Object?>)['tables']! as Map<String, Object?>);
    expect((tables['lists']! as List).cast<Map<String, Object?>>(), contains(containsPair('title', 'Groceries')));
    final people = (tables['profiles']! as List).cast<Map<String, Object?>>();
    expect(people.firstWhere((r) => r['id'] == 'p1')['pin_hash'], hash);

    // Snapshot served cleared the marker: a legacy reconnect does not repeat it.
    final d3 = _Display(hub, claimed['token']! as String);
    addTearDown(d3.close);
    final again = await d3.connect(since: seq);
    expect(again.snapshotRequired, isFalse, reason: 'legacy client gets one forced snapshot, not every reconnect');
  });

  test('§9.2/SEC-15: enroll replaces demotes a live device and its snapshot drops lists and PIN hashes', () async {
    final (token, id) = await pair('Kitchen');
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('recipes', 'r1', {'title': 'Soup'});
    final hash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('profiles', 'p1', {'name': 'Mom', 'role': 'adult', 'pin_hash': hash});

    final live = _Display(hub, token);
    addTearDown(live.close);
    final before = await live.connect(since: await hub.context.kernel.maxSeq(), role: DeviceRole.kitchen);
    expect(before.role, DeviceRole.kitchen);

    final enroll = await postJson('/api/admin/enroll', {'name': 'Kid again', 'role': DeviceRole.kidRoom, 'replaces': id});
    final claimed = await postJson('/api/pair/claim', {'code': enroll['code'], 'platform': 'test'}, headers: const {'content-type': 'application/json'});
    expect((claimed['role'], claimed['name']), (DeviceRole.kidRoom, 'Kid again'));
    await eventually(() => live.closed.isCompleted, reason: 'live session closes on demotion');
    expect(live.closeCode, 4001);
    final row = await hub.context.kernel.store.readRow('devices', id);
    expect((row!['role'], row['name']), (DeviceRole.kidRoom, 'Kid again'));

    final seq = await hub.context.kernel.maxSeq();
    final d2 = _Display(hub, claimed['token']! as String);
    addTearDown(d2.close);
    final demoted = await d2.connect(since: seq);
    expect(demoted.role, DeviceRole.kidRoom);
    expect(demoted.snapshotRequired, isTrue);
    final tables = ((jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer ${claimed['token']}'})).body) as Map<String, Object?>)['tables']! as Map<String, Object?>);
    expect(tables, isNot(contains('lists')));
    expect(tables, isNot(contains('recipes')));
    final people = (tables['profiles']! as List).cast<Map<String, Object?>>();
    expect(people.firstWhere((r) => r['id'] == 'p1')['pin_hash'], isNull);

    final d3 = _Display(hub, claimed['token']! as String);
    addTearDown(d3.close);
    final again = await d3.connect(since: seq);
    expect(again.snapshotRequired, isFalse, reason: 'marker cleared by the next hello proving the snapshot was applied');
  });

  test('§9.2/SEC-15: pending snapshot marker survives a Hub restart and clears after one legacy snapshot', () async {
    // Restart the Hub on a real database file so the marker persistence is
    // exercised across process-like open/close.
    await hub.stop();
    HubConfig fileConfig() => HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false);
    hub = await DearthHub.start(fileConfig());
    final (token, id) = await pair('Old client');
    final hash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('profiles', 'p1', {'name': 'Mom', 'role': 'adult', 'pin_hash': hash});
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    expect(await hub.context.auth.snapshotRequired(id), isTrue);

    await hub.stop();
    hub = await DearthHub.start(fileConfig());
    expect(await hub.context.auth.snapshotRequired(id), isTrue, reason: 'marker survives a Hub restart');

    final seq2 = await hub.context.kernel.maxSeq();
    final d1 = _Display(hub, token);
    addTearDown(d1.close);
    final first = await d1.connect(since: seq2);
    expect(first.role, DeviceRole.kidRoom);
    expect(first.snapshotRequired, isTrue, reason: 'a legacy hello (no role/admin) still gets its snapshot');
    final snapshotJson = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'})).body) as Map<String, Object?>;
    final snapshotSeq = (snapshotJson['seq']! as num).toInt();
    final tables = snapshotJson['tables']! as Map<String, Object?>;
    expect(snapshotSeq, seq2);
    expect(tables, isNot(contains('lists')));
    final people = (tables['profiles']! as List).cast<Map<String, Object?>>();
    expect(people.firstWhere((r) => r['id'] == 'p1')['pin_hash'], isNull);
    final pending = await hub.context.auth.snapshotMarker(id);
    expect(pending, isNotNull);
    expect(pending!.snapshotSeq, snapshotSeq, reason: 'the marker records the served snapshot seq until the client proves it applied it');
    expect(await hub.context.auth.snapshotRequired(id), isTrue, reason: 'serving the snapshot does not clear the marker before delivery is proven');

    final d2 = _Display(hub, token);
    addTearDown(d2.close);
    final second = await d2.connect(since: seq2);
    expect(second.snapshotRequired, isFalse, reason: 'legacy client is not snapshotted every reconnect');
    expect(await hub.context.auth.snapshotRequired(id), isFalse, reason: 'the next hello with since >= snapshotSeq clears the marker');

    // A client that does send its old replica identity still forces a
    // snapshot on mismatch even without a persisted marker.
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kitchen);
    await hub.context.auth.clearSnapshotRequired(id);
    final d3 = _Display(hub, token);
    addTearDown(d3.close);
    final mismatch = await d3.connect(since: seq2, role: DeviceRole.kidRoom);
    expect(mismatch.role, DeviceRole.kitchen);
    expect(mismatch.snapshotRequired, isTrue);
  });

  test('§9.2/SEC-15: a dropped legacy snapshot fetch keeps the marker and forces another snapshot', () async {
    final (token, id) = await pair('Old client');
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await hub.context.kernel.upsert('profiles', 'p1', {'name': 'Mom', 'role': 'adult', 'pin_hash': hashPin('2468', iterations: 1)});
    final oldCursor = await hub.context.kernel.maxSeq();
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    final marker = await hub.context.auth.snapshotMarker(id);
    expect(marker?.role, DeviceRole.kidRoom);
    expect(marker?.admin, isFalse);

    final d1 = _Display(hub, token);
    final first = await d1.connect(since: oldCursor);
    expect(first.snapshotRequired, isTrue);
    // The Hub serves the snapshot, but we discard it as if the response
    // dropped before reaching the legacy client.
    final served = await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
    expect(served.statusCode, 200);
    final servedSeq = ((jsonDecode(served.body) as Map<String, Object?>)['seq']! as num).toInt();
    expect(servedSeq, greaterThan(oldCursor));
    expect((await hub.context.auth.snapshotMarker(id))?.snapshotSeq, servedSeq);
    await d1.close();

    // Reconnecting with the still-old cursor must still force a snapshot.
    final d2 = _Display(hub, token);
    addTearDown(d2.close);
    final retry = await d2.connect(since: oldCursor);
    expect(retry.snapshotRequired, isTrue, reason: 'a dropped legacy fetch must not lose the role-change marker');
    final markerAfter = await hub.context.auth.snapshotMarker(id);
    expect(markerAfter?.snapshotSeq != null, isTrue);
    expect(await hub.context.auth.snapshotRequired(id), isTrue);

    // Once the client reconnects with the applied snapshot cursor, the marker clears.
    final d3 = _Display(hub, token);
    addTearDown(d3.close);
    final applied = await d3.connect(since: servedSeq);
    expect(applied.snapshotRequired, isFalse);
    expect(await hub.context.auth.snapshotRequired(id), isFalse);
  });

  test('§9.2/SEC-15: a demotion marker is not cleared by a hello claiming the new role with an old cursor', () async {
    final (token, id) = await pair('Demoted display');
    await hub.context.kernel.upsert('notes', 'n1', {'body': 'before'});
    final oldCursor = await hub.context.kernel.maxSeq();
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom);
    final marker = await hub.context.auth.snapshotMarker(id);
    expect(marker?.role, DeviceRole.kidRoom);
    expect(marker?.admin, isFalse);

    final d1 = _Display(hub, token);
    addTearDown(d1.close);
    final first = await d1.connect(since: oldCursor, role: DeviceRole.kidRoom, admin: false);
    expect(first.snapshotRequired, isTrue, reason: 'claiming the new role without a served snapshot must not clear the demotion marker');
    expect(await hub.context.auth.snapshotRequired(id), isTrue);
    expect((await hub.context.auth.snapshotMarker(id))?.epoch, marker!.epoch);

    // Even after a snapshot is served, the still-old cursor cannot prove it
    // was applied; only since >= snapshotSeq clears the marker.
    final served = await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
    expect(served.statusCode, 200);
    final servedSeq = ((jsonDecode(served.body) as Map<String, Object?>)['seq']! as num).toInt();
    expect(servedSeq, greaterThan(oldCursor));
    expect((await hub.context.auth.snapshotMarker(id))?.snapshotSeq, servedSeq);
    final d2 = _Display(hub, token);
    addTearDown(d2.close);
    final second = await d2.connect(since: oldCursor, role: DeviceRole.kidRoom, admin: false);
    expect(second.snapshotRequired, isTrue);
    expect(await hub.context.auth.snapshotRequired(id), isTrue);
  });

  test('§9.2/SEC-15: concurrent setDeviceRole during snapshot completion preserves the new marker', () async {
    final (token, id) = await pair('Old client');
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    final before = await hub.context.auth.snapshotMarker(id);
    expect(before?.role, DeviceRole.kidRoom);

    final entered = Completer<void>();
    final release = Completer<void>();
    debugSnapshotBeforeRecord = (deviceId) async {
      if (deviceId == id && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() => debugSnapshotBeforeRecord = null);
    final snapshotFuture = http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
    await entered.future.timeout(const Duration(seconds: 5));
    // A concurrent role change commits a new marker while the old snapshot
    // request is still between build and marker-record.
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kitchen});
    release.complete();
    final snapshot = await snapshotFuture.timeout(const Duration(seconds: 5));
    expect(snapshot.statusCode, 409, reason: 'a stale-role snapshot is refused, not served: ${snapshot.body}');
    expect(snapshot.body, isNot(contains('tables')));
    debugSnapshotBeforeRecord = null;

    final marker = await hub.context.auth.snapshotMarker(id);
    expect(marker?.role, DeviceRole.kitchen, reason: 'the new role change owns the marker');
    expect(marker?.admin, isFalse);
    expect(marker?.epoch, isNot(before!.epoch));
    expect(marker?.snapshotSeq, isNull, reason: 'the stale snapshot completion must not touch the new marker');
    expect((await hub.context.auth.device(id))?.role, DeviceRole.kitchen);
    expect(await hub.context.auth.snapshotRequired(id), isTrue);

    // Direct concurrent clear (the hello proof path) vs role change also
    // leaves the new marker in place, whichever transaction runs first.
    final current = await hub.context.auth.snapshotMarker(id);
    await Future.wait([
      hub.context.auth.clearSnapshotRequired(id, role: DeviceRole.kitchen, admin: false, epoch: current!.epoch),
      hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom),
    ]);
    final after = await hub.context.auth.snapshotMarker(id);
    expect(after?.role, DeviceRole.kidRoom);
    expect(after?.admin, isFalse);
    expect(await hub.context.auth.snapshotRequired(id), isTrue);
  });

  test('§9.2/SEC-15: a demotion during snapshot building discards the old-role PIN hash and keeps the marker pending', () async {
    final (token, id) = await pair('Kitchen display');
    final adultHash = hashPin('2468', iterations: 1);
    await hub.context.kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': adultHash});
    await hub.context.kernel.upsert('lists', 'l1', {'title': 'Groceries'});
    final entered = Completer<void>();
    final release = Completer<void>();
    debugSnapshotBeforeRecord = (deviceId) async {
      if (deviceId == id && !entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() => debugSnapshotBeforeRecord = null);
    final snapshotFuture = http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
    await entered.future.timeout(const Duration(seconds: 5));
    // The snapshot was built as kitchen (with PIN hashes). Demote the device
    // before it is served; the route must discard it rather than leak the old
    // role's data, and leave the kid-room marker pending.
    await postJson('/api/admin/devices/$id', {'role': DeviceRole.kidRoom});
    release.complete();
    final refused = await snapshotFuture.timeout(const Duration(seconds: 5));
    expect(refused.statusCode, 409, reason: refused.body);
    expect(refused.body, isNot(contains('pin_hash')));
    expect(refused.body, isNot(contains('Groceries')));
    debugSnapshotBeforeRecord = null;

    final marker = await hub.context.auth.snapshotMarker(id);
    expect(marker?.role, DeviceRole.kidRoom);
    expect(marker?.snapshotSeq, isNull, reason: 'a refused snapshot is not recorded as served');
    expect(await hub.context.auth.snapshotRequired(id), isTrue);

    // The next fetch builds the current (kid-room) snapshot and strips PIN hashes.
    final ok = await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
    expect(ok.statusCode, 200, reason: ok.body);
    final snap = jsonDecode(ok.body) as Map<String, Object?>;
    final tables = snap['tables']! as Map<String, Object?>;
    expect(tables, isNot(contains('lists')));
    final mom = (tables['profiles']! as List).cast<Map<String, Object?>>().firstWhere((p) => p['id'] == 'p-mom');
    expect(mom['pin_hash'], isNull);
  });

  test('§9.2/SEC-15: an in-flight op after demotion commits never reaches the old-role socket', () async {
    final (token, id) = await pair('Kitchen');
    final (pusherToken, _) = await pair('Pusher');
    await hub.context.kernel.upsert('households', Ids.household, {'name': 'The Parkers'});
    final cursor = await hub.context.kernel.maxSeq();
    final target = _Display(hub, token);
    addTearDown(target.close);
    final pusher = _Display(hub, pusherToken);
    addTearDown(pusher.close);
    await target.connect(since: cursor);
    await pusher.connect(since: cursor);

    final entered = Completer<void>();
    final release = Completer<void>();
    debugBeforeAccept = (device, ops) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      debugBeforeAccept = null;
    });
    final pushing = pusher.push([pusher.op('lists', 'secret-after-demote', {'title': 'Secret'})]);
    await entered.future.timeout(const Duration(seconds: 5));

    // Commit the demotion while the pusher is inside its frame queue. The
    // synced devices role op is emitted from setDeviceRole itself; the old
    // kitchen socket must not get it or the in-flight lists op.
    await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom);
    release.complete();
    final ack = await pushing.timeout(const Duration(seconds: 5));
    expect(ack.accepted, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(target.received.where((o) => o.op.rowId == 'secret-after-demote'), isEmpty, reason: 'old-role socket must not receive the live op');
    expect(target.received.where((o) => o.op.table == 'devices' && o.op.rowId == id), isEmpty, reason: 'old-role socket must not receive its demotion op');

    await hub.context.connections.refreshDevice(id);
    await eventually(() => target.closed.isCompleted, reason: 'the fenced socket to close with 4001');
    expect(target.closeCode, 4001);
  });

  test('§9.2: revocation fences the live socket before an in-flight op lands', () async {
    final (token, id) = await pair('Kitchen');
    final (pusherToken, _) = await pair('Pusher');
    await hub.context.kernel.upsert('households', Ids.household, {'name': 'The Parkers'});
    final cursor = await hub.context.kernel.maxSeq();
    final target = _Display(hub, token);
    addTearDown(target.close);
    final pusher = _Display(hub, pusherToken);
    addTearDown(pusher.close);
    await target.connect(since: cursor);
    await pusher.connect(since: cursor);

    final entered = Completer<void>();
    final release = Completer<void>();
    debugBeforeAccept = (device, ops) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() {
      if (!release.isCompleted) release.complete();
      debugBeforeAccept = null;
    });
    final pushing = pusher.push([pusher.op('lists', 'secret-after-revoke', {'title': 'Secret'})]);
    await entered.future.timeout(const Duration(seconds: 5));

    // Revocation commits (and tombstones the devices row) while the pusher's
    // frame is in flight; the revoked socket must receive neither the
    // tombstone op nor the later live op.
    await hub.context.auth.revoke(id);
    release.complete();
    final ack = await pushing.timeout(const Duration(seconds: 5));
    expect(ack.accepted, hasLength(1));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(target.received.where((o) => o.op.rowId == 'secret-after-revoke'), isEmpty, reason: 'revoked socket must not receive the live op');
    expect(target.received.where((o) => o.op.table == 'devices' && o.op.rowId == id), isEmpty, reason: 'revoked socket must not receive the tombstone op');

    await hub.context.connections.disconnect(id);
    await eventually(() => target.closed.isCompleted, reason: 'the revoked socket to close with 4401');
    expect(target.closeCode, 4401);
  });

  test('HUB-2: an in-flight WebSocket push finishes before ConnectionHub.closeAll returns and the DB stays usable', () async {
    final (token, _) = await pair('Kitchen');
    final d = _Display(hub, token);
    addTearDown(d.close);
    await d.connect(since: await hub.context.kernel.maxSeq(), role: DeviceRole.kitchen, admin: false);

    final entered = Completer<void>();
    final release = Completer<void>();
    debugBeforeAccept = (device, ops) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() => debugBeforeAccept = null);
    final pushOp = d.op('lists', 'l1', {'title': 'Groceries'});
    d.ws.sink.add(PushMsg(batch: newId(), ops: [pushOp]).encode());
    await entered.future.timeout(const Duration(seconds: 5));

    var closed = false;
    final closing = hub.context.connections.closeAll().then((_) => closed = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(closed, isFalse, reason: 'closeAll waits for the in-flight frame queue');
    expect(await hub.db.select(hub.db.households).get(), isNotEmpty, reason: 'database is still open while accept is held');
    expect(await hub.context.kernel.store.readRow('lists', 'l1'), isNull, reason: 'the held push has not been accepted yet');

    release.complete();
    await closing.timeout(const Duration(seconds: 5));
    expect(closed, isTrue);
    expect((await hub.context.kernel.store.readRow('lists', 'l1'))?['title'], 'Groceries', reason: 'closeAll drains the push transaction before returning');
  });

  test('HUB-2: stop waits for an in-flight WebSocket push before closing the database', () async {
    final (token, _) = await pair('Kitchen');
    final d = _Display(hub, token);
    addTearDown(d.close);
    await d.connect(since: await hub.context.kernel.maxSeq(), role: DeviceRole.kitchen, admin: false);

    final entered = Completer<void>();
    final release = Completer<void>();
    debugBeforeAccept = (device, ops) async {
      if (!entered.isCompleted) {
        entered.complete();
        await release.future;
      }
    };
    addTearDown(() => debugBeforeAccept = null);
    final pushOp = d.op('lists', 'l1', {'title': 'Late push'});
    d.ws.sink.add(PushMsg(batch: newId(), ops: [pushOp]).encode());
    await entered.future.timeout(const Duration(seconds: 5));

    var stopped = false;
    final stopping = hub.stop(idleLimit: const Duration(milliseconds: 50)).then((_) => stopped = true);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(stopped, isFalse);
    expect(await hub.db.select(hub.db.households).get(), isNotEmpty, reason: 'stop keeps the DB open until the push finishes');

    release.complete();
    await stopping.timeout(const Duration(seconds: 10));
    expect(stopped, isTrue);
    await expectLater(hub.db.select(hub.db.households).get(), throwsA(isA<StateError>()));
    debugBeforeAccept = null;
  });

  test('HUB-06: a failed role update rolls back and broadcasts no devices op before the outer commit', () async {
    final (_, id) = await pair('Triggered');
    final seen = <SeqOp>[];
    void listener(List<SeqOp> ops, DeviceIdentity _) => seen.addAll(ops);
    hub.context.kernel.addListener(listener);
    addTearDown(() => hub.context.kernel.removeListener(listener));
    final seqBefore = await hub.context.kernel.maxSeq();
    expect((await hub.context.auth.device(id))!.role, DeviceRole.kitchen);

    // Fail the snapshot-marker write inside setDeviceRole's outer transaction
    // after the synced devices op has been appended.
    await hub.db.customStatement("CREATE TRIGGER hub06_fail_kv BEFORE INSERT ON kv_entries BEGIN SELECT RAISE(ABORT, 'kv write blocked'); END");
    addTearDown(() => hub.db.customStatement('DROP TRIGGER IF EXISTS hub06_fail_kv'));
    await expectLater(hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom), throwsA(anything));

    expect(seen, isEmpty, reason: 'the devices op must not be emitted before the outer transaction commits');
    expect((await hub.context.auth.device(id))!.role, DeviceRole.kitchen, reason: 'auth row rolled back');
    expect((await hub.context.kernel.store.readRow('devices', id))?['role'], DeviceRole.kitchen, reason: 'synced devices row rolled back');
    expect(await hub.context.kernel.maxSeq(), seqBefore, reason: 'no op-log entry survives the rollback');
  });

  test('P3: changing an unknown device id returns 404 and writes no synced devices row', () async {
    final response = await http.post(u('/api/admin/devices/ghost-device'), headers: _admin, body: jsonEncode({'role': DeviceRole.kitchen}));
    expect(response.statusCode, 404);
    expect((jsonDecode(response.body) as Map<String, Object?>)['error'], 'unknown_device');
    expect(await hub.context.kernel.store.readRow('devices', 'ghost-device'), isNull);
    expect(await hub.context.auth.setDeviceRole('ghost-device', role: DeviceRole.kitchen), isFalse);
    expect(await hub.context.kernel.store.readRow('devices', 'ghost-device'), isNull);
  });

  test('P3: revoked and unknown ids are rejected by admin device update, delete and enroll', () async {
    final (_, id) = await pair('Removable');
    final removed = await http.delete(u('/api/admin/devices/$id'), headers: _admin);
    expect(removed.statusCode, 200, reason: removed.body);
    expect((await hub.context.auth.device(id))?.revokedMs, isNotNull);

    final seqBefore = await hub.context.kernel.maxSeq();
    final pairingsBefore = (await hub.db.select(hub.db.pairings).get()).length;
    Future<void> expectUnknown(http.Response response) async {
      expect(response.statusCode, 404, reason: response.body);
      expect((jsonDecode(response.body) as Map<String, Object?>)['error'], 'unknown_device');
    }

    await expectUnknown(await http.post(u('/api/admin/devices/$id'), headers: _admin, body: jsonEncode({'role': DeviceRole.kidRoom, 'admin': true})));
    final after = await hub.context.auth.device(id);
    expect((after?.role, after?.admin), (DeviceRole.kitchen, false));
    expect(await hub.context.kernel.maxSeq(), seqBefore, reason: 'no synced devices op for a revoked id');
    expect(await hub.context.auth.setDeviceRole(id, role: DeviceRole.kidRoom), isFalse);
    expect(await hub.context.kernel.maxSeq(), seqBefore, reason: 'setDeviceRole is a no-op for revoked rows');

    await expectUnknown(await http.delete(u('/api/admin/devices/$id'), headers: _admin));
    await expectUnknown(await http.post(u('/api/admin/enroll'), headers: _admin, body: jsonEncode({'name': 'Returning', 'replaces': id})));
    await expectUnknown(await http.post(u('/api/admin/enroll'), headers: _admin, body: jsonEncode({'name': 'Ghost', 'replaces': 'ghost-device'})));
    expect((await hub.db.select(hub.db.pairings).get()).length, pairingsBefore, reason: 'rejected enroll creates no pairing row');
  });
}
