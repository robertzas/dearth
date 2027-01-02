import 'dart:io';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/src/jobs/basic_jobs.dart';
import 'package:dearth_hub/src/rate_limit.dart';
import 'package:dearth_hub/src/storage.dart';
import 'package:drift/drift.dart' show Value;
import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// The unauthenticated edges (from the 2026-10-11 review, fixed).
void main() {
  _proxyTests();
  test('a caller is limited within the window and free again after it', () {
    var now = 0;
    final limit = RateLimiter(3, const Duration(minutes: 10), now: () => now);
    for (var i = 0; i < 3; i++) {
      expect(limit.blocked('10.0.0.9'), isFalse);
      limit.hit('10.0.0.9');
    }
    expect(limit.blocked('10.0.0.9'), isTrue);
    expect(limit.blocked('10.0.0.7'), isFalse, reason: 'per caller');
    expect(limit.blocked(null), isFalse, reason: 'this machine is never limited');
    now += const Duration(minutes: 10).inMilliseconds + 1;
    expect(limit.blocked('10.0.0.9'), isFalse);
  });

  test('SEC-10: reservation refunds remove only their own attempt, even after concurrent reservations', () {
    var now = 0;
    final limit = RateLimiter(2, const Duration(minutes: 10), now: () => now);
    final success = limit.reserve('same-key');
    now = 100;
    limit.reserve('same-key');
    success.refund();
    expect(limit.count('same-key'), 1, reason: 'the failure reservation remains');
    // At window + 50ms the success (t=0) would have expired, but the failure
    // at t=100 is still inside the window: proves the failure was kept.
    now = const Duration(minutes: 10).inMilliseconds + 50;
    expect(limit.count('same-key'), 1);
    limit.hit('same-key');
    expect(limit.blocked('same-key'), isTrue);
  });

  test('SEC-8/10: global backstop exposes a bounded delay and a local owner reset', () {
    const now = 0;
    final limit = RateLimiter(3, const Duration(minutes: 10), now: () => now);
    for (var i = 0; i < 3; i++) {
      expect(limit.blocked('*'), isFalse);
      limit.hit('*');
    }
    expect(limit.blocked('*'), isTrue);
    expect(limit.backoffDelay('*'), const Duration(milliseconds: 50));
    expect(limit.backoffDelay(null), Duration.zero, reason: 'local callers are never delayed');
    limit.reset();
    expect(limit.blocked('*'), isFalse);
    expect(limit.count('*'), 0);
  });

  test('maintenance deletes pairing codes a day past their expiry', () async {
    final db = openHubDatabase(path: '', inMemory: true);
    addTearDown(db.close);
    const day = 86400000;
    const now = 100 * day;
    for (final (id, expires) in [('old', now - 2 * day), ('recent', now - day ~/ 2), ('live', now + 600000)]) {
      await db.into(db.pairings).insert(PairingsCompanion.insert(id: id, code: id.toUpperCase(), status: const Value('pending'), requestedMs: expires - 900000, expiresMs: expires));
    }
    expect(await expirePairings(db, nowMs: now), 1);
    expect((await db.select(db.pairings).get()).map((p) => p.id).toSet(), {'recent', 'live'});
  });
}

// Appended in the hardening batch: trusted-proxy caller identity.

Future<String?> _keyFor(Map<String, String> headers, List<String> trusted) async {
  final server = await shelf_io.serve(
    (Request r) async => Response.ok(requestCallerKey(r, trustedProxies: trusted).toString()),
    InternetAddress.loopbackIPv4,
    0,
  );
  addTearDown(server.close);
  final res = await http.get(Uri.parse('http://127.0.0.1:${server.port}/'), headers: headers);
  return res.body == 'null' ? null : res.body;
}

void _proxyTests() {
  test('direct loopback is exempt, but forwarded headers without trusted proxies are not', () async {
    expect(await _keyFor(const {}, const []), isNull, reason: 'direct local script');
    final one = await _keyFor({'x-forwarded-for': '203.0.113.9'}, const []);
    final two = await _keyFor({'x-forwarded-for': '198.51.100.4'}, const []);
    expect(one, isNotNull, reason: 'a loopback proxy cannot inherit the unlimited local bucket');
    expect(one, isNot('203.0.113.9'), reason: 'the spoofable header is not the key');
    expect(one, two, reason: 'all untrusted loopback-proxied callers share one conservative bucket');
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const ['10.0.0.0/8']), isNotNull);
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const ['10.0.0.0/8']), isNot('203.0.113.9'), reason: 'peer is not in the trusted range');
  });

  test('trusted-proxy identity ignores spoofed leftmost entries and walks multi-hop chains', () async {
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const ['127.0.0.1']), '203.0.113.9');
    // The client can prepend anything; the proxy appends the real address.
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9, 198.51.100.1'}, const ['127.0.0.1']), '198.51.100.1');
    expect(
      await _keyFor({'x-forwarded-for': '203.0.113.9, 198.51.100.7, 10.0.0.2'}, const ['127.0.0.1', '10.0.0.0/8']),
      '198.51.100.7',
      reason: 'skip trusted internal hops right-to-left',
    );
    expect(await _keyFor({'forwarded': 'for=198.51.100.7;proto=https'}, const ['127.0.0.1']), '198.51.100.7');
  });

  test('forwarded hops trim ports and brackets and bound header length', () async {
    expect(await _keyFor({'x-forwarded-for': '203.0.113.5:4711, 198.51.100.8:443'}, const ['127.0.0.1']), '198.51.100.8');
    expect(await _keyFor({'x-forwarded-for': '[2001:db8::1]:443'}, const ['127.0.0.1']), InternetAddress.tryParse('2001:db8::1')!.address);
    expect(await _keyFor({'x-forwarded-for': '2001:db8::2'}, const ['127.0.0.1']), InternetAddress.tryParse('2001:db8::2')!.address);
    expect(
      await _keyFor({'forwarded': 'for=203.0.113.9, for="198.51.100.10:8080";proto=https'}, const ['127.0.0.1']),
      '198.51.100.10',
    );
    expect(
      await _keyFor({'forwarded': 'for="[2001:db8::3]:8080";proto=https'}, const ['127.0.0.1']),
      InternetAddress.tryParse('2001:db8::3')!.address,
    );
    final long = '${'203.0.113.9, ' * 400}198.51.100.1';
    final key = await _keyFor({'x-forwarded-for': long}, const ['127.0.0.1']);
    expect(key, isNotNull);
    expect(key, isNot('198.51.100.1'), reason: 'oversized headers are rejected, not parsed');
    expect(key, isNot('203.0.113.9'));
  });
}
