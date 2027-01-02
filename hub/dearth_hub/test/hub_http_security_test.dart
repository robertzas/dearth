import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:dearth_hub/src/api/core_routes.dart' show debugDiskFreeMbProbe;
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

const _admin = {'x-dearth-admin': 'test-admin'};

Future<DearthHub> _start(
  Directory dir, {
  String? webDir,
  List<String> trustedProxies = const [],
  bool autoApprove = true,
  bool fakeProviders = true,
  String adminPassword = 'test-admin',
}) async {
  final hub = await DearthHub.start(
    HubConfig(
      dataDir: dir.path,
      secretKey: 'a' * 64,
      port: 0,
      host: '127.0.0.1',
      fakeProviders: fakeProviders,
      adminPassword: adminPassword,
      autoApprove: autoApprove,
      jobsEnabled: false,
      webDir: webDir,
      trustedProxies: trustedProxies,
    ),
    inMemory: true,
  );
  addTearDown(hub.stop);
  return hub;
}

Uri _u(DearthHub hub, String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');

Future<http.Response> _postJson(DearthHub hub, String path, Object body, {Map<String, String> headers = const {}}) =>
    http.post(_u(hub, path), headers: {'content-type': 'application/json', ...headers}, body: jsonEncode(body));

Future<Map<String, Object?>> _pair(DearthHub hub, {String role = 'kitchen', String name = 'Display'}) async {
  final start = await _postJson(hub, '/api/pair/start', {'name': name, 'platform': 'test', 'role': role});
  expect(start.statusCode, 200, reason: start.body);
  final body = jsonDecode(start.body) as Map<String, Object?>;
  final status = await _postJson(hub, '/api/pair/status', {'pairingId': body['pairingId'], 'secret': body['secret']});
  expect(status.statusCode, 200, reason: status.body);
  final pair = jsonDecode(status.body) as Map<String, Object?>;
  expect(pair['status'], 'approved', reason: 'autoApprove test Hub');
  return pair;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test('SEC-10: successful admin-password requests never consume the failure budget', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-admin-http');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);

    Future<http.Response> admin(String caller, {String password = 'test-admin'}) => http.get(
          _u(hub, '/api/admin/status'),
          headers: {'x-dearth-admin': password, 'x-forwarded-for': caller},
        );

    // More than the per-caller (10) successful requests from one caller: a
    // moving household/script sends the header with every blob and admin call.
    for (var i = 0; i < 12; i++) {
      final res = await admin('203.0.113.10');
      expect(res.statusCode, 200, reason: 'request $i: ${res.body}');
    }
    // More than the old global (40) successful requests across callers.
    for (var i = 0; i < 45; i++) {
      final res = await admin('198.51.100.${1 + (i % 200)}');
      expect(res.statusCode, 200, reason: 'caller $i: ${res.body}');
    }

    // Wrong passwords are still counted per caller and block that caller.
    for (var i = 0; i < 10; i++) {
      final res = await admin('203.0.113.99', password: 'wrong-password');
      expect(res.statusCode, 403, reason: 'wrong $i: ${res.body}');
    }
    expect((await admin('203.0.113.99', password: 'wrong-password')).statusCode, 429);
    expect((await admin('203.0.113.99')).statusCode, 429, reason: 'per-caller lockout applies to right guesses too');
    // One caller's failures cannot lock admin auth for another caller.
    expect((await admin('203.0.113.100')).statusCode, 200);
  });

  test('SEC-8/10: 20 rotating addresses full of wrong passwords cannot lock out a legitimate caller or loopback admin', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-admin-global');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);
    final auth = hub.context.auth;
    // Simulate 20 rotating addresses that each burned their 10 wrong-password
    // attempts (the expensive PBKDF2 checks are represented by their limiter
    // reservations) and tripped the 200/10min global backstop.
    for (var i = 0; i < 20; i++) {
      final address = '203.0.113.${i + 1}';
      for (var j = 0; j < auth.adminFailures.max; j++) {
        auth.adminFailures.hit(address);
        auth.globalAdminFailures.hit('*');
      }
    }
    expect(auth.globalAdminFailures.blocked('*'), isTrue);

    // A fresh external household caller still authenticates (delayed only).
    final fresh = await http.get(_u(hub, '/api/admin/status'), headers: {..._admin, 'x-forwarded-for': '198.51.100.50'});
    expect(fresh.statusCode, 200, reason: fresh.body);
    // Loopback admin (local scripts, owner recovery) is never blocked/delayed.
    final loopback = await http.get(_u(hub, '/api/admin/status'), headers: _admin);
    expect(loopback.statusCode, 200, reason: loopback.body);
    // The failing addresses themselves stay per-caller locked out.
    final locked = await http.get(_u(hub, '/api/admin/status'), headers: {..._admin, 'x-forwarded-for': '203.0.113.1'});
    expect(locked.statusCode, 429);
  });

  test('SEC-10: local owner can clear rate-limit buckets via the admin reset route', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-admin-reset');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);
    final auth = hub.context.auth;
    for (var i = 0; i < auth.adminFailures.max; i++) {
      auth.adminFailures.hit('203.0.113.77');
    }
    auth.unlockFailures.hit('unlock:some-device');
    expect((await http.get(_u(hub, '/api/admin/status'), headers: {..._admin, 'x-forwarded-for': '203.0.113.77'})).statusCode, 429);

    // Loopback admin auth bypasses the locked bucket; reset clears all of them.
    final reset = await http.post(_u(hub, '/api/admin/rate-limit/reset'), headers: _admin);
    expect(reset.statusCode, 200, reason: reset.body);
    expect(auth.adminFailures.blocked('203.0.113.77'), isFalse);
    expect(auth.unlockFailures.blocked('unlock:some-device'), isFalse);
    expect((await http.get(_u(hub, '/api/admin/status'), headers: {..._admin, 'x-forwarded-for': '203.0.113.77'})).statusCode, 200);
  });

  test('SEC-8/10: one caller cannot globally lock pairing or claims; per-caller limits stay', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-pair-dos');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);

    Future<http.Response> start(String caller) => _postJson(
          hub,
          '/api/pair/start',
          {'name': 'Phone', 'platform': 'test', 'role': 'personal'},
          headers: {'x-forwarded-for': caller},
        );

    // The attacker exhausts its own pairing-start allowance.
    for (var i = 0; i < hub.context.auth.pairStarts.max; i++) {
      expect((await start('203.0.113.30')).statusCode, 200, reason: 'start $i');
    }
    expect((await start('203.0.113.30')).statusCode, 429);
    // A legitimate caller from another address is not affected.
    expect((await start('203.0.113.31')).statusCode, 200);

    Future<http.Response> claim(String caller) => _postJson(
          hub,
          '/api/pair/claim',
          {'code': 'NOTACODE'},
          headers: {'x-forwarded-for': caller},
        );
    for (var i = 0; i < hub.context.auth.claimFailures.max; i++) {
      expect((await claim('203.0.113.32')).statusCode, 404, reason: 'claim $i');
    }
    expect((await claim('203.0.113.32')).statusCode, 429);
    expect((await claim('203.0.113.33')).statusCode, 404, reason: 'not globally locked');
  });

  test('SEC-8/10: a concurrent /api/pair/claim burst cannot bypass the per-caller limit', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-pair-burst');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);
    final max = hub.context.auth.claimFailures.max;
    final burst = await Future.wait([
      for (var i = 0; i < max + 5; i++)
        _postJson(hub, '/api/pair/claim', {'code': 'NOTACODE'}, headers: {'x-forwarded-for': '203.0.113.40'}),
    ]);
    final statuses = burst.map((r) => r.statusCode).toList();
    expect(statuses.where((s) => s == 404), hasLength(max));
    expect(statuses.where((s) => s == 429), hasLength(5));
    expect(hub.context.auth.claimFailures.blocked('203.0.113.40'), isTrue);
  });

  test('SEC-10: /api/pair/status is rate limited and oversized pairing/auth inputs are rejected before hashing', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-auth-limits');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);
    final auth = hub.context.auth;

    // Device tokens are 64 lowercase hex; invalid shapes/lengths are refused
    // before any hashing or DB lookup.
    for (final bad in <Object?>[null, '', 'abc', 'A' * 64, 'g' * 64, 'a' * 63, 'a' * 65, 'a' * 100000]) {
      expect(await auth.deviceForToken(bad as String?), isNull, reason: '$bad');
    }
    expect(() => hashToken('a' * 100000), throwsFormatException, reason: 'oversized token is not hashed');
    expect(hashToken('a' * 64), hasLength(64));

    Future<http.Response> status(String caller, Map<String, Object?> body) =>
        _postJson(hub, '/api/pair/status', body, headers: {'x-forwarded-for': caller});

    // Oversized fields and bodies never reach the hash/DB path.
    final oversizedBody = await status('203.0.113.60', {'pairingId': 'x' * 5000, 'secret': 'y' * 5000});
    expect(oversizedBody.statusCode, 413, reason: oversizedBody.body);
    final longFields = await status('203.0.113.60', {'pairingId': 'x' * 1000, 'secret': 'y' * 1000});
    expect(longFields.statusCode, 200, reason: longFields.body);
    expect((jsonDecode(longFields.body) as Map)['status'], 'unknown');

    // Normal polling works, then the per-caller limit blocks only that caller.
    expect((await status('203.0.113.61', {'pairingId': 'x', 'secret': 'y'})).statusCode, 200);
    for (var i = 0; i < auth.pairStatus.max; i++) {
      auth.pairStatus.hit('203.0.113.62');
    }
    expect((await status('203.0.113.62', {'pairingId': 'x', 'secret': 'y'})).statusCode, 429);
    expect((await status('203.0.113.63', {'pairingId': 'x', 'secret': 'y'})).statusCode, 200);
    expect(auth.globalPairStatus.max, greaterThan(auth.pairStatus.max));
    auth.resetRateLimits();
    expect(auth.pairStatus.blocked('203.0.113.62'), isFalse);
    expect(auth.globalPairStatus.blocked('*'), isFalse);

    // Oversized start/claim metadata is refused (400) and creates no pairing;
    // oversized JSON bodies stop at 413.
    final pairingsBefore = (await hub.db.select(hub.db.pairings).get()).length;
    for (final field in ['name', 'platform', 'model']) {
      final res = await _postJson(hub, '/api/pair/start', {field: 'x' * 1000}, headers: {'x-forwarded-for': '203.0.113.64'});
      expect(res.statusCode, 400, reason: '$field → ${res.body}');
    }
    final hugeStart = await _postJson(hub, '/api/pair/start', {'name': 'x' * 5000}, headers: {'x-forwarded-for': '203.0.113.65'});
    expect(hugeStart.statusCode, 413, reason: hugeStart.body);
    expect((await hub.db.select(hub.db.pairings).get()).length, pairingsBefore);
    final longClaim = await _postJson(hub, '/api/pair/claim', {'code': 'ABC234', 'name': 'x' * 1000}, headers: {'x-forwarded-for': '203.0.113.66'});
    expect(longClaim.statusCode, 400, reason: longClaim.body);
    final hugeClaim = await _postJson(hub, '/api/pair/claim', {'code': 'x' * 5000}, headers: {'x-forwarded-for': '203.0.113.66'});
    expect(hugeClaim.statusCode, 413, reason: hugeClaim.body);
  });

  test('SEC-10: approved /api/pair/claim requests refund their reserved attempts', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-pair-refund');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, trustedProxies: const ['127.0.0.1']);
    final max = hub.context.auth.claimFailures.max;
    for (var i = 0; i < max + 2; i++) {
      final code = await hub.context.auth.enroll(name: 'Enrolled $i');
      final res = await _postJson(hub, '/api/pair/claim', {'code': code}, headers: {'x-forwarded-for': '203.0.113.41'});
      expect(res.statusCode, 200, reason: 'claim $i: ${res.body}');
    }
    expect(hub.context.auth.claimFailures.blocked('203.0.113.41'), isFalse);
    expect(hub.context.auth.globalClaimFailures.blocked('*'), isFalse);
  });

  test('SEC-10: /api/auth/unlock rejects bad formats, reserves attempts, verifies off the event loop, and throttles', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-unlock-http');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir);
    await hub.context.kernel.upsert('profiles', 'p-mom', {
      'name': 'Mom',
      'role': ProfileRole.adult,
      'pin_hash': hashPin('2468', iterations: 1000),
    });
    final a = await _pair(hub, name: 'Kitchen A');
    final tokenA = a['token']! as String;
    Future<http.Response> unlock(String token, Object? pin) => _postJson(
          hub,
          '/api/auth/unlock',
          {'pin': pin},
          headers: {'authorization': 'Bearer $token'},
        );

    // Format rejection happens before PBKDF2 and never mints a proof.
    for (final bad in <Object?>[null, 1234, '', 'abc', '123', '1234567', '12a4']) {
      final res = await unlock(tokenA, bad);
      expect(res.statusCode, 400, reason: 'pin $bad → ${res.body}');
      expect((jsonDecode(res.body) as Map)['error'], 'bad_pin');
    }
    // Successes do not consume the remaining failure budget, and include
    // Hub-relative time fields for skewed device clocks.
    for (var i = 0; i < 12; i++) {
      final res = await unlock(tokenA, '2468');
      expect(res.statusCode, 200, reason: 'unlock $i: ${res.body}');
      final json = jsonDecode(res.body) as Map<String, Object?>;
      expect(json['profileId'], 'p-mom');
      expect(json['ttlMs'], AdultProof.ttl.inMilliseconds);
      final nowMs = json['nowMs']! as int;
      final untilMs = json['untilMs']! as int;
      expect(untilMs - nowMs, json['ttlMs']);
      expect(nowMs, closeTo(DateTime.now().millisecondsSinceEpoch, 10000), reason: 'nowMs is the Hub clock');
    }

    // Wrong PINs still throttle per device; another device is unaffected.
    final b = await _pair(hub, name: 'Kitchen B');
    final tokenB = b['token']! as String;
    for (var i = 0; i < hub.context.auth.unlockFailures.max; i++) {
      expect((await unlock(tokenB, '0000')).statusCode, 403, reason: 'wrong $i');
    }
    expect((await unlock(tokenB, '0000')).statusCode, 429);
    expect((await unlock(tokenB, '2468')).statusCode, 429, reason: 'locked device still blocked');
    final c = await _pair(hub, name: 'Kitchen C');
    final tokenC = c['token']! as String;
    expect((await unlock(tokenC, '2468')).statusCode, 200, reason: 'global backstop not tripped by one device');

    // A concurrent wrong-PIN burst cannot all slip past blocked() and run PBKDF2.
    final d = await _pair(hub, name: 'Kitchen D');
    final tokenD = d['token']! as String;
    final burst = await Future.wait([for (var i = 0; i < 12; i++) unlock(tokenD, '0000')]);
    final statuses = burst.map((r) => r.statusCode).toList();
    expect(statuses.where((s) => s == 403), hasLength(hub.context.auth.unlockFailures.max));
    expect(statuses.where((s) => s == 429), hasLength(2));

    // PBKDF2 runs in an isolate/gate off the event loop: a timer keeps ticking
    // while a slow verification is in progress.
    await hub.context.kernel.upsert('profiles', 'p-slow', {
      'name': 'Slow',
      'role': ProfileRole.adult,
      'pin_hash': hashPin('9876', iterations: 30000),
    });
    final e = await _pair(hub, name: 'Kitchen E');
    final tokenE = e['token']! as String;
    var ticks = 0;
    final timer = Timer.periodic(const Duration(milliseconds: 1), (_) => ticks++);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    ticks = 0;
    final slow = await unlock(tokenE, '0000');
    timer.cancel();
    expect(slow.statusCode, 403, reason: slow.body);
    expect(ticks, greaterThan(2), reason: 'the Hub event loop stayed responsive during PBKDF2');
  });

  test('OPS-12: health is public-safe, caches disk-free, treats a missing web dir as API-only, and reports low disk / broken web', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-health');
    addTearDown(() => dir.delete(recursive: true));
    final hub = await _start(dir, webDir: p.join(dir.path, 'missing-web'));
    // A configured-but-missing web directory is API-only (the Dockerfile sets
    // DEARTH_WEB_DIR=/app/web even when no web build was copied): healthy.
    var res = await http.get(_u(hub, '/api/health'));
    expect(res.statusCode, 200, reason: res.body);
    var body = jsonDecode(res.body) as Map<String, Object?>;
    expect(body['ok'], isTrue);
    expect((body['checks']! as Map)['web'], isTrue);
    expect(body.containsKey('publicUrl'), isFalse, reason: 'minimal public-safe response');
    expect(body.containsKey('fake'), isFalse);
    expect((body['checks']! as Map).containsKey('jobs'), isFalse);

    // A web directory that exists but has no index.html is unhealthy (503).
    final brokenDir = await Directory.systemTemp.createTemp('dearth-health-broken');
    addTearDown(() => brokenDir.delete(recursive: true));
    final emptyWeb = Directory(p.join(brokenDir.path, 'empty-web'))..createSync();
    final brokenHub = await _start(brokenDir, webDir: emptyWeb.path);
    debugDiskFreeMbProbe = (path) async => 5000;
    try {
      final broken = await http.get(_u(brokenHub, '/api/health'));
      expect(broken.statusCode, 503);
      final brokenBody = jsonDecode(broken.body) as Map<String, Object?>;
      expect(brokenBody['ok'], isFalse);
      expect((brokenBody['checks']! as Map)['web'], isFalse);
    } finally {
      debugDiskFreeMbProbe = null;
    }

    // Low disk returns 503 with diskFreeMb as an integer, cached across calls.
    var calls = 0;
    final lowDir = await Directory.systemTemp.createTemp('dearth-health-low');
    addTearDown(() => lowDir.delete(recursive: true));
    final lowHub = await _start(lowDir);
    debugDiskFreeMbProbe = (path) async {
      calls++;
      return 10;
    };
    try {
      res = await http.get(_u(lowHub, '/api/health'));
      expect(res.statusCode, 503);
      body = jsonDecode(res.body) as Map<String, Object?>;
      expect((body['checks']! as Map)['diskFreeMb'], 10);
      expect((body['checks']! as Map)['diskFreeMb'], isA<int>());
      await http.get(_u(lowHub, '/api/health'));
      expect(calls, 1, reason: 'disk probe cached for ~30s, not spawned per request');
    } finally {
      debugDiskFreeMbProbe = null;
    }

    final dir2 = await Directory.systemTemp.createTemp('dearth-health-ok');
    addTearDown(() => dir2.delete(recursive: true));
    final okHub = await _start(dir2);
    debugDiskFreeMbProbe = (path) async => 5000;
    try {
      final okRes = await http.get(_u(okHub, '/api/health'));
      expect(okRes.statusCode, 200, reason: okRes.body);
      final okBody = jsonDecode(okRes.body) as Map<String, Object?>;
      expect(okBody['ok'], isTrue);
      expect(okBody['schema'], kSchemaMajor);
      expect((okBody['checks']! as Map)['diskFreeMb'], 5000);
    } finally {
      debugDiskFreeMbProbe = null;
    }
  });
}
