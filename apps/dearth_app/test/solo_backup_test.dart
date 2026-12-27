import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test('OPS-9: a Solo backup exports rows and pictures to a file, strips PIN hashes and restores them into a fresh Hub', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-backup');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = utf8.encode('fake png bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    final export = <String, Object?>{
      'schema': 7,
      'tables': {
        'households': [
          {'id': 'household', 'name': 'The Test Family'},
        ],
        'notes': [
          {'id': 'n1', 'body': 'hello'},
        ],
        'profiles': [
          {
            'id': 'p-mom',
            'name': 'Mom',
            'role': 'adult',
            'pin_hash': r'pbkdf2$1$secret-salt$secret-hash',
            'sync_clock': jsonEncode({'pin_hash': '0000000000000001-0000-hub', 'name': '0000000000000001-0000-hub'}),
            'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1}),
          },
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'image/png', 'origin': 'photos', 'bytes': bytes.length},
      ],
    };
    final uploaded = <String, List<int>>{};
    final uploadedMimes = <String, String>{};
    final onHub = <String>{};
    final imported = <Map<String, Object?>>[];
    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path == '/api/admin/export') {
        return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
        return http.Response.bytes(bytes, 200);
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
        final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
        return http.Response(jsonEncode({'missing': [for (final s in shas) if (!onHub.contains(s)) s]}), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'PUT' && req.url.path == '/api/admin/blobs/$sha') {
        uploaded[sha] = req.bodyBytes;
        uploadedMimes[sha] = req.headers['content-type'] ?? '';
        onHub.add(sha);
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/import') {
        imported.add(jsonDecode(req.body) as Map<String, Object?>);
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
    final header = jsonDecode(lines.first) as Map<String, Object?>;
    expect(header['format'], kSoloBackupFormat);
    final exportedProfiles = ((header['export']! as Map<String, Object?>)['tables']! as Map<String, Object?>)['profiles']! as List;
    final mom = (exportedProfiles.single as Map).cast<String, Object?>();
    expect(mom.containsKey('pin_hash'), isFalse);
    expect('${mom['sync_clock']}', isNot(contains('pin_hash')));
    expect(file.readAsStringSync(), isNot(contains('pin_hash')));
    expect(file.readAsStringSync(), isNot(contains('secret-hash')));
    if (!Platform.isWindows) {
      expect(file.statSync().mode & 0x1FF, 0x180, reason: 'backup file is 0600 on POSIX');
    }
    expect(File('${file.path}.part').existsSync(), isFalse);

    final result = await importSoloBackup(api, file);
    expect(result.ops, 2);
    expect(result.blobs, 1);
    expect(uploaded[sha], bytes);
    expect(uploadedMimes[sha], 'image/png');
    expect(imported, hasLength(1));
    expect((imported.single['tables']! as Map).keys, containsAll(['households', 'notes', 'profiles']));
    expect(imported.single['restore'], isTrue, reason: 'Solo restore uses restore semantics, not move');

    final backups = await listSoloBackups(directory: dir);
    expect(backups.map((f) => f.path), [file.path]);

    final bad = File('${dir.path}/bad.jsonl')..writeAsStringSync('{"format":"not-a-backup"}\n');
    await expectLater(importSoloBackup(api, bad), throwsFormatException);
  });

  test('OPS-9/SEC-5: restore sanitizes MIME from a backup and refuses missing, damaged or oversized pictures before upload/import', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-backup-bad');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = utf8.encode('picture bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    final otherSha = 'b' * 64;
    final puts = <String, String>{};
    final imports = <Map<String, Object?>>[];
    final onHub = <String>{};
    var missingCalls = 0;
    final client = MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
        missingCalls++;
        final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
        return http.Response(jsonEncode({'missing': [for (final s in shas) if (!onHub.contains(s)) s]}), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'PUT') {
        final shaPath = req.url.pathSegments.last;
        puts[shaPath] = req.headers['content-type'] ?? '';
        onHub.add(shaPath);
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/import') {
        imports.add(jsonDecode(req.body) as Map<String, Object?>);
        return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);

    String header(Map<String, Object?> tables) => jsonEncode({'format': kSoloBackupFormat, 'version': kSoloBackupVersion, 'export': {'schema': 1, 'tables': tables}});
    String blobLine(String sha, List<int> data, {String mime = 'image/png'}) => jsonEncode({'sha': sha, 'mime': mime, 'origin': null, 'data': base64Encode(data)});

    // Malicious MIME is normalized to octet-stream, never stored as HTML/SVG.
    final html = File('${dir.path}/mime.jsonl')
      ..writeAsStringSync('${header({
            'profiles': [
              {'id': 'p1', 'name': 'P', 'avatar_blob': jsonEncode({'sha': sha})},
            ],
          })}\n${blobLine(sha, bytes, mime: 'image/svg+xml')}\n');
    await importSoloBackup(api, html);
    expect(puts[sha], 'application/octet-stream');
    expect(imports, hasLength(1));

    // Missing referenced blob (not in file and not on the Hub): refused before any upload/import.
    final missingFile = File('${dir.path}/missing.jsonl')
      ..writeAsStringSync('${header({
            'profiles': [
              {'id': 'p2', 'name': 'Q', 'avatar_blob': jsonEncode({'sha': otherSha})},
            ],
          })}\n');
    final putsBefore = puts.length;
    final importsBefore = imports.length;
    await expectLater(importSoloBackup(api, missingFile), throwsFormatException);
    expect(puts.length, putsBefore);
    expect(imports.length, importsBefore);

    // Damaged bytes (sha mismatch) are refused before upload/import.
    final damaged = File('${dir.path}/damaged.jsonl')..writeAsStringSync('${header(const {})}\n${blobLine(otherSha, bytes)}\n');
    await expectLater(importSoloBackup(api, damaged), throwsFormatException);
    expect(puts.length, putsBefore);
    expect(imports.length, importsBefore);

    // Oversized picture/line cap is enforced before decoding/uploading.
    final bigBytes = List<int>.filled(20, 7);
    final bigSha = crypto.sha256.convert(bigBytes).toString();
    final big = File('${dir.path}/big.jsonl')..writeAsStringSync('${header(const {})}\n${blobLine(bigSha, bigBytes)}\n');
    final callsBefore = missingCalls;
    await expectLater(importSoloBackup(api, big, maxBlobBytes: 8), throwsFormatException);
    expect(missingCalls, callsBefore, reason: 'rejected during the scan before any Hub call');
  });
}
