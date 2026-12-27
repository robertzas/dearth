import 'dart:convert';
import 'dart:typed_data';

import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('SEC-1: unlockGrownUp parses profileId/proof/untilMs and rejects incomplete responses', () async {
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.url.path == '/api/auth/unlock') {
          final pin = (jsonDecode(req.body) as Map<String, Object?>)['pin'];
          if (pin == '2468') {
            return http.Response(jsonEncode({'profileId': 'p-mom', 'proof': 'proof-1', 'untilMs': 123456}), 200, headers: {'content-type': 'application/json'});
          }
          return http.Response(jsonEncode({'profileId': 'p-mom', 'proof': 'proof-1'}), 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(api.close);
    final r = await api.unlockGrownUp('2468');
    expect((r.profileId, r.proof, r.untilMs), ('p-mom', 'proof-1', 123456));
    await expectLater(api.unlockGrownUp('0000'), throwsA(isA<HubApiException>().having((e) => e.code, 'code', 'bad_response')));
  });

  test('SEC-5: putBlob never forwards text/html or SVG as the stored content type', () async {
    final types = <String, String>{};
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        types[req.url.pathSegments.last] = req.headers['content-type'] ?? '';
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);
    final bytes = Uint8List.fromList([1, 2, 3]);
    final sha = 'a' * 64;
    await api.putBlob(sha, bytes, mime: 'text/html');
    expect(types[sha], 'application/octet-stream');
    await api.putBlob(sha, bytes, mime: 'image/svg+xml');
    expect(types[sha], 'application/octet-stream');
    await api.putBlob(sha, bytes, mime: 'IMAGE/PNG; charset=x');
    expect(types[sha], 'image/png');
    expect(safeBlobMime('image/svg+xml'), 'application/octet-stream');
  });

  test('OPS-9: importHousehold marks restore requests and keeps move as the default', () async {
    final bodies = <Map<String, Object?>>[];
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, Object?>);
        return http.Response('{"ok":true,"ops":3}', 200, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);
    final export = {'schema': 1, 'tables': {'notes': <Object?>[]}};
    expect(await api.importHousehold(export), 3);
    expect(bodies.last.containsKey('restore'), isFalse);
    expect(await api.importHousehold(export, restore: true), 3);
    expect(bodies.last['restore'], isTrue);
  });

  test('blobStream streams bytes and reports a missing picture', () async {
    final bytes = utf8.encode('image bytes');
    final api = HubApi(
      Uri.parse('http://hub.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.url.path.endsWith('/${'a' * 64}')) {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('{"error":"not_found"}', 404, headers: {'content-type': 'application/json'});
      }),
    );
    addTearDown(api.close);
    final got = <int>[];
    await for (final chunk in await api.blobStream('a' * 64)) {
      got.addAll(chunk);
    }
    expect(got, bytes);
    await expectLater(api.blobStream('b' * 64), throwsA(isA<HubApiException>().having((e) => e.status, 'status', 404)));
  });
}
