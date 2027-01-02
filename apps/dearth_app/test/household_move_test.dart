import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_app/core/solo/household_move.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Moving a household between Hubs (SPEC §7.2, OPS-2): pictures are checked,
/// MIME is sanitized and a missing picture stops before rows are imported.
void main() {
  test('moveHousehold sanitizes blob MIME, verifies sha and imports in move mode', () async {
    final bytes = utf8.encode('photo');
    final sha = crypto.sha256.convert(bytes).toString();
    final export = <String, Object?>{
      'schema': 1,
      'tables': {
        'notes': [
          {'id': 'n1', 'body': 'hello'},
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'text/html', 'origin': 'upload', 'bytes': bytes.length},
      ],
    };
    final onTarget = <String>{};
    String? putMime;
    Map<String, Object?>? imported;
    final target = HubApi(
      Uri.parse('http://target.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
          return http.Response(jsonEncode({'missing': [for (final s in shas) if (!onTarget.contains(s)) s]}), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'PUT' && req.url.path.startsWith('/api/admin/blobs/')) {
          putMime = req.headers['content-type'];
          onTarget.add(req.url.pathSegments.last);
          return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imported = jsonDecode(req.body) as Map<String, Object?>;
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(target.close);
    final source = HubApi(
      Uri.parse('http://source.test'),
      token: 's',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/export') {
          return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(source.close);

    await moveHousehold(source, target);
    expect(putMime, 'application/octet-stream');
    expect(imported, isNotNull);
    expect(imported!.containsKey('restore'), isFalse, reason: 'moves take over; only Solo restore keeps clocks');
  });

  test('moveHousehold preserves audio MIME for voice clips', () async {
    final bytes = utf8.encode('voice clip');
    final sha = crypto.sha256.convert(bytes).toString();
    final export = <String, Object?>{
      'schema': 1,
      'tables': {
        'chores': [
          {'id': 'c1', 'voice_blob': sha},
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'audio/mp4', 'origin': 'chores.voice_blob', 'bytes': bytes.length},
      ],
    };
    final onTarget = <String>{};
    String? putMime;
    final target = HubApi(
      Uri.parse('http://target.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
          return http.Response(jsonEncode({'missing': [for (final s in shas) if (!onTarget.contains(s)) s]}), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'PUT' && req.url.path.startsWith('/api/admin/blobs/')) {
          putMime = req.headers['content-type'];
          onTarget.add(req.url.pathSegments.last);
          return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(target.close);
    final source = HubApi(
      Uri.parse('http://source.test'),
      token: 's',
      client: MockClient((req) async {
        if (req.method == 'GET' && req.url.path == '/api/admin/export') {
          return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
          return http.Response.bytes(bytes, 200);
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(source.close);

    await moveHousehold(source, target);
    expect(putMime, 'audio/mp4');
  });

  test('moveHousehold refuses a damaged or missing picture before uploading or importing', () async {
    final sha = 'a' * 64;
    final export = <String, Object?>{
      'schema': 1,
      'tables': const <String, Object?>{},
      'blobs': [
        {'sha': sha, 'mime': 'image/png', 'origin': null, 'bytes': 3},
      ],
    };
    var puts = 0;
    var imports = 0;
    final target = HubApi(
      Uri.parse('http://target.test'),
      token: 't',
      client: MockClient((req) async {
        if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
          return http.Response(jsonEncode({'missing': [sha]}), 200, headers: {'content-type': 'application/json'});
        }
        if (req.method == 'PUT') {
          puts++;
          return http.Response('{"ok":true}', 200);
        }
        if (req.method == 'POST' && req.url.path == '/api/admin/import') {
          imports++;
          return http.Response('{"ok":true,"ops":0}', 200);
        }
        return http.Response('{}', 404);
      }),
    );
    addTearDown(target.close);
    HubApi source({required bool present, required List<int> bytes}) => HubApi(
          Uri.parse('http://source.test'),
          token: 's',
          client: MockClient((req) async {
            if (req.method == 'GET' && req.url.path == '/api/admin/export') {
              return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
            }
            if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
              return present ? http.Response.bytes(bytes, 200) : http.Response('{"error":"not_found"}', 404, headers: {'content-type': 'application/json'});
            }
            return http.Response('{}', 404);
          }),
        );

    final missing = source(present: false, bytes: const []);
    addTearDown(missing.close);
    await expectLater(moveHousehold(missing, target), throwsA(isA<StateError>()));
    expect((puts, imports), (0, 0));

    final damaged = source(present: true, bytes: const [1, 2, 3]);
    addTearDown(damaged.close);
    await expectLater(moveHousehold(damaged, target), throwsA(isA<FormatException>()));
    expect((puts, imports), (0, 0));
  });
}
