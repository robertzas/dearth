import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_integrations/dearth_integrations.dart' show Fetcher, RecipeQuery;
import 'package:drift/drift.dart' show BooleanExpressionOperators, driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

const _admin = {'x-dearth-admin': 'test-admin', 'content-type': 'application/json'};

/// A 1×1 PNG for tests that must not depend on libvips being installed.
final _tinyPng = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');

/// A test device speaking the sync protocol.
class TestDevice {
  TestDevice(this.hub, this.token);
  final DearthHub hub;
  final String token;
  late WebSocketChannel ws;
  final messages = StreamController<SyncMessage>.broadcast();
  final received = <SeqOp>[];
  int seq = 0;
  final clock = HlcClock('dev${DateTime.now().microsecondsSinceEpoch}');

  Future<WelcomeMsg> connect({int since = -1, int? port}) async {
    ws = WebSocketChannel.connect(Uri.parse('ws://127.0.0.1:${port ?? hub.port}/api/sync'));
    ws.stream.listen((f) {
      final m = SyncMessage.decode(f as String);
      if (m is OpsMsg) {
        received.addAll(m.ops);
        seq = m.upTo;
      }
      messages.add(m);
    });
    final welcome = messages.stream.firstWhere((m) => m is WelcomeMsg || m is ErrorMsg);
    ws.sink.add(HelloMsg(token: token, since: since < 0 ? seq : since).encode());
    final w = await welcome.timeout(const Duration(seconds: 5));
    if (w is ErrorMsg) throw StateError('hello rejected: ${w.code}');
    return w as WelcomeMsg;
  }

  Future<AckMsg> push(List<Op> ops) async {
    final ack = messages.stream.firstWhere((m) => m is AckMsg).timeout(const Duration(seconds: 5));
    ws.sink.add(PushMsg(batch: newId(), ops: ops).encode());
    return await ack as AckMsg;
  }

  Op op(String table, String id, Map<String, Object?> fields, {OpKind kind = OpKind.upsert, String? actor}) =>
      Op(id: newId(), table: table, rowId: id, kind: kind, fields: fields, hlc: clock.tick().pack(), actor: actor);

  Future<void> close() async => ws.sink.close();
}

/// A kernel whose op-log pages wait for [gate], so a device stays mid catch-up.
class _HeldKernel extends HubKernel {
  _HeldKernel(super.db);
  Completer<void>? gate;

  @override
  Future<int?> pageEnd(int since, {int limit = 1000}) async {
    final end = await super.pageEnd(since, limit: limit);
    await gate?.future;
    return end;
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late DearthHub hub;
  late Directory dir;

  Uri u(String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');
  Future<Map<String, Object?>> postJson(String path, Object body, {Map<String, String>? headers}) async {
    final r = await http.post(u(path), headers: {'content-type': 'application/json', ...?headers}, body: jsonEncode(body));
    expect(r.statusCode, lessThan(300), reason: '$path → ${r.statusCode} ${r.body}');
    return jsonDecode(r.body) as Map<String, Object?>;
  }

  Future<String> pairDevice(String name, {String role = 'kitchen', bool admin = false}) async {
    final start = await postJson('/api/pair/start', {'name': name, 'platform': 'test', 'role': role});
    var status = await postJson('/api/pair/status', {'pairingId': start['pairingId'], 'secret': start['secret']});
    expect(status['status'], 'pending');
    await postJson('/api/admin/pair/approve', {'code': start['code'], 'role': role, 'admin': admin}, headers: _admin);
    status = await postJson('/api/pair/status', {'pairingId': start['pairingId'], 'secret': start['secret']});
    expect(status['status'], 'approved');
    final again = await postJson('/api/pair/status', {'pairingId': start['pairingId'], 'secret': start['secret']});
    expect(again['status'], 'claimed', reason: 'token is issued exactly once');
    return status['token']! as String;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-hub-test');
    hub = await DearthHub.start(
      HubConfig(dataDir: dir.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  test('health', () async {
    final r = jsonDecode((await http.get(u('/api/health'))).body) as Map<String, Object?>;
    expect(r['ok'], isTrue);
    expect(r['schema'], kSchemaMajor);
  });

  test('pairing, enrollment and admin auth', () async {
    final token = await pairDevice('Kitchen');
    expect(token, hasLength(64));
    final enroll = await postJson('/api/admin/enroll', {'name': 'Frame', 'role': 'kitchen', 'orientation': 'landscape'}, headers: _admin);
    final claimed = await postJson('/api/pair/claim', {'code': enroll['code'], 'platform': 'android'});
    expect(claimed['status'], 'approved');
    final bad = await http.post(u('/api/pair/claim'), body: jsonEncode({'code': enroll['code']}));
    expect(bad.statusCode, 404, reason: 'codes are single-use');
    final wrongPw = await http.get(u('/api/admin/status'), headers: {'x-dearth-admin': 'nope'});
    expect(wrongPw.statusCode, 403);
    final noAuth = await http.get(u('/api/sync/snapshot'));
    expect(noAuth.statusCode, 401);
  });

  // Read from the route files, so a route added later is swept too: one that
  // forgot its requireDevice/requireAdmin would ship open.
  test('every route but the public few needs a paired device, and every admin route an admin', () async {
    const public = {
      '/api/health', '/api/pair/start', '/api/pair/status', '/api/pair/claim', //
      '/api/oauth/google/callback', '/api/oauth/spotify/callback', '/api/webhooks/google/calendar',
    };
    final routes = [
      for (final f in Directory('lib/src/api').listSync().whereType<File>())
        if (f.path.endsWith('_routes.dart'))
          for (final m in RegExp(r"\b(?:r|admin)\.(get|post|put|delete)\('(/api/[^']*)'").allMatches(f.readAsStringSync())) (m[1]!.toUpperCase(), m[2]!),
    ];
    expect(routes.length, greaterThan(40), reason: 'the route table was read');
    final display = await pairDevice('Playroom', role: DeviceRole.kidRoom);
    Future<int> call(String method, String route, Map<String, String> headers) async {
      // <id> → x; <sha|[a-f0-9]{64}> → a well-formed sha.
      final path = route.replaceAllMapped(RegExp(r'<(\w+)(\|[^>]*)?>'), (m) => m[2] == null ? 'x' : '0' * 64);
      final res = await (http.Request(method, u(path))..headers.addAll(headers)).send();
      await res.stream.drain<void>();
      return res.statusCode;
    }

    for (final (method, route) in routes) {
      if (public.contains(route)) continue;
      expect(await call(method, route, const {}), 401, reason: '$method $route without a token');
      if (route.startsWith('/api/admin/')) expect(await call(method, route, {'authorization': 'Bearer $display'}), 403, reason: '$method $route from a display that isn\'t an admin');
    }
  });

  test('SPEC §9.2: a 401 says what to do: pair first, pair again, or give the admin password', () async {
    Future<String> message(http.Response r) async {
      expect(r.statusCode, 401, reason: r.body);
      final j = jsonDecode(r.body) as Map<String, Object?>;
      expect(j['error'], 'unauthorized');
      return j['message']! as String;
    }

    expect(await message(await http.get(u('/api/sync/snapshot'))), 'Pair this device with the Hub first');
    final gone = await pairDevice('Old browser');
    await hub.context.auth.revoke((await hub.context.auth.deviceForToken(gone))!.deviceId);
    expect(await message(await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $gone'})), contains("isn't paired with the Hub anymore"));
    // An admin call from a removed device: the same "pair again", not a password.
    expect(await message(await http.get(u('/api/admin/oauth/google/start'), headers: {'authorization': 'Bearer $gone'})), contains('anymore'));
    // Approving a pairing with the password field left empty.
    for (final headers in [
      {'content-type': 'application/json'},
      {'content-type': 'application/json', 'x-dearth-admin': ''},
    ]) {
      final r = await http.post(u('/api/admin/pair/approve'), headers: headers, body: jsonEncode({'code': 'ABC123'}));
      expect(await message(r), contains('admin password'));
    }
  });

  test('FR-ADM-01: an admin removes a device, a display removes itself; both leave the list and their tokens stop working', () async {
    final keep = await pairDevice('Kitchen');
    final old = await pairDevice('Old tablet');
    final leaving = await pairDevice('Playroom');
    Future<List<String>> names() async {
      final r = jsonDecode((await http.get(u('/api/admin/status'), headers: _admin)).body) as Map<String, Object?>;
      return [for (final d in r['devices']! as List) (d as Map<String, Object?>)['name']! as String];
    }

    final oldId = (await hub.context.auth.deviceForToken(old))!.deviceId;
    final removed = await http.delete(u('/api/admin/devices/$oldId'), headers: _admin);
    expect(removed.statusCode, 200);
    final bye = await http.delete(u('/api/devices/self'), headers: {'authorization': 'Bearer $leaving'});
    expect(bye.statusCode, 200);
    expect(await names(), ['Kitchen']);
    for (final token in [old, leaving]) {
      final r = await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $token'});
      expect(r.statusCode, 401, reason: 'a removed device has to pair again');
    }
    expect((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $keep'})).statusCode, 200);
    expect((await http.delete(u('/api/devices/self'))).statusCode, 401);
  });

  test('a display that asks for a rejoin code comes back as itself after a reset, settings kept; the old token stops', () async {
    final old = await pairDevice('Kitchen frame', admin: true);
    final id = (await hub.context.auth.deviceForToken(old))!.deviceId;
    await hub.context.kernel.upsert('devices', id, {'settings': '{"theme":"evening"}', 'orientation': 'landscape'});
    final ticket = await postJson('/api/devices/self/rejoin', {'minutes': 30}, headers: {'authorization': 'Bearer $old'});
    expect(ticket['deviceId'], id);
    expect(ticket['expiresInS'], 1800);
    // The frame is wiped; its new install claims the code.
    final claimed = await postJson('/api/pair/claim', {'code': ticket['code'], 'platform': 'android', 'model': 'JT215M'});
    expect(claimed['deviceId'], id, reason: 'the same device, not a new one');
    expect(claimed['name'], 'Kitchen frame');
    expect(claimed['admin'], isTrue);
    final row = await hub.context.kernel.store.readRow('devices', id);
    expect(row!['settings'], '{"theme":"evening"}');
    expect(row['orientation'], 'landscape');
    expect(row['model'], 'JT215M');
    final status = jsonDecode((await http.get(u('/api/admin/status'), headers: _admin)).body) as Map<String, Object?>;
    expect((status['devices']! as List), hasLength(1), reason: 'no second entry for the frame');
    expect((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $old'})).statusCode, 401);
    expect((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer ${claimed['token']}'})).statusCode, 200);
    expect((await http.post(u('/api/pair/claim'), body: jsonEncode({'code': ticket['code']}))).statusCode, 404, reason: 'single use');

    // A device removed after it made its code stays removed.
    final again = await postJson('/api/devices/self/rejoin', {}, headers: {'authorization': 'Bearer ${claimed['token']}'});
    await http.delete(u('/api/admin/devices/$id'), headers: _admin);
    expect((await http.post(u('/api/pair/claim'), body: jsonEncode({'code': again['code']}))).statusCode, 404);
  });

  test('SPEC §8.7: after a restore from a backup, a display that has seen more than the Hub holds reloads from it', () async {
    final device = TestDevice(hub, await pairDevice('Kitchen'));
    final behind = await device.connect(since: 1 << 30);
    expect(behind.snapshotRequired, isTrue);
    await device.close();
  });

  test('SPEC §8.4.3: a device too far behind while it catches up is cut off, and gets everything when it reconnects', () async {
    final device = TestDevice(hub, await pairDevice('Kitchen'));
    final kernel = _HeldKernel(hub.context.kernel.db);
    final server = await shelf_io.serve(ConnectionHub(kernel, hub.context.auth, maxBuffered: 10).handler, '127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    Future<void> write(int n) => kernel.write([for (var i = 0; i < n; i++) kernel.mutator.makeOp('notes', newId(), {'body': 'note $i'})]);
    Future<void> caughtUp() => device.messages.stream.firstWhere((m) => m is OpsMsg && m.live).timeout(const Duration(seconds: 5));

    final cursor = await kernel.maxSeq();
    kernel.gate = Completer();
    await device.connect(since: cursor, port: server.port);
    await write(8);
    await write(8); // past the limit of 10
    for (var i = 0; device.ws.closeCode == null && i < 100; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(device.ws.closeCode, 4413);
    expect(device.received, isEmpty);
    kernel.gate!.complete();

    kernel.gate = null;
    var live = caughtUp();
    await device.connect(since: cursor, port: server.port);
    await live;
    expect(device.received, hasLength(16), reason: 'nothing was lost');
    await device.close();

    // Below the limit the changes made meanwhile arrive on the same socket.
    kernel.gate = Completer();
    device.received.clear();
    live = caughtUp();
    await device.connect(port: server.port);
    await write(8);
    kernel.gate!.complete();
    await live;
    expect(device.received, hasLength(8));
    await device.close();
  });

  test('sync: snapshot bootstrap, live fan-out, ACLs and hub-owned fields', () async {
    final kitchen = TestDevice(hub, await pairDevice('Kitchen'));
    final kid = TestDevice(hub, await pairDevice('Ava room', role: DeviceRole.kidRoom));

    // New devices bootstrap from a snapshot.
    final w = await kitchen.connect(since: 0);
    expect(w.snapshotRequired, isTrue);
    final snap = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer ${kitchen.token}'})).body) as Map<String, Object?>;
    final tables = snap['tables']! as Map<String, Object?>;
    expect((tables['households']! as List), isNotEmpty);
    expect(tables.containsKey('lists'), isTrue);
    final kidSnap = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer ${kid.token}'})).body) as Map<String, Object?>;
    expect((kidSnap['tables']! as Map).containsKey('lists'), isFalse, reason: 'kid room never receives adult lists');
    await kitchen.close();

    kitchen.seq = snap['seq']! as int;
    await kitchen.connect();
    kid.seq = kidSnap['seq']! as int;
    await kid.connect();

    // Kitchen creates an event; the kid room receives it live.
    final got = kid.messages.stream.where((m) => m is OpsMsg && m.ops.any((o) => o.op.rowId == 'ev1')).first.timeout(const Duration(seconds: 5));
    final ack = await kitchen.push([kitchen.op('events', 'ev1', {'title': 'Swim', 'start_ms': 1, 'etag': 'forged'})]);
    expect(ack.accepted, hasLength(1));
    await got;
    final row = await hub.context.kernel.store.readRow('events', 'ev1');
    expect(row!['title'], 'Swim');
    expect(row['etag'], isNull, reason: 'devices cannot write integration-owned fields');

    // Kid room may complete chores but not edit chore definitions or approve.
    final denied = await kid.push([kid.op('chores', 'c1', {'title': 'hacked'})]);
    expect(denied.rejected.single.reason, 'acl:role');
    final approve = await kid.push([kid.op('chore_instances', 'ci1', {'status': 'approved'})]);
    expect(approve.rejected.single.reason, 'acl:approval_requires_adult');
    final todayZone = (await hub.db.select(hub.db.households).getSingle()).timezone;
    final todayIso = HouseholdTime.named(todayZone).today().iso;
    final done = await kid.push([kid.op('chore_instances', 'ci1', {'status': 'done', 'chore_id': 'c1', 'date': todayIso})]);
    expect(done.accepted, hasLength(1));

    // Adults approve with an adult actor AND a Hub-minted proof (SEC-1): the
    // actor string alone is not authority.
    await hub.context.kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': 'adult', 'pin_hash': hashPin('1234')});
    final forged = await kitchen.push([kitchen.op('chore_instances', 'ci1', {'status': 'approved'}, actor: 'profile:p-mom')]);
    expect(forged.rejected.single.reason, 'acl:approval_requires_adult');
    final kitchenId = (await hub.context.auth.deviceForToken(kitchen.token))!.deviceId;
    final proof = AdultProof.sign('a' * 64, profileId: 'p-mom', deviceId: kitchenId, untilMs: DateTime.now().millisecondsSinceEpoch + 60000);
    final adultApprove = await kitchen.push([kitchen.op('chore_instances', 'ci1', {'status': 'approved'}, actor: 'profile:p-mom#$proof')]);
    expect(adultApprove.accepted, hasLength(1));
    // A proof bound to another device or profile is refused.
    final stolen = AdultProof.sign('a' * 64, profileId: 'p-mom', deviceId: 'other-device', untilMs: DateTime.now().millisecondsSinceEpoch + 60000);
    final stolenAck = await kitchen.push([kitchen.op('chore_instances', 'ci1', {'status': 'approved'}, actor: 'profile:p-mom#$stolen')]);
    expect(stolenAck.rejected.single.reason, 'acl:approval_requires_adult');

    // Duplicate pushes are idempotent.
    final dupOp = kitchen.op('notes', 'n1', {'body': 'hi'});
    expect((await kitchen.push([dupOp])).accepted, [dupOp.id]);
    expect((await kitchen.push([dupOp])).accepted, [dupOp.id]);

    // Reconnecting with a cursor replays only newer ops.
    await kitchen.close();
    final before = kitchen.received.length;
    await hub.context.kernel.upsert('notes', 'n2', {'body': 'while offline'});
    await kitchen.connect();
    await kitchen.messages.stream.firstWhere((m) => m is OpsMsg && m.live).timeout(const Duration(seconds: 5));
    expect(kitchen.received.skip(before).map((o) => o.op.rowId), contains('n2'));
    await kitchen.close();
    await kid.close();
  });

  test('FR-KID-13: a kid opens her own jar on any display, only when it is full; the rest of the ledger needs a grown-up', () async {
    final kid = TestDevice(hub, await pairDevice('Ava room', role: DeviceRole.kidRoom));
    final kitchen = TestDevice(hub, await pairDevice('Kitchen'));
    await kid.connect();
    await kitchen.connect();
    final kidDevice = await (hub.db.select(hub.db.deviceAuths)..where((t) => t.name.equals('Ava room'))).getSingle();
    await hub.context.kernel.upsert('devices', kidDevice.deviceId, {'owner_profile_id': 'p-ava'});
      Op entry(TestDevice d, String id, int delta, {String reason = LedgerReason.jarReveal, String currency = Currency.jar, String profile = 'p-ava', String refTable = 'rewards', String refId = 'rw-jar'}) =>
          d.op('ledger_entries', id, {
            'profile_id': profile,
            'currency': currency,
            'delta': delta,
            'reason': reason,
            'ref_table': refTable,
            'ref_id': refId,
          }, kind: OpKind.insertOnly);
    await hub.context.kernel.upsert('profiles', 'p-ava', {'name': 'Ava', 'role': ProfileRole.child});
    await hub.context.kernel.upsert('profiles', 'p-ben', {'name': 'Ben', 'role': ProfileRole.child});
    await hub.context.kernel.upsert('rewards', 'rw-jar', {'title': 'Park trip', 'kind': 'surprise', 'currency': Currency.jar, 'cost': 0, 'active': true});
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final household = await hub.db.select(hub.db.households).getSingle();
    final day = HouseholdTime.named(household.timezone, clock: () => DateTime.fromMillisecondsSinceEpoch(nowMs)).today();
    Future<void> seedChore(String id, String profile, {int jar = 0, int stars = 0}) => hub.context.kernel.upsert('chores', id, {
          'title': id,
          'assignees': [profile],
          'stars': stars,
          'jar': jar,
          'sticker': false,
          'active': true,
        });
    List<Op> earn(TestDevice d, String choreId, String profile, {int jar = 0, int stars = 0}) {
      final inst = choreInstanceId(choreId, day, profile);
      return [
        d.op(
          'chore_instances',
          inst,
          choreInstanceCompletionFields(
            choreId: choreId,
            date: day.iso,
            profileId: profile,
            completedBy: profile,
            completedMs: nowMs,
            rewardStars: stars,
            rewardJar: jar,
            rewardSticker: false,
            rewardNeedsApproval: false,
          ),
        ),
        for (final (currency, delta) in [(Currency.jar, jar), (Currency.star, stars)])
          if (delta > 0)
            d.op('ledger_entries', grantLedgerId('chore_instances', inst, currency), {
              'profile_id': profile,
              'currency': currency,
              'delta': delta,
              'reason': LedgerReason.chore,
              'ref_table': 'chore_instances',
              'ref_id': inst,
              'at_ms': nowMs,
              'by_profile_id': profile,
            }, kind: OpKind.insertOnly),
      ];
    }

    Future<int> jar() async => balances(await hub.db.select(hub.db.ledgerEntries).get(), 'p-ava')[Currency.jar] ?? 0;
    Future<void> refused(TestDevice d, Op op, String why) async => expect((await d.push([op])).rejected.map((r) => r.reason), ['acl:approval_requires_adult'], reason: why);

    await refused(kid, entry(kid, 'open0', -10), 'an empty jar');
    await seedChore('chore-a', 'p-ava', jar: 9);
    await seedChore('chore-b', 'p-ben', jar: 10);
    await kitchen.push([...earn(kitchen, 'chore-a', 'p-ava', jar: 9), ...earn(kitchen, 'chore-b', 'p-ben', jar: 10)]);
    await refused(kid, entry(kid, 'open1', -10), "one short, and her brother's tokens don't count");

    // Offline she fills the jar and opens it: both arrive in one batch.
    await seedChore('chore-kid', 'p-ava', jar: 1);
    final open = entry(kid, 'open2', -10);
    expect((await kid.push([...earn(kid, 'chore-kid', 'p-ava', jar: 1), open])).rejected, isEmpty);
    expect(await jar(), 0);
    expect((await kid.push([open])).accepted, [open.id], reason: 'sent again after a lost ack, it still counts');
    await refused(kid, entry(kid, 'open3', -10), 'it is empty now');

    // A display that isn't an admin device, with grown-up mode locked.
    await seedChore('chore-kitchen', 'p-ava', jar: 10, stars: 10);
    await kitchen.push(earn(kitchen, 'chore-kitchen', 'p-ava', jar: 10, stars: 10));
    expect((await kitchen.push([entry(kitchen, 'open4', -10)])).rejected, isEmpty);
    expect(await jar(), 0);

    await refused(kitchen, entry(kitchen, 'x1', -5, currency: Currency.star), 'the jar gives no way to spend stars');
    await refused(kitchen, entry(kitchen, 'x2', -5, reason: 'manual', currency: Currency.star), 'taking stars away');
    for (final answer in [RedemptionStatus.approved, RedemptionStatus.declined]) {
      await refused(kid, kid.op('redemptions', 'r1', {'status': answer}), 'a reward request is a grown-up\'s to answer');
    }
    expect((await kid.push([kid.op('redemptions', 'r1', {'status': RedemptionStatus.pending, 'profile_id': 'p-ava'})])).rejected, isEmpty);
    await kid.close();
    await kitchen.close();
  });

  test('blobs: upload, content addressing and variants', () async {
    final token = await pairDevice('Phone', role: DeviceRole.personal);
    final file = File('${dir.path}/test.jpg');
    final made = await Process.run('vips', ['black', file.path, '320', '200']).catchError((Object _) => ProcessResult(0, 1, '', ''));
    final hasVips = made.exitCode == 0;
    final bytes = hasVips ? file.readAsBytesSync() : _tinyPng;
    final r = await http.post(u('/api/blobs'), headers: {'authorization': 'Bearer $token', 'content-type': hasVips ? 'image/jpeg' : 'image/png'}, body: bytes);
    expect(r.statusCode, 200, reason: r.body);
    final meta = jsonDecode(r.body) as Map<String, Object?>;
    expect(meta['mime'], hasVips ? 'image/jpeg' : 'image/png');
    final sha = meta['sha']! as String;
    expect((await http.get(u('/api/blobs/$sha'))).statusCode, 401, reason: 'a sha alone opens nothing');
    final back = await http.get(u('/api/blobs/$sha'), headers: {'authorization': 'Bearer $token'});
    expect(back.bodyBytes, bytes);
    await hub.db.customStatement('UPDATE blobs SET created_ms = 1');
    await http.get(u('/api/blobs/$sha'), headers: {'authorization': 'Bearer $token'});
    expect((await hub.context.blobs.entry(sha))!.lastReadMs, isNotNull, reason: 'the clean-up knows it was opened (SPEC §14.4)');
    if (hasVips) {
      expect(meta['width'], 320);
      final small = await http.get(u('/api/blobs/$sha?w=64&h=64&t=$token'));
      expect(small.statusCode, 200);
      expect(small.headers['content-type'], 'image/jpeg');
      expect(small.bodyBytes.length, lessThan(bytes.length));
      final blurred = await http.get(u('/api/blobs/$sha?blur=1&t=$token'));
      expect(blurred.headers['content-type'], 'image/jpeg');
      expect(blurred.bodyBytes, isNot(bytes), reason: 'the original comes back only when vips failed');
    }
    // The upload route sniffs magic bytes: non-images are refused even when
    // they claim an image-ish or plain MIME.
    final notImage = await http.post(u('/api/blobs'), headers: {'authorization': 'Bearer $token', 'content-type': 'text/plain'}, body: utf8.encode('not really an image'));
    expect(notImage.statusCode, 415, reason: notImage.body);
    expect(notImage.body, contains('bad_media_type'));
    expect((await http.get(u('/api/blobs/${'0' * 64}?t=$token'))).statusCode, 404);
  });

  test('recipes (fake providers): search, discover, recommend', () async {
    final token = await pairDevice('Phone', role: DeviceRole.personal);
    final h = {'authorization': 'Bearer $token'};
    final search = jsonDecode((await http.get(u('/api/recipes/search?q=soup'), headers: h)).body) as List;
    expect(search, isNotEmpty);
    final popular = jsonDecode((await http.get(u('/api/recipes/discover/popular?limit=5'), headers: h)).body) as List;
    expect(popular.length, 5);
    final tacos = (jsonDecode((await http.get(u('/api/recipes/search?q=chicken%20tacos'), headers: h)).body) as List).first;
    final rec = jsonDecode((await http.post(u('/api/recipes/recommend'), headers: {...h, 'content-type': 'application/json'}, body: jsonEncode({'recipes': [tacos], 'limit': 5}))).body) as List;
    expect(rec, isNotEmpty);
    expect((rec.first as Map)['why'], startsWith('Uses your'));
  });

  test('FR-RCP-11: "pairs with your plan" offers the family\'s own recipes from the box', () async {
    final token = await pairDevice('Phone', role: DeviceRole.personal);
    final h = {'authorization': 'Bearer $token', 'content-type': 'application/json'};
    final lines = ['2 limes', '1 bunch cilantro', '1 can black beans', '1 red onion', '8 corn tortillas'];
    await hub.context.kernel.upsert('recipes', 'fam-1', {
      'source': 'box',
      'title': 'Grandma Rose’s Bean Tostadas',
      'servings': 4,
      'ingredients': [for (final l in lines) parseIngredientLine(l).toJson()],
      'steps': ['Warm the beans.', 'Pile everything on the tortillas.'],
      'saved': true,
      'deleted': false,
    });
    final planned = RecipeData(id: 'p1', source: 'test', title: 'Lime Chicken', ingredients: [for (final l in ['2 limes', '1 bunch cilantro', '1 lb chicken']) parseIngredientLine(l)]);
    final rec = jsonDecode((await http.post(u('/api/recipes/recommend'), headers: h, body: jsonEncode({'recipes': [planned.toJson()], 'limit': 40}))).body) as List;
    final mine = rec.map((r) => (r as Map)['recipe'] as Map).where((r) => r['id'] == 'fam-1').toList();
    expect(mine, hasLength(1));
    expect(mine.single['title'], 'Grandma Rose’s Bean Tostadas');
  });

  test('every recipe an API returns is kept for good: offline, and after a restart, a search still finds it', () async {
    final fixture = File('../../packages/dearth_integrations/test/fixtures/themealdb_search.json').readAsStringSync();
    var online = true;
    final client = MockClient((req) async {
      if (!online) return http.Response('', 503);
      if (req.url.host.contains('themealdb') && req.url.path.endsWith('search.php')) return http.Response(fixture, 200, headers: {'content-type': 'application/json'});
      return http.Response('', 404);
    });
    final dir2 = await Directory.systemTemp.createTemp('dearth-hub-recipes');
    addTearDown(() => dir2.delete(recursive: true));
    Future<DearthHub> start() => DearthHub.start(
          HubConfig(dataDir: dir2.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
          fetcher: Fetcher(client: client, sleep: (_) async {}),
        );
    var hub2 = await start();
    const query = RecipeQuery(text: 'breadfruit');
    final first = await hub2.context.recipes.search(query);
    expect(first.recipes.map((r) => r.title), contains('Breadfruit Tacos'));
    final kept = await hub2.db.select(hub2.db.recipeCache).get();
    expect(kept.map((r) => r.source).toSet(), {'themealdb'}, reason: 'API recipes, not the bundled catalog');
    expect(kept.map((r) => r.title), containsAll(['Breadfruit Tacos', 'Crock Pot Chicken Baked Tacos']));
    await hub2.stop();

    // The Hub restarts with the internet gone: the recipe is still there.
    online = false;
    hub2 = await start();
    addTearDown(hub2.stop);
    final again = await hub2.context.recipes.search(query);
    expect(again.recipes.map((r) => r.title), contains('Breadfruit Tacos'));
    final tacos = again.recipes.firstWhere((r) => r.title == 'Breadfruit Tacos');
    expect(tacos.ingredients, isNotEmpty, reason: 'the whole recipe, not just its name');
    expect(await hub2.context.recipes.known(tacos.id), isNotNull);
    expect(await hub2.context.recipes.rememberedCount(), kept.length);
  });

  test('integration secrets are write-only; weather job writes the merged report', () async {
    final put = await http.put(u('/api/admin/integrations/weather'), headers: _admin, body: jsonEncode({'apiKey': 'SECRET-123', 'stationId': 'KCOAURORA123'}));
    expect(put.statusCode, 200);
    final view = (await http.get(u('/api/admin/integrations'), headers: _admin)).body;
    expect(view, contains('"hasKey":true'));
    expect(view, isNot(contains('SECRET-123')));

    await hub.context.kernel.upsert('households', Ids.household, {'lat': 39.71, 'lon': -104.7, 'timezone': 'America/Denver', 'location_label': 'Aurora, CO'});
    await hub.context.scheduler.runAndWait('weather');
    final row = await hub.context.kernel.store.readRow('weather_reports', Ids.weather);
    final report = WeatherReport.tryDecode(row!['data'] as String?)!;
    expect(report.daily, hasLength(10));
    expect(report.hourly, hasLength(48));
    // The next refresh sends the new weather, and no health report that says the same (SPEC §8.4.4).
    final before = await hub.context.kernel.maxSeq();
    await hub.context.scheduler.runAndWait('weather');
    final log = await hub.db.select(hub.db.opLog).get();
    expect([for (final o in log) if (o.seq > before) o.tbl], ['weather_reports']);
    expect(log.where((o) => o.tbl == 'weather_reports'), hasLength(1), reason: 'the new report replaces the one before (SPEC §8.4.6)');
  });

  test('SPEC §8.4.6: the log keeps the newest weather report only, and a device that was away gets that one', () async {
    final kernel = hub.context.kernel;
    Future<void> weather(int n) => kernel.upsert('weather_reports', Ids.weather, {'data': '{"n":$n}', 'fetched_ms': n});
    Future<List<Op>> logged(String table) async => [
          for (final o in await kernel.opsSince(0, role: DeviceRole.kitchen))
            if (o.op.table == table) o.op,
        ];

    final device = TestDevice(hub, await pairDevice('Kitchen'));
    await weather(1);
    final cursor = await kernel.maxSeq();
    await kernel.upsert('notes', 'n1', {'body': 'first'});
    await weather(2);
    await kernel.upsert('notes', 'n1', {'body': 'second'});
    await weather(3);
    expect([for (final o in await logged('weather_reports')) o.fields['fetched_ms']], [3]);
    expect(await logged('notes'), hasLength(2), reason: "the family's edits all stay");

    final live = device.messages.stream.firstWhere((m) => m is OpsMsg && m.live).timeout(const Duration(seconds: 5));
    final welcome = await device.connect(since: cursor);
    await live;
    expect(welcome.snapshotRequired, isFalse, reason: 'the gaps in the log are not missing changes');
    expect([for (final o in device.received) o.op.fields['body'] ?? o.op.fields['fetched_ms']], ['first', 'second', 3]);
    expect(device.seq, await kernel.maxSeq());
    await device.close();

    // Half a row leaves the op with the other half in the log.
    await kernel.upsert('weather_reports', Ids.weather, {'fetched_ms': 4});
    expect(await logged('weather_reports'), hasLength(2));
  });

  test('ICS: a link no one can open is refused when it is added', () async {
    for (final url in ['https://[bad/x.ics', 'https:///x.ics', 'ftp://school.test/x.ics']) {
      final res = await http.post(u('/api/admin/calendars/ics'), headers: _admin, body: jsonEncode({'url': url}));
      expect(res.statusCode, 400, reason: url);
    }
  });

  test('ICS job imports, keeps annotations and tombstones removed events', () async {
    var feed = File('../../packages/dearth_integrations/test/fixtures/school.ics').existsSync()
        ? File('../../packages/dearth_integrations/test/fixtures/school.ics').readAsStringSync()
        : 'BEGIN:VCALENDAR\nBEGIN:VEVENT\nUID:a@x\nDTSTART;VALUE=DATE:20261009\nSUMMARY:No school\nEND:VEVENT\n'
            'BEGIN:VEVENT\nUID:b@x\nDTSTART:20261015T150000Z\nDTEND:20261015T160000Z\nSUMMARY:Conferences\nEND:VEVENT\nEND:VCALENDAR\n';
    final server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((req) {
      req.response
        ..headers.contentType = ContentType('text', 'calendar')
        ..write(feed);
      unawaited(req.response.close());
    });
    addTearDown(() => server.close(force: true));
    final created = await postJson('/api/admin/calendars/ics', {'name': 'School', 'url': 'http://127.0.0.1:${server.port}/cal.ics'}, headers: _admin);
    final createdRow = await (hub.db.select(hub.db.calendarSources)..where((t) => t.id.equals(created['id']! as String))).getSingle();
    expect(createdRow.url, 'http://127.0.0.1:${server.port}/cal.ics');
    expect(createdRow.writable, isFalse);
    await hub.context.scheduler.runAndWait('ics');
    final db = hub.db;
    var events = await (db.select(db.events)..where((t) => t.sourceId.equals(created['id']! as String))).get();
    expect(events.where((e) => !e.deleted).map((e) => e.title), containsAll(['No school', 'Conferences']));
    // A device annotates an event; re-import must keep it.
    final noSchool = events.firstWhere((e) => e.title == 'No school');
    await hub.context.kernel.upsert('events', noSchool.id, {'profile_ids': ['p-ava']});
    feed = feed.replaceAll(RegExp(r'BEGIN:VEVENT\nUID:b@x[\s\S]*?END:VEVENT\n'), '');
    await hub.context.kernel.upsert('calendar_sources', created['id']! as String, {'last_sync_ms': null});
    await hub.context.jobs.write('ics:${created['id']}', data: {'fetchedMs': 0});
    await hub.context.scheduler.runAndWait('ics');
    events = await (db.select(db.events)..where((t) => t.sourceId.equals(created['id']! as String))).get();
    expect(events.firstWhere((e) => e.title == 'Conferences').deleted, isTrue);
    expect(events.firstWhere((e) => e.title == 'No school').profileIds, '["p-ava"]');
  });

  test('photo sources: the same album twice is refused, old duplicates fold, removing takes its photos', () async {
    final first = await postJson('/api/admin/photos/sources', {'kind': 'folder', 'config': {'path': '/photos/family'}}, headers: _admin);
    final again = await http.post(u('/api/admin/photos/sources'), headers: _admin, body: jsonEncode({'kind': 'folder', 'config': {'path': '/photos/family/'}}));
    expect(again.statusCode, 409, reason: 'one folder, written two ways');
    // A duplicate added before the Hub refused them, with photos of its own.
    final kernel = hub.context.kernel;
    final keep = first['id']! as String;
    final copy = await kernel.create('photo_sources', {'kind': 'folder', 'name': 'Family', 'config': {'path': '/photos/family'}, 'enabled': true});
    await kernel.upsert('photo_sources', keep, {'item_count': 2});
    for (final (source, n) in [(keep, 2), (copy, 1)]) {
      for (var i = 0; i < n; i++) {
        await kernel.upsert('photo_items', '$source-$i', {'source_id': source, 'remote_id': '$i.jpg', 'blob_ref': 'sha$i'});
      }
    }
    await hub.context.scheduler.runAndWait('photos');
    final db = hub.db;
    final live = await (db.select(db.photoSources)..where((t) => t.deleted.equals(false))).get();
    expect(live.map((s) => s.id), [keep], reason: 'the copy with more photos stays');
    final items = await db.select(db.photoItems).get();
    expect(items.where((i) => i.sourceId == copy).every((i) => i.deleted), isTrue);
    expect(items.where((i) => i.sourceId == keep).every((i) => !i.deleted), isTrue);

    final removed = await http.delete(u('/api/admin/photos/sources/$keep'), headers: _admin);
    expect(removed.statusCode, 200);
    expect((await db.select(db.photoSources).get()).every((s) => s.deleted), isTrue);
    expect((await db.select(db.photoItems).get()).every((i) => i.deleted), isTrue);
    // Gone, it can be added again.
    await postJson('/api/admin/photos/sources', {'kind': 'folder', 'config': {'path': '/photos/family'}}, headers: _admin);
  });

  test('Amazon albums: a big one comes in batches from one listing; a busy reply pauses the source', () async {
    // A 1×1 PNG for every thumbnail.
    final png = _tinyPng;
    var listings = 0, thumbs = 0;
    var busy = false;
    const json = {'content-type': 'application/json'};
    final amazon = MockClient((req) async {
      final path = req.url.path;
      if (path.contains('/photosGroups/shares/')) return http.Response(jsonEncode({'name': 'Family'}), 200, headers: json);
      if (path.contains('/search/groups/')) {
        listings++;
        final first = req.url.queryParameters['offset'] == '0';
        return http.Response(jsonEncode({
          'count': 155,
          'data': [
            if (first)
              for (var i = 0; i < 155; i++) {'id': 'p$i', 'ownerId': 'O1', 'kind': 'FILE', 'contentProperties': {'contentType': 'image/png', 'image': {'width': 1, 'height': 1}}},
          ],
        }), 200, headers: json);
      }
      if (req.url.host.startsWith('thumbnails')) {
        thumbs++;
        return busy ? http.Response('', 503) : http.Response.bytes(png, 200, headers: {'content-type': 'image/png'});
      }
      return http.Response('', 404);
    });
    final dir2 = await Directory.systemTemp.createTemp('dearth-hub-amazon');
    final hub2 = await DearthHub.start(
      HubConfig(dataDir: dir2.path, secretKey: 'a' * 64, port: 0, host: '127.0.0.1', adminPassword: 'test-admin', jobsEnabled: false),
      inMemory: true,
      fetcher: Fetcher(client: amazon, sleep: (_) async {}),
    );
    addTearDown(() async {
      await hub2.stop();
      await dir2.delete(recursive: true);
    });
    final db = hub2.db;
    Future<List<PhotoItem>> items(String source) => (db.select(db.photoItems)..where((t) => t.sourceId.equals(source) & t.deleted.equals(false))).get();
    Future<PhotoSource> source(String id) => (db.select(db.photoSources)..where((t) => t.id.equals(id))).getSingle();
    final family = await hub2.context.kernel.create('photo_sources', {
      'kind': 'amazon',
      'name': 'Photos',
      'config': {'shareUrl': 'https://www.amazon.com/photos/shared/GrOuPiD1234567890ab.SeCrEtToKeN987'},
      'enabled': true,
    });
    await hub2.context.scheduler.runAndWait('photos');
    expect(await items(family), hasLength(150), reason: 'a batch at a time');
    expect((await source(family)).status, 'adding photos · 150 of 155');
    expect(listings, 1);
    // The catch-up batch downloads from the same listing: no new listing.
    await hub2.context.scheduler.runAndWait('photos');
    expect(await items(family), hasLength(155));
    expect(listings, 1, reason: 'listing a big album every 20 s is what got the Hub refused');
    expect((await source(family)).name, 'Family');
    // Nothing new in the album: no op, so no display wakes (SPEC §8.4.4).
    await hub2.context.scheduler.runAndWait('photos'); // "ok · 5 new" becomes "ok"
    final ops = (await db.select(db.opLog).get()).length;
    await hub2.context.scheduler.runAndWait('photos');
    expect(await db.select(db.opLog).get(), hasLength(ops));

    // Another album, while Amazon is refusing thumbnails.
    busy = true;
    final party = await hub2.context.kernel.create('photo_sources', {
      'kind': 'amazon',
      'config': {'shareUrl': 'https://www.amazon.com/photos/shared/PaRtYiD1234567890ab.SeCrEtToKeN123'},
      'enabled': true,
    });
    await hub2.context.scheduler.runAndWait('photos');
    expect(await items(party), isEmpty);
    expect((await source(party)).status, startsWith('paused'));
    final asked = thumbs;
    await hub2.context.scheduler.runAndWait('photos');
    expect(thumbs, asked, reason: 'a paused source is left alone until its wait is over');
    expect(await items(family), hasLength(155), reason: 'the other album is untouched');
  });

  test('§7.2 moving a household: export with its blobs, import into another Hub, the moving household takes over', () async {
    final token = await pairDevice('Kitchen', admin: true);
    final dev = TestDevice(hub, token);
    await dev.connect();
    final avatar = [0xFF, 0xD8, 0xFF, 0xE0, ...utf8.encode('a face photo, uploaded')];
    final up = await http.post(u('/api/blobs'), headers: {'authorization': 'Bearer $token', 'content-type': 'image/jpeg'}, body: avatar);
    final sha = (jsonDecode(up.body) as Map<String, Object?>)['sha']! as String;
    await dev.push([
      dev.op('profiles', 'ava', {'name': 'Ava', 'role': 'child', 'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1, 'crop': [0, 0, 1]})}),
      dev.op('list_items', 'milk', {'list_id': Ids.shoppingList, 'text': 'Milk'}),
      dev.op('list_items', 'gone', {'list_id': Ids.shoppingList, 'text': 'Gone'}),
    ]);
    await hub.context.kernel.write([
      hub.context.kernel.mutator.makeOp('ledger_entries', 'l1', {'profile_id': 'ava', 'currency': 'star', 'delta': 2, 'reason': 'chore'}, kind: OpKind.insertOnly),
    ]);
    await dev.push([dev.op('list_items', 'gone', const {}, kind: OpKind.delete)]);
    await dev.close();
    // A JSON reference keeps its blob through the clean-up.
    expect(await referencedBlobs(hub.db), contains(sha));

    final dir2 = await Directory.systemTemp.createTemp('dearth-hub-test2');
    final other = await DearthHub.start(
      HubConfig(dataDir: dir2.path, secretKey: 'm' * 32, port: 0, host: '127.0.0.1', fakeProviders: true, adminPassword: 'test-admin', jobsEnabled: false, useVips: false),
      inMemory: true,
      timezone: 'Europe/Paris',
    );
    addTearDown(() async {
      await other.stop();
      await dir2.delete(recursive: true);
    });
    Uri o(String path) => Uri.parse('http://127.0.0.1:${other.port}$path');
    expect((await other.db.select(other.db.households).getSingle()).timezone, 'Europe/Paris', reason: 'the built-in Hub passes the device zone');
    await hub.context.kernel.upsert('households', Ids.household, {'name': 'The Moving Family'});
    await other.context.kernel.upsert('list_items', 'milk', {'list_id': Ids.shoppingList, 'text': 'Oat milk'});

    // Exported after the new Hub booted: its defaults are newer, and must still lose.
    final export = jsonDecode((await http.get(u('/api/admin/export?blobs=1'), headers: _admin)).body) as Map<String, Object?>;
    expect([for (final b in export['blobs']! as List) (b as Map)['sha']], [sha]);
    final missing = await http.post(o('/api/admin/blobs/missing'), headers: _admin, body: jsonEncode({'shas': [sha]}));
    expect((jsonDecode(missing.body) as Map)['missing'], [sha]);
    final put = await http.put(o('/api/admin/blobs/$sha?origin=upload'), headers: {..._admin, 'content-type': 'image/jpeg'}, body: avatar);
    expect(put.statusCode, 200, reason: put.body);
    final wrong = await http.put(o('/api/admin/blobs/${'0' * 64}'), headers: {..._admin, 'content-type': 'image/jpeg'}, body: avatar);
    expect(wrong.statusCode, 400, reason: 'the bytes must match the sha');

    final imported = await http.post(o('/api/admin/import'), headers: _admin, body: jsonEncode(export));
    expect(imported.statusCode, 200, reason: imported.body);
    final ava = await (other.db.select(other.db.profiles)..where((p) => p.id.equals('ava'))).getSingle();
    expect(ava.name, 'Ava');
    expect(blobSha(ava.avatarBlob), sha);
    final household = await other.db.select(other.db.households).getSingle();
    expect(household.name, 'The Moving Family');
    expect(household.timezone, isNot('Europe/Paris'), reason: 'the moving household’s settings win over the new Hub’s defaults');
    expect((await other.context.kernel.store.readRow('list_items', 'milk'))?['text'], 'Milk');
    expect((await other.context.kernel.store.readRow('list_items', 'gone'))?['deleted'], 1, reason: 'tombstones come along');
    expect(await other.context.kernel.store.readRow('ledger_entries', 'l1'), isNotNull);
    expect(await other.db.select(other.db.devices).get(), isEmpty, reason: 'each Hub registers its own devices');
    expect((await http.get(o('/api/blobs/$sha'), headers: _admin)).bodyBytes, avatar);
  });

  test('demo seed endpoint builds a full household', () async {
    await postJson('/api/admin/demo-seed', const <String, Object?>{}, headers: _admin);
    final profiles = await hub.db.select(hub.db.profiles).get();
    expect(profiles.map((p) => p.name), contains('Ava'));
  });

  test('ARCH-4: wrong JSON field types are refused with a stable 400, never a 500', () async {
    for (final (method, path, body) in [
      ('POST', '/api/admin/pair/approve', {'code': 5}),
      ('POST', '/api/admin/enroll', {'name': 5, 'role': 'kitchen'}),
      ('POST', '/api/admin/calendars/ics', {'url': 5}),
      ('POST', '/api/admin/photos/sources', {'kind': 5}),
      ('POST', '/api/admin/import', {'tables': 'nope'}),
    ]) {
      final req = http.Request(method, u(path))
        ..headers.addAll(_admin)
        ..body = jsonEncode(body);
      final res = await http.Response.fromStream(await req.send());
      expect(res.statusCode, 400, reason: '$method $path → ${res.statusCode} ${res.body}');
      final j = jsonDecode(res.body) as Map<String, Object?>;
      expect(j['error'], isA<String>());
    }
  });

  test('ARCH-16: admin enrollment and approval reject unknown or unassignable roles', () async {
    for (final role in ['bogus', DeviceRole.custom]) {
      final res = await http.post(u('/api/admin/enroll'), headers: _admin, body: jsonEncode({'name': 'Bad role', 'role': role}));
      expect(res.statusCode, 400, reason: '$role → ${res.body}');
      final j = jsonDecode(res.body) as Map<String, Object?>;
      expect(j['error'], 'invalid_role');
    }
    final start = await postJson('/api/pair/start', {'name': 'Pending kid display', 'platform': 'test', 'role': DeviceRole.kidRoom});
    final badApprove = await http.post(u('/api/admin/pair/approve'), headers: _admin, body: jsonEncode({'code': start['code'], 'role': 'bogus'}));
    expect(badApprove.statusCode, 400);
    // Approving without a role preserves the requested role instead of
    // overriding it with the kitchen default.
    final approved = await http.post(u('/api/admin/pair/approve'), headers: _admin, body: jsonEncode({'code': start['code']}));
    expect(approved.statusCode, 200, reason: approved.body);
    final status = await postJson('/api/pair/status', {'pairingId': start['pairingId'], 'secret': start['secret']});
    expect(status['status'], 'approved');
    expect(status['role'], DeviceRole.kidRoom);
    expect(status['admin'], isFalse);
  });

  test('SEC-1/SEC-3: kid-room snapshots strip PIN hashes, and the Hub verifies a PIN once to mint a proof', () async {
    final adultHash = hashPin('2468', iterations: 1000);
    await hub.context.kernel.upsert('profiles', 'p-mom', {'name': 'Mom', 'role': ProfileRole.adult, 'pin_hash': adultHash});
    final kitchenToken = await pairDevice('Kitchen');
    final kidToken = await pairDevice('Playroom', role: DeviceRole.kidRoom);
    final kidSnap = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $kidToken'})).body) as Map<String, Object?>;
    final kidProfiles = (kidSnap['tables']! as Map<String, Object?>)['profiles']! as List;
    final kidMom = kidProfiles.cast<Map<String, Object?>>().firstWhere((p) => p['id'] == 'p-mom');
    expect(kidMom.containsKey('pin_hash'), isFalse, reason: 'kid room never receives PIN hashes');
    expect(kidMom['pin_hash'], isNull);
    final kitchenSnap = jsonDecode((await http.get(u('/api/sync/snapshot'), headers: {'authorization': 'Bearer $kitchenToken'})).body) as Map<String, Object?>;
    final kitchenProfiles = ((kitchenSnap['tables']! as Map<String, Object?>)['profiles']! as List).cast<Map<String, Object?>>();
    expect(kitchenProfiles.firstWhere((p) => p['id'] == 'p-mom')['pin_hash'], adultHash);

    // Wrong PIN: 403 and counted; right PIN: a device-bound proof the kernel accepts.
    final wrong = await http.post(u('/api/auth/unlock'), headers: {'authorization': 'Bearer $kidToken', 'content-type': 'application/json'}, body: jsonEncode({'pin': '0000'}));
    expect(wrong.statusCode, 403);
    final ok = await http.post(u('/api/auth/unlock'), headers: {'authorization': 'Bearer $kidToken', 'content-type': 'application/json'}, body: jsonEncode({'pin': '2468'}));
    expect(ok.statusCode, 200, reason: ok.body);
    final unlock = jsonDecode(ok.body) as Map<String, Object?>;
    expect(unlock['profileId'], 'p-mom');
    final kid = TestDevice(hub, kidToken);
    await kid.connect(since: kidSnap['seq']! as int);
    final ack = await kid.push([kid.op('ledger_entries', 'l-kid', {'profile_id': 'p-mom', 'currency': Currency.star, 'delta': -1, 'reason': 'manual'}, kind: OpKind.insertOnly, actor: 'profile:p-mom#${unlock['proof']}')]);
    // Kid room may not write non-kid fields/ledger spending; use a kitchen device for the proof acceptance check.
    expect(ack.rejected, isNotEmpty);
    final kitchen = TestDevice(hub, kitchenToken);
    await kitchen.connect(since: kitchenSnap['seq']! as int);
    final wrongDevice = await kitchen.push([kitchen.op('ledger_entries', 'l-proof', {'profile_id': 'p-mom', 'currency': Currency.star, 'delta': -1, 'reason': 'manual'}, kind: OpKind.insertOnly, actor: 'profile:p-mom#${unlock['proof']}')]);
    expect(wrongDevice.rejected.single.reason, 'acl:approval_requires_adult', reason: 'the proof is bound to the kid device');
    // A proof minted for the kitchen device is accepted there.
    final kitchenId = (await hub.context.auth.deviceForToken(kitchenToken))!.deviceId;
    final kitchenProof = AdultProof.sign('a' * 64, profileId: 'p-mom', deviceId: kitchenId, untilMs: DateTime.now().millisecondsSinceEpoch + 60000);
    final okAck = await kitchen.push([kitchen.op('ledger_entries', 'l-proof', {'profile_id': 'p-mom', 'currency': Currency.star, 'delta': -1, 'reason': 'manual'}, kind: OpKind.insertOnly, actor: 'profile:p-mom#$kitchenProof')]);
    expect(okAck.rejected, isEmpty);
  });

  test('OPS-8: /api/admin/metrics exposes read-only gauges for diagnostics', () async {
    final r = await http.get(u('/api/admin/metrics'), headers: _admin);
    expect(r.statusCode, 200, reason: r.body);
    final j = jsonDecode(r.body) as Map<String, Object?>;
    expect(j['uptimeS'], isA<int>());
    expect((j['db']! as Map<String, Object?>)['seq'], isA<int>());
    expect(j['jobs'], isA<List<dynamic>>());
    expect(j['backups'], isA<Map<String, Object?>>());
    expect(jsonEncode(j), isNot(contains('test-admin')));
  });
}
