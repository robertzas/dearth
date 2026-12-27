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
  test('forwarded headers are ignored unless the peer is a trusted proxy', () async {
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const []), isNull, reason: 'loopback, no trusted proxy');
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const ['127.0.0.1']), '203.0.113.9');
    expect(await _keyFor({'x-forwarded-for': '203.0.113.9'}, const ['10.0.0.0/8']), isNull, reason: 'peer is not in the trusted range');
    expect(await _keyFor({'forwarded': 'for=198.51.100.7;proto=https'}, const ['127.0.0.1']), '198.51.100.7');
  });
}
