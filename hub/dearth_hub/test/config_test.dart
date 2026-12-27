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

  test('secret files are read, placeholder contact is ignored, copy dir inside data is rejected, db url warns', () async {
    final warnings = <String>[];
    final password = File(p.join(dir.path, 'admin.txt'))..writeAsStringSync('correct-horse-battery\n');
    final c = _from({
      'DEARTH_ADMIN_PASSWORD_FILE': password.path,
      'DEARTH_CONTACT': 'you@example.com',
      'DEARTH_BACKUP_COPY_DIR': p.join(dir.path, 'inside'),
      'DEARTH_DB_URL': 'postgres://localhost/dearth',
      'DEARTH_TRUSTED_PROXIES': '10.0.0.0/8, 127.0.0.1, nope',
    }, warnings, dataDir: dir.path);
    expect(c.adminPassword, 'correct-horse-battery');
    expect(c.contact, 'dearth-hub');
    expect(c.backupCopyDir, isNull);
    expect(c.trustedProxies, ['10.0.0.0/8', '127.0.0.1']);
    expect(warnings.where((w) => w.contains('placeholder') || w.contains('inside DEARTH_DATA_DIR') || w.contains('DEARTH_DB_URL') || w.contains('trusted_proxies') || w.contains('DEARTH_TRUSTED_PROXIES')), isNotEmpty);
  });

  test('public URL is normalized to a bare origin and rejects paths/userinfo/placeholders', () {
    final warnings = <String>[];
    expect(HubConfig.publicOrigin('https://dearth.example.com', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://hub.family.org/calendar', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://u:p@hub.family.org', warn: warnings.add), isNull);
    expect(HubConfig.publicOrigin('https://hub.family.org/', warn: warnings.add), 'https://hub.family.org');
  });
}
