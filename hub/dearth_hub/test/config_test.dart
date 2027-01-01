import 'dart:io';

import 'package:dearth_hub/dearth_hub.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

HubConfig _from(Map<String, String> env, List<String> warnings, {String? dataDir}) => HubConfig.fromEnvironment(
      {
        'DEARTH_DATA_DIR': ?dataDir,
        'DEARTH_SECRET_KEY': 'a' * 64,
        ...env,
      },
      warn: warnings.add,
    );

void main() {
  late Directory dir;
  setUp(() async => dir = await Directory.systemTemp.createTemp('dearth-config-test'));
  tearDown(() => dir.delete(recursive: true));

  test('SPEC §14.5: DEARTH_LAN_URLS is a list of origins, not split on the port colon', () {
    final warnings = <String>[];
    final c = _from({
      'DEARTH_LAN_URLS': 'http://10.0.1.20:8080, https://dearth.lan\nhttp://[fd00::1]:8080/',
    }, warnings, dataDir: dir.path);
    expect(c.lanUrls, ['http://10.0.1.20:8080', 'https://dearth.lan', 'http://[fd00::1]:8080']);
    expect(warnings, isEmpty);
  });

  test('bad origins and entries are reported and skipped', () {
    final warnings = <String>[];
    final c = _from({
      'DEARTH_LAN_URLS': 'http://10.0.1.20:8080/path, ftp://x, http://user:pw@host, not-a-url, http://ok.lan:80',
    }, warnings, dataDir: dir.path);
    expect(c.lanUrls, ['http://ok.lan']);
    expect(warnings.where((w) => w.contains('DEARTH_LAN_URLS')), hasLength(4));
  });

  test('path lists keep Windows drive letters and split on the platform separator', () {
    final warnings = <String>[];
    final c = _from({'DEARTH_PHOTO_DIRS': Platform.isWindows ? r'C:\Photos;D:\More' : '/photos:/more'}, warnings, dataDir: dir.path);
    expect(c.photoDirs, Platform.isWindows ? [r'C:\Photos', r'D:\More'] : ['/photos', '/more']);
    expect(warnings, isEmpty);
  });

  test('placeholders, weak admin passwords and invalid ports are rejected unless explicitly allowed', () {
    final warnings = <String>[];
    expect(() => _from({'DEARTH_ADMIN_PASSWORD': 'change-me'}, warnings, dataDir: dir.path), throwsFormatException);
    expect(() => _from({'DEARTH_ADMIN_PASSWORD': 'short'}, warnings, dataDir: dir.path), throwsFormatException);
    expect(_from({'DEARTH_ADMIN_PASSWORD': 'dev', 'DEARTH_FAKE_PROVIDERS': '1'}, warnings, dataDir: dir.path).adminPassword, 'dev');
    expect(() => _from({'DEARTH_PORT': 'nope'}, warnings, dataDir: dir.path), throwsFormatException);
    expect(() => _from({'DEARTH_PORT': '70000'}, warnings, dataDir: dir.path), throwsFormatException);
    expect(_from({'DEARTH_LOG_LEVEL': 'loud'}, warnings, dataDir: dir.path).logLevel, 'info');
    expect(warnings.any((w) => w.contains('DEARTH_LOG_LEVEL')), isTrue);
  });

  test('secret files are read, placeholder contact is ignored, copy dir inside data is rejected, proxies are filtered', () async {
    final warnings = <String>[];
    final password = File(p.join(dir.path, 'admin.txt'))..writeAsStringSync('correct-horse-battery\n');
    final c = _from({
      'DEARTH_ADMIN_PASSWORD_FILE': password.path,
      'DEARTH_CONTACT': 'you@example.com',
      'DEARTH_BACKUP_COPY_DIR': p.join(dir.path, 'inside'),
      'DEARTH_TRUSTED_PROXIES': '10.0.0.0/8, 127.0.0.1, nope',
    }, warnings, dataDir: dir.path);
    expect(c.adminPassword, 'correct-horse-battery');
    expect(c.contact, 'dearth-hub');
    expect(c.backupCopyDir, isNull);
    expect(c.trustedProxies, ['10.0.0.0/8', '127.0.0.1']);
    expect(warnings.where((w) => w.contains('placeholder') || w.contains('inside DEARTH_DATA_DIR') || w.contains('trusted_proxies') || w.contains('DEARTH_TRUSTED_PROXIES')), isNotEmpty);
  });

  test('SPEC §14.5: DEARTH_DB_URL fails startup until Postgres is implemented', () {
    final warnings = <String>[];
    expect(
      () => _from({'DEARTH_DB_URL': 'postgres://localhost/dearth'}, warnings, dataDir: dir.path),
      throwsA(isA<FormatException>().having((e) => e.message, 'message', allOf(contains('DEARTH_DB_URL'), contains('planned'), contains('not implemented')))),
    );
    expect(warnings, isEmpty, reason: 'fails closed instead of warning and falling back');
    expect(File(p.join(dir.path, 'secret.key')).existsSync(), isFalse, reason: 'fails before creating data/secret state');
    // Unset still uses SQLite.
    expect(_from({}, warnings, dataDir: dir.path).dataDir, dir.path);
  });

  test('SPEC §14.5: DEARTH_PORT is the Hub listen port; DEARTH_HTTP_PORT is Compose-only', () {
    final warnings = <String>[];
    final c = _from({'DEARTH_PORT': '9090', 'DEARTH_HTTP_PORT': '7070'}, warnings, dataDir: dir.path);
    expect(c.port, 9090);
    expect(warnings, isEmpty);
  });

  test('public URL is normalized to a bare origin and rejects paths/userinfo/placeholders', () {
    final warnings = <String>[];
    expect(HubConfig.publicOrigin('https://dearth.example.com', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://hub.family.org/calendar', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://u:p@hub.family.org', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://hub.family.org/', warn: warnings.add), 'https://hub.family.org');
  });

  test('HUB-05: DEARTH_ALLOW_UNREADABLE_SECRETS is an explicit opt-in with a warning', () {
    final warnings = <String>[];
    expect(_from({}, warnings, dataDir: dir.path).allowUnreadableSecrets, isFalse);
    expect(_from({'DEARTH_ALLOW_UNREADABLE_SECRETS': '1'}, warnings, dataDir: dir.path).allowUnreadableSecrets, isTrue);
    expect(warnings.any((w) => w.contains('DEARTH_ALLOW_UNREADABLE_SECRETS')), isTrue);
  });

  test('SEC-6: explicitly configured secret/admin files fail closed when missing, unreadable or empty', () {
    final warnings = <String>[];
    final missing = p.join(dir.path, 'missing.key');
    expect(() => _from({'DEARTH_SECRET_KEY_FILE': missing}, warnings, dataDir: dir.path), throwsFormatException);
    expect(File(p.join(dir.path, 'secret.key')).existsSync(), isFalse, reason: 'no replacement key generated');
    expect(() => _from({'DEARTH_ADMIN_PASSWORD_FILE': missing}, warnings, dataDir: dir.path), throwsFormatException);
    // Even when an inline admin password is set, a configured file must exist.
    expect(
      () => _from({'DEARTH_ADMIN_PASSWORD': 'correct-horse-battery', 'DEARTH_ADMIN_PASSWORD_FILE': missing}, warnings, dataDir: dir.path),
      throwsFormatException,
    );
    expect(() => _from({'DEARTH_UPDATER_TOKEN_FILE': missing}, warnings, dataDir: dir.path), throwsFormatException);
    expect(
      () => _from({'DEARTH_UPDATER_TOKEN': 'inline-token', 'DEARTH_UPDATER_TOKEN_FILE': missing}, warnings, dataDir: dir.path),
      throwsFormatException,
    );

    final empty = File(p.join(dir.path, 'empty.key'))..writeAsStringSync('');
    final blank = File(p.join(dir.path, 'blank.key'))..writeAsStringSync('  \n\t\n');
    for (final f in [empty, blank]) {
      expect(() => _from({'DEARTH_SECRET_KEY_FILE': f.path}, warnings, dataDir: dir.path), throwsFormatException, reason: 'secret ${f.path}');
      expect(() => _from({'DEARTH_ADMIN_PASSWORD_FILE': f.path}, warnings, dataDir: dir.path), throwsFormatException, reason: 'admin ${f.path}');
      expect(() => _from({'DEARTH_UPDATER_TOKEN_FILE': f.path}, warnings, dataDir: dir.path), throwsFormatException, reason: 'updater ${f.path}');
    }
    // A directory path is unreadable as a secret file.
    expect(() => _from({'DEARTH_SECRET_KEY_FILE': dir.path}, warnings, dataDir: dir.path), throwsFormatException);
    expect(() => _from({'DEARTH_UPDATER_TOKEN_FILE': dir.path}, warnings, dataDir: dir.path), throwsFormatException);

    final good = File(p.join(dir.path, 'secret.txt'))..writeAsStringSync('${'b' * 32}\n');
    final fromFile = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path, 'DEARTH_SECRET_KEY_FILE': good.path}, warn: warnings.add);
    expect(fromFile.secretKey, 'b' * 32);
    // Inline DEARTH_SECRET_KEY still wins, but the configured file must exist.
    expect(_from({'DEARTH_SECRET_KEY_FILE': good.path}, warnings, dataDir: dir.path).secretKey, 'a' * 64);
    warnings.clear();
    final pw = File(p.join(dir.path, 'admin.txt'))..writeAsStringSync('correct-horse-battery\n');
    expect(_from({'DEARTH_ADMIN_PASSWORD_FILE': pw.path}, warnings, dataDir: dir.path).adminPassword, 'correct-horse-battery');
    final token = File(p.join(dir.path, 'update.txt'))..writeAsStringSync('update-token\n');
    expect(_from({'DEARTH_UPDATER_TOKEN_FILE': token.path}, warnings, dataDir: dir.path).updaterToken, 'update-token');
  });

  test('SEC-6: secret keys must be strong and an existing empty secret.key is not used', () {
    final warnings = <String>[];
    for (final weak in ['', '   ', 'short', 'a' * 31, 'change-me' * 4, 'your-secret-key-please-change-me']) {
      expect(
        () => HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path, 'DEARTH_SECRET_KEY': weak}, warn: warnings.add),
        throwsFormatException,
        reason: weak,
      );
    }
    expect(() => HubConfig(dataDir: dir.path, secretKey: 'short'), throwsFormatException);
    // Valid inline keys (including legacy test keys of 32+ repeated chars) work.
    expect(HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path, 'DEARTH_SECRET_KEY': 'a' * 32}, warn: warnings.add).secretKey, 'a' * 32);

    final keyFile = File(p.join(dir.path, 'secret.key'));
    for (final raw in ['', '  \n', 'too-short']) {
      keyFile.writeAsStringSync(raw);
      expect(
        () => HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path}, warn: warnings.add),
        throwsFormatException,
        reason: 'existing secret.key ${raw.replaceAll('\n', r'\n')}',
      );
    }
    // A missing secret.key is generated once with a valid random key.
    keyFile.deleteSync();
    final generated = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path}, warn: warnings.add);
    expect(generated.secretKey.length, greaterThanOrEqualTo(32));
    expect(keyFile.existsSync(), isTrue);
    expect(warnings.any((w) => w.contains('generated')), isTrue);
  });

  test('finding 10: only a key from secret.key is marked generated; env/file keys are chosen even at 64 hex', () async {
    final warnings = <String>[];
    final inline = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path, 'DEARTH_SECRET_KEY': 'a' * 64}, warn: warnings.add);
    expect(inline.secretKeyGenerated, isFalse);
    expect(HubConfig(dataDir: dir.path, secretKey: 'a' * 64).secretKeyGenerated, isFalse);

    final file = File(p.join(dir.path, 'secret.txt'))..writeAsStringSync('${'c' * 64}\n');
    final fromFile = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': dir.path, 'DEARTH_SECRET_KEY_FILE': file.path}, warn: warnings.add);
    expect(fromFile.secretKey, 'c' * 64);
    expect(fromFile.secretKeyGenerated, isFalse);

    final freshData = p.join(dir.path, 'fresh');
    final fresh = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': freshData}, warn: warnings.add);
    expect(fresh.secretKeyGenerated, isTrue);
    // A later start reading the same secret.key keeps the generated fast path.
    final existing = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': freshData}, warn: warnings.add);
    expect(existing.secretKey, fresh.secretKey);
    expect(existing.secretKeyGenerated, isTrue);
  });

  test('SEC-6: POSIX data dir and secret.key are created/tightened private', () {
    if (Platform.isWindows) return;
    final warnings = <String>[];
    final data = p.join(dir.path, 'private-data');
    Directory(data).createSync();
    expect(Process.runSync('chmod', ['755', data]).exitCode, 0);
    expect(Directory(data).statSync().mode & 0x1FF, isNot(0x1C0), reason: 'starts permissive');

    final config = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': data}, warn: warnings.add);
    expect(Directory(data).statSync().mode & 0x1FF, 0x1C0, reason: 'data dir is 0700');
    final generated = File(p.join(data, 'secret.key'));
    expect(generated.existsSync(), isTrue);
    expect(generated.statSync().mode & 0x1FF, 0x180, reason: 'new secret.key is 0600 from creation');
    expect(config.secretKey, generated.readAsStringSync().trim());

    // Tightens an existing permissive key on startup too.
    final existingDir = Directory(p.join(dir.path, 'existing-data'))..createSync();
    final existingKey = File(p.join(existingDir.path, 'secret.key'))..writeAsStringSync('b' * 64);
    expect(Process.runSync('chmod', ['644', existingKey.path]).exitCode, 0);
    expect(existingKey.statSync().mode & 0x1FF, isNot(0x180));
    final existing = HubConfig.fromEnvironment({'DEARTH_DATA_DIR': existingDir.path}, warn: warnings.add);
    expect(existing.secretKey, 'b' * 64);
    expect(existingDir.statSync().mode & 0x1FF, 0x1C0);
    expect(existingKey.statSync().mode & 0x1FF, 0x180);

    // A fresh nested data directory is created 0700 even when the secret is from env.
    final nested = p.join(dir.path, 'nested', 'data');
    HubConfig.fromEnvironment({'DEARTH_DATA_DIR': nested, 'DEARTH_SECRET_KEY': 'c' * 64}, warn: warnings.add);
    expect(Directory(nested).statSync().mode & 0x1FF, 0x1C0);
  });
}
