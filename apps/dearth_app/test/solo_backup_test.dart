import 'dart:convert';
import 'dart:io';

import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('OPS-9: a Solo backup exports rows and pictures to a file, and restores them into a fresh Hub', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-backup');
    addTearDown(() => dir.delete(recursive: true));
    final sha = 'a' * 64;
    final bytes = utf8.encode('fake png bytes');
    final export = <String, Object?>{
      'schema': 7,
      'tables': {
        'households': [
          {'id': 'household', 'name': 'The Test Family'},
        ],
        'notes': [
          {'id': 'n1', 'body': 'hello'},
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'image/png', 'origin': 'photos', 'bytes': bytes.length},
      ],
    };
    final uploaded = <String, List<int>>{};
    Map<String, Object?>? imported;
    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path == '/api/admin/export') {
        return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
        return http.Response.bytes(bytes, 200);
      }
      if (req.method == 'PUT' && req.url.path == '/api/admin/blobs/$sha') {
        uploaded[sha] = req.bodyBytes;
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/import') {
        imported = jsonDecode(req.body) as Map<String, Object?>;
        return http.Response('{"ok":true,"ops":2}', 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);
    final file = await exportSoloBackup(api, now: DateTime.utc(2026, 12, 27, 12, 34, 56), directory: dir);
    expect(file.existsSync(), isTrue);
    expect(file.path, endsWith('dearth-solo-backup-2026-12-27T12-34-56.jsonl'));
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(2));
    expect((jsonDecode(lines.first) as Map)['format'], kSoloBackupFormat);
    expect(File('${file.path}.part').existsSync(), isFalse);

    final result = await importSoloBackup(api, file);
    expect(result.ops, 2);
    expect(result.blobs, 1);
    expect(uploaded[sha], bytes);
    expect(imported, isNotNull);
    expect((imported!['tables'] as Map).keys, containsAll(['households', 'notes']));

    final backups = await listSoloBackups(directory: dir);
    expect(backups.map((f) => f.path), [file.path]);

    final bad = File('${dir.path}/bad.jsonl')..writeAsStringSync('{"format":"not-a-backup"}\n');
    await expectLater(importSoloBackup(api, bad), throwsFormatException);
  });
}
