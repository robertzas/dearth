import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

/// Admin restore/move route hardening (OPS-2/OPS-9): a DB blob row without its
/// file must refuse the import, consistent export of referenced blobs, and the
/// restore flow works once the file exists.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  const admin = {'x-dearth-admin': 'test-admin', 'content-type': 'application/json'};
  late Directory dir;
  late DearthHub hub;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('dearth-restore-admin-');
    hub = await DearthHub.start(
      HubConfig(
        dataDir: dir.path,
        secretKey: 'a' * 64,
        port: 0,
        host: '127.0.0.1',
        fakeProviders: true,
        adminPassword: 'test-admin',
        autoApprove: true,
        jobsEnabled: false,
      ),
      inMemory: true,
    );
  });

  tearDown(() async {
    await hub.stop();
    await dir.delete(recursive: true);
  });

  Uri u(String path) => Uri.parse('http://127.0.0.1:${hub.port}$path');

  test('OPS-2/OPS-9: POST /api/admin/import verifies blob file content and accepts re-upload repair', () async {
    final good = utf8.encode('good avatar bytes');
    const corruptText = 'evil avatar bytes'; // same length as good, wrong hash
    expect(utf8.encode(corruptText).length, good.length);
    final blob = await hub.context.blobs.put(good, mime: 'image/png');
    final sha = blob.sha;
    final body = {
      'schema': kSchemaMajor,
      'restore': true,
      'tables': {
        'profiles': [
          {
            'id': 'p-mom',
            'name': 'Mom',
            'role': ProfileRole.adult,
            'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1, 'crop': [0, 0, 1]}),
          },
        ],
      },
    };
    final file = hub.context.blobs.fileFor(sha);
    expect(file.readAsBytesSync(), good);
    file.writeAsStringSync(corruptText);
    expect(file.lengthSync(), good.length, reason: 'same length, different content');

    final refused = await http.post(u('/api/admin/import'), headers: admin, body: jsonEncode(body));
    expect(refused.statusCode, 400, reason: refused.body);
    expect(await hub.context.kernel.store.readRow('profiles', 'p-mom'), isNull, reason: 'no row imported from a corrupt blob file');

    final missing = await http.post(u('/api/admin/blobs/missing'), headers: admin, body: jsonEncode({'shas': [sha]}));
    expect(missing.statusCode, 200, reason: missing.body);
    expect((jsonDecode(missing.body) as Map<String, Object?>)['missing'], [sha], reason: 'a corrupt target blob is reported missing for re-upload');

    final repaired = await http.put(u('/api/admin/blobs/$sha'), headers: {...admin, 'content-type': 'image/png'}, body: good);
    expect(repaired.statusCode, 200, reason: repaired.body);
    expect(file.readAsBytesSync(), good, reason: 're-upload replaces the corrupt file');
    final accepted = await http.post(u('/api/admin/import'), headers: admin, body: jsonEncode(body));
    expect(accepted.statusCode, 200, reason: accepted.body);
    expect((await hub.context.kernel.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');
  });

  test('POST /api/admin/import verifies referenced blob files exist on disk', () async {
    final bytes = utf8.encode('avatar bytes');
    final sha = crypto.sha256.convert(bytes).toString();
    await hub.db.customStatement('INSERT INTO blobs (sha, mime, bytes, created_ms) VALUES (?, ?, ?, ?)', [sha, 'image/png', bytes.length, 0]);
    expect(hub.context.blobs.fileFor(sha).existsSync(), isFalse);

    final body = {
      'schema': kSchemaMajor,
      'restore': true,
      'tables': {
        'profiles': [
          {
            'id': 'p-mom',
            'name': 'Mom',
            'role': ProfileRole.adult,
            'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1, 'crop': [0, 0, 1]}),
          },
        ],
      },
    };
    final refused = await http.post(u('/api/admin/import'), headers: admin, body: jsonEncode(body));
    expect(refused.statusCode, 400, reason: refused.body);
    expect(await hub.context.kernel.store.readRow('profiles', 'p-mom'), isNull, reason: 'no row imported from a refused backup');

    final file = hub.context.blobs.fileFor(sha);
    file.parent.createSync(recursive: true);
    await file.writeAsBytes(bytes);
    final accepted = await http.post(u('/api/admin/import'), headers: admin, body: jsonEncode(body));
    expect(accepted.statusCode, 200, reason: accepted.body);
    expect((await hub.context.kernel.store.readRow('profiles', 'p-mom'))!['name'], 'Mom');

    final exported = await http.get(u('/api/admin/export?blobs=1'), headers: admin);
    expect(exported.statusCode, 200, reason: exported.body);
    final j = jsonDecode(exported.body) as Map<String, Object?>;
    final blobs = (j['blobs']! as List).cast<Map<String, Object?>>();
    expect(blobs.map((b) => b['sha']), contains(sha));
    final profiles = ((j['tables']! as Map)['profiles']! as List).cast<Map<String, Object?>>();
    expect(profiles.any((p) => p['id'] == 'p-mom' && p['name'] == 'Mom'), isTrue);
  });
}
