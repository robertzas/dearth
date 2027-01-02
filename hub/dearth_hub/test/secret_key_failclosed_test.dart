import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:sqlite3/sqlite3.dart' as raw;
import 'package:test/test.dart';

HubConfig _config(String dir, String key, {bool allowUnreadableSecrets = false}) => HubConfig(
      dataDir: dir,
      secretKey: key,
      port: 0,
      host: '127.0.0.1',
      fakeProviders: true,
      jobsEnabled: false,
      useVips: false,
      allowUnreadableSecrets: allowUnreadableSecrets,
    );

String _secretRows(String dbPath) {
  final db = raw.sqlite3.open(dbPath, mode: raw.OpenMode.readOnly);
  try {
    return db.select('SELECT id, value FROM secrets ORDER BY id').map((r) => '${r['id']}=${r['value']}').join('\n');
  } finally {
    db.close();
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory dir;

  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-secret-key-failclosed'));
  tearDown(() => dir.delete(recursive: true));

  test('HUB-05: starting with a wrong DEARTH_SECRET_KEY fails closed and leaves the admin secret untouched', () async {
    const keyA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const keyB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    final hubA = await DearthHub.start(_config(dir.path, keyA), listen: false);
    expect(await hubA.context.vault.get('admin:password'), isNotNull);
    await hubA.stop();
    final before = _secretRows(_config(dir.path, keyA).dbPath);
    expect(before, contains('admin:password='));

    await expectLater(
      DearthHub.start(_config(dir.path, keyB), listen: false),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(contains('DEARTH_SECRET_KEY'), contains('original'), contains('admin:password')),
        ),
      ),
    );
    expect(_secretRows(_config(dir.path, keyA).dbPath), before, reason: 'wrong key must not overwrite encrypted secrets');

    final db = openHubDatabase(path: _config(dir.path, keyA).dbPath);
    try {
      expect(await SecretVault(db, keyA).get('admin:password'), isNotNull);
      expect(await SecretVault(db, keyB).canDecryptExistingSecrets(), isFalse);
    } finally {
      await db.close();
    }
  });

  test('HUB-05: ensureAdminPassword refuses to overwrite an admin secret it cannot decrypt', () async {
    final db = openHubDatabase(inMemory: true);
    addTearDown(db.close);
    const keyA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const keyB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    const stored = r'pbkdf2$1$AAAA$BBBB';
    await SecretVault(db, keyA).put('admin:password', stored);
    final before = (await db.select(db.secrets).getSingle()).value;
    final auth = HubAuth(HubKernel(db), HubConfig(dataDir: '', secretKey: keyB, adminPassword: 'test-admin'), SecretVault(db, keyB));
    await expectLater(
      auth.ensureAdminPassword(),
      throwsA(isA<StateError>().having((e) => e.message, 'message', allOf(contains('DEARTH_SECRET_KEY'), contains('original'), contains('admin password')))),
    );
    expect((await db.select(db.secrets).getSingle()).value, before);
    expect(await SecretVault(db, keyA).get('admin:password'), stored);
  });

  test('HUB-05: explicit DEARTH_ALLOW_UNREADABLE_SECRETS starts without overwriting the admin secret', () async {
    const keyA = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const keyB = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    final hubA = await DearthHub.start(_config(dir.path, keyA), listen: false);
    await hubA.stop();
    final before = _secretRows(_config(dir.path, keyA).dbPath);
    final hubB = await DearthHub.start(_config(dir.path, keyB, allowUnreadableSecrets: true), listen: false);
    try {
      expect(await hubB.context.vault.get('admin:password'), isNull);
    } finally {
      await hubB.stop();
    }
    expect(_secretRows(_config(dir.path, keyA).dbPath), before);
    final db = openHubDatabase(path: _config(dir.path, keyA).dbPath);
    try {
      expect(await SecretVault(db, keyA).get('admin:password'), isNotNull);
    } finally {
      await db.close();
    }
  });
}
