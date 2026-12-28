import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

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
    final leftovers = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.part') || f.path.endsWith('.lock')).toList();
    expect(leftovers, isEmpty, reason: 'the temporary .part and name lock are gone after the rename');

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

    // Oversized header line is refused before any Hub call.
    final bigHeader = File('${dir.path}/header-big.jsonl')
      ..writeAsStringSync(
        '{"format":"$kSoloBackupFormat","version":$kSoloBackupVersion,"export":{"schema":1,"tables":{},"pad":"${'x' * 200}"}}\n',
      );
    await expectLater(importSoloBackup(api, bigHeader, maxHeaderBytes: 64), throwsFormatException);
    expect(missingCalls, callsBefore, reason: 'rejected during the scan before any Hub call');

    // Oversized blob line is refused before any Hub call.
    final bigLine = File('${dir.path}/line-big.jsonl')
      ..writeAsStringSync('${header(const {})}\n${jsonEncode({'sha': otherSha, 'mime': 'image/png', 'origin': null, 'data': 'A' * 5000})}\n');
    await expectLater(importSoloBackup(api, bigLine, maxBlobBytes: 8), throwsFormatException);
    expect(missingCalls, callsBefore, reason: 'rejected during the scan before any Hub call');
  });

  test('OPS-9: rapid exports in the same second get distinct .part and final names and never overwrite each other', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-collision');
    addTearDown(() => dir.delete(recursive: true));
    final gate = Completer<void>();
    final export = <String, Object?>{
      'schema': 7,
      'tables': {
        'households': [
          {'id': 'household', 'name': 'The Test Family'},
        ],
      },
      'blobs': <Object?>[],
    };
    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path == '/api/admin/export') {
        await gate.future;
        return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);
    addTearDown(api.close);
    final now = DateTime.utc(2026, 12, 27, 12, 34, 56);

    final first = exportSoloBackup(api, now: now, directory: dir);
    final second = exportSoloBackup(api, now: now, directory: dir);
    List<File> parts() => dir.listSync().whereType<File>().where((f) => f.path.endsWith('.part')).toList();
    for (var i = 0; i < 200 && parts().length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    final activeParts = parts();
    expect(activeParts, hasLength(2), reason: 'each export has its own temporary file');
    expect({for (final f in activeParts) f.path}, hasLength(2));
    if (!Platform.isWindows) {
      for (final part in activeParts) {
        expect(part.statSync().mode & 0x1FF, 0x180, reason: 'every .part is 0600');
      }
    }

    gate.complete();
    final files = await Future.wait([first, second]);
    expect({for (final f in files) f.path}, hasLength(2), reason: 'same-second exports never collide');
    expect({for (final f in files) p.basename(f.path)}, {
      'dearth-solo-backup-2026-12-27T12-34-56.jsonl',
      'dearth-solo-backup-2026-12-27T12-34-56-2.jsonl',
    });
    for (final f in files) {
      expect(f.existsSync(), isTrue);
      final h = jsonDecode(f.readAsLinesSync().first) as Map<String, Object?>;
      expect(h['format'], kSoloBackupFormat);
    }
    expect(dir.listSync().whereType<File>().where((f) => f.path.endsWith('.part') || f.path.endsWith('.lock')), isEmpty);
    expect((await listSoloBackups(directory: dir)).map((f) => f.path).toSet(), {for (final f in files) f.path});
  });

  test('OPS-9/SEC-5: .part is empty and 0600 before family data is written, the folder is 0700 and the final file is 0600', () async {
    final root = await Directory.systemTemp.createTemp('dearth-solo-perm');
    addTearDown(() => root.delete(recursive: true));
    final dir = Directory(p.join(root.path, 'Dearth Backups'))..createSync(recursive: true);
    if (!Platform.isWindows) {
      final chmod = Process.runSync('chmod', ['755', dir.path]);
      expect(chmod.exitCode, 0);
      expect(dir.statSync().mode & 0x1FF, isNot(0x1C0), reason: 'starts permissive so the export proves it tightens a supplied folder');
    }
    final bytes = utf8.encode('photo bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    final export = <String, Object?>{
      'schema': 7,
      'tables': {
        'households': [
          {'id': 'household', 'name': 'The Test Family'},
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'image/png', 'origin': 'photos', 'bytes': bytes.length},
      ],
    };
    final exportGate = Completer<void>();
    final blobGate = Completer<void>();
    var blobStarted = false;
    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path == '/api/admin/export') {
        await exportGate.future;
        return http.Response(jsonEncode(export), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'GET' && req.url.path == '/api/blobs/$sha') {
        blobStarted = true;
        await blobGate.future;
        return http.Response.bytes(bytes, 200);
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);
    addTearDown(api.close);

    final future = exportSoloBackup(api, now: DateTime.utc(2026, 12, 27, 12, 34, 56), directory: dir);
    File? part;
    for (var i = 0; i < 200 && part == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      if (dir.existsSync()) {
        final found = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.part')).toList();
        if (found.isNotEmpty) part = found.single;
      }
    }
    expect(part, isNotNull);
    expect(part!.lengthSync(), 0, reason: 'empty .part exists before any family data is written');
    if (!Platform.isWindows) {
      expect(part.statSync().mode & 0x1FF, 0x180, reason: '0600 before the first write');
      expect(dir.statSync().mode & 0x1FF, 0x1C0, reason: 'the supplied backup folder is tightened to 0700 before the part appears');
    }

    exportGate.complete();
    for (var i = 0; i < 200 && !blobStarted; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(blobStarted, isTrue);
    expect(part.lengthSync(), greaterThan(0), reason: 'the header was flushed while the picture streams');
    if (!Platform.isWindows) {
      expect(part.statSync().mode & 0x1FF, 0x180, reason: 'still 0600 mid-write');
    }

    blobGate.complete();
    final out = await future;
    if (!Platform.isWindows) {
      expect(out.statSync().mode & 0x1FF, 0x180, reason: 'final backup file is 0600');
    }
    expect(out.path, endsWith('dearth-solo-backup-2026-12-27T12-34-56.jsonl'));
    expect(dir.listSync().whereType<File>().where((f) => f.path.endsWith('.part') || f.path.endsWith('.lock')), isEmpty);
  });

  test('OPS-9: audio MIME survives Solo backup export and restore', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-audio');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = utf8.encode('voice clip bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    final export = <String, Object?>{
      'schema': 7,
      'tables': {
        'chores': [
          {'id': 'c1', 'title': 'Brush teeth', 'voice_blob': sha},
        ],
      },
      'blobs': [
        {'sha': sha, 'mime': 'audio/mp4', 'origin': 'chores.voice_blob', 'bytes': bytes.length},
      ],
    };
    final uploaded = <String, String>{};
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
        uploaded[sha] = req.headers['content-type'] ?? '';
        onHub.add(sha);
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/import') {
        imported.add(jsonDecode(req.body) as Map<String, Object?>);
        return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);
    addTearDown(api.close);

    final file = await exportSoloBackup(api, now: DateTime.utc(2026, 12, 27, 12, 34, 56), directory: dir);
    final lines = file.readAsLinesSync();
    expect(lines, hasLength(2));
    final blobLine = jsonDecode(lines[1]) as Map<String, Object?>;
    expect(blobLine['mime'], 'audio/mp4', reason: 'the backup keeps the Hub’s safe audio MIME');

    await importSoloBackup(api, file);
    expect(uploaded[sha], 'audio/mp4', reason: 'restore re-uploads audio with its playable MIME');
    expect(imported, hasLength(1));
  });

  test('OPS-9: onBeforeImport runs after local validation/blob preflight and immediately before import; throwing aborts the import', () async {
    final dir = await Directory.systemTemp.createTemp('dearth-solo-hook');
    addTearDown(() => dir.delete(recursive: true));
    final bytes = utf8.encode('picture bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    final calls = <String>[];
    final onHub = <String>{};
    final client = MockClient((req) async {
      if (req.method == 'POST' && req.url.path == '/api/admin/blobs/missing') {
        calls.add('missing');
        final shas = [for (final s in (jsonDecode(req.body) as Map<String, Object?>)['shas']! as List) '$s'];
        return http.Response(jsonEncode({'missing': [for (final s in shas) if (!onHub.contains(s)) s]}), 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'PUT' && req.url.path == '/api/admin/blobs/$sha') {
        calls.add('put');
        onHub.add(sha);
        return http.Response('{"ok":true}', 200, headers: {'content-type': 'application/json'});
      }
      if (req.method == 'POST' && req.url.path == '/api/admin/import') {
        calls.add('import');
        return http.Response('{"ok":true,"ops":1}', 200, headers: {'content-type': 'application/json'});
      }
      return http.Response('{}', 404);
    });
    final api = HubApi(Uri.parse('http://solo.test'), token: 't', client: client);
    addTearDown(api.close);
    final file = File('${dir.path}/backup.jsonl')
      ..writeAsStringSync(
        '${jsonEncode({
              'format': kSoloBackupFormat,
              'version': kSoloBackupVersion,
              'export': {
                'schema': 7,
                'tables': {
                  'profiles': [
                    {'id': 'p-mom', 'name': 'Mom', 'avatar_blob': jsonEncode({'sha': sha})},
                  ],
                },
              },
            })}\n${jsonEncode({'sha': sha, 'mime': 'image/png', 'origin': null, 'data': base64Encode(bytes)})}\n',
      );
    final snapshotAtHook = <String>[];
    await expectLater(
      importSoloBackup(api, file, onBeforeImport: () async {
        snapshotAtHook.addAll(calls);
        calls.add('hook');
        throw StateError('app kill before import');
      }),
      throwsA(isA<StateError>()),
    );
    expect(snapshotAtHook, ['missing', 'put', 'missing'], reason: 'local scan and blob preflight finished before the hook');
    expect(calls, ['missing', 'put', 'missing', 'hook'], reason: 'the hook runs immediately before import; its throw prevents the import call');

    // A second attempt reaches the import only after the hook returns.
    await importSoloBackup(api, file, onBeforeImport: () async => calls.add('hook2'));
    expect(calls.sublist(calls.length - 2), ['hook2', 'import']);
  });
}
