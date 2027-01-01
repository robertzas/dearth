import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dearth_app/core/providers.dart';
import 'package:dearth_app/core/session.dart';
import 'package:dearth_app/core/solo/built_in_hub.dart';
import 'package:dearth_app/core/solo/solo_backup.dart';
import 'package:dearth_app/core/sync/hub_api.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// OPS-9 Solo restore against the real built-in Hub: restore keeps newer local
/// edits and replaces a fresh Solo setup's seed rows/pictures.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late Directory tmp;
  late DearthDb db;
  late ProviderContainer c;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('dearth-solo-restore-');
    builtInHubDirOverride = '${tmp.path}/hub';
    db = DearthDb(NativeDatabase.memory());
    c = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      nodeIdProvider.overrideWithValue('dtest'),
      sessionStoreProvider.overrideWith((ref) => SessionStore(db, secure: false)),
    ]);
  });

  tearDown(() async {
    c.dispose();
    await BuiltInHub.erase();
    await db.close();
    await tmp.delete(recursive: true);
  });

  bool deleted(Object? v) => v == true || v == 1 || (v is num && v != 0);

  Future<Map<String, List<Map<String, Object?>>>> liveTables(HubApi api) async {
    final snap = await api.snapshot();
    final raw = (snap['tables']! as Map<String, Object?>);
    return {
      for (final e in raw.entries)
        e.key: [
          for (final r in e.value! as List)
            if (!deleted((r as Map<String, Object?>)['deleted'])) r,
        ],
    };
  }

  test('OPS-9: restore keeps a newer local edit on this Solo device, then restores into a fresh Solo without its placeholder', () async {
    final backups = Directory('${tmp.path}/backups')..createSync();
    addTearDown(() async {
      if (backups.existsSync()) await backups.delete(recursive: true);
    });
    final session = c.read(sessionProvider.notifier);
    await session.startSolo(family: 'The Parkers', grownUp: 'Sam', pin: '2468', role: DeviceRole.kitchen, deviceName: 'Kitchen');
    final first = c.read(sessionProvider);
    final api1 = HubApi(Uri.parse(first.hubUrl!), token: first.token);
    addTearDown(api1.close);

    final face = Uint8List.fromList([0xFF, 0xD8, 0xFF, ...utf8.encode('Ava’s face')]);
    final sha = (await api1.uploadBlob(face, 'image/jpeg'))['sha']! as String;
    await api1.importHousehold({
      'schema': kSchemaMajor,
      'tables': {
        'profiles': [
          {
            'id': 'ava',
            'name': 'Ava',
            'role': ProfileRole.child,
            'avatar_blob': jsonEncode({'sha': sha, 'aspect': 1}),
          },
        ],
        'notes': [
          {'id': 'n1', 'body': 'older note'},
        ],
      },
    });
    final backup = await exportSoloBackup(api1, now: DateTime.utc(2026, 12, 27, 12), directory: backups);
    expect(backup.readAsStringSync(), isNot(contains('pin_hash')));

    // A newer change on this device must survive restoring the older backup.
    await api1.importHousehold({
      'schema': kSchemaMajor,
      'tables': {
        'notes': [
          {'id': 'n1', 'body': 'newer local edit'},
        ],
      },
    });
    await importSoloBackup(api1, backup);
    var tables = await liveTables(api1);
    expect(tables['notes']!.singleWhere((n) => n['id'] == 'n1')['body'], 'newer local edit');
    expect(tables['profiles']!.map((p) => p['name']), containsAll(['Sam', 'Ava']));
    final sameHubSam = tables['profiles']!.singleWhere((p) => p['name'] == 'Sam');
    expect(sameHubSam['pin_hash'], isNull, reason: 'same-Hub restore clears the old PIN hash for backup rows that have no pin_hash');

    // A brand-new Solo setup (Hub boot defaults + onboarding placeholder) is
    // replaced by the backup, including its pictures; no placeholder remains.
    await session.startSolo(family: 'Fresh Solo', grownUp: 'Placeholder', pin: '1111', role: DeviceRole.kitchen, deviceName: 'Kitchen');
    final second = c.read(sessionProvider);
    final api2 = HubApi(Uri.parse(second.hubUrl!), token: second.token);
    addTearDown(api2.close);
    await importSoloBackup(api2, backup);
    tables = await liveTables(api2);
    expect(tables['households']!.single['name'], 'The Parkers');
    final names = [for (final p in tables['profiles']!) '${p['name']}'];
    expect(names, containsAll(['Sam', 'Ava']));
    expect(names, isNot(contains('Placeholder')), reason: 'fresh Solo placeholder is removed');
    expect(tables['notes']!.singleWhere((n) => n['id'] == 'n1')['body'], 'older note');
    final sam = tables['profiles']!.singleWhere((p) => p['name'] == 'Sam');
    expect(sam['pin_hash'], isNull, reason: 'PIN hashes are not in backups; PIN is set again after restore');
    expect(await api2.blobBytes(sha), face);
  });
}
