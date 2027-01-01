import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_hub/dearth_hub.dart';
import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:test/test.dart';

/// Finding 8: Hub restore must reject missing/non-map/empty tables instead of
/// treating them as an empty snapshot that deletes untouched fresh Solo seeds.
void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  late int now;
  late DearthDb db;
  late HubKernel kernel;

  setUp(() async {
    now = DateTime.utc(2026, 12, 27, 12).millisecondsSinceEpoch;
    db = DearthDb(NativeDatabase.memory());
    kernel = HubKernel(db, wallClock: () => now);
    await kernel.upsert('households', Ids.household, {'name': 'Fresh Solo', 'timezone': 'UTC'});
    await kernel.upsert('profiles', 'p-placeholder', {'name': 'Placeholder', 'role': ProfileRole.adult});
    final seeds = <Map<String, String>>[];
    for (final table in kernel.store.syncedTables) {
      if (table == 'devices') continue;
      for (final row in await kernel.store.readAll(table)) {
        final id = row['id'];
        final clock = row['sync_clock'];
        if (id is String && clock is String && clock.isNotEmpty && clock != '{}') {
          seeds.add({'table': table, 'id': id, 'clock': clock});
        }
      }
    }
    await db.kvSet('solo.seedRows', jsonEncode(seeds));
  });

  tearDown(() => db.close());

  test('finding 8: restore with missing/non-map/empty tables or missing schema is rejected and retains fresh Solo seeds', () async {
    final beforeHousehold = await kernel.store.readRow('households', Ids.household);
    final beforeProfile = await kernel.store.readRow('profiles', 'p-placeholder');
    final beforeSeq = await kernel.maxSeq();

    final cases = <String, Map<String, Object?>>{
      'missing tables': {'schema': kSchemaMajor, 'restore': true},
      'non-map tables': {'schema': kSchemaMajor, 'restore': true, 'tables': 'nope'},
      'empty tables': {'schema': kSchemaMajor, 'restore': true, 'tables': <String, Object?>{}},
      'empty rows': {
        'schema': kSchemaMajor,
        'restore': true,
        'tables': {'households': <Object?>[]},
      },
      'missing schema': {
        'restore': true,
        'tables': {
          'households': [
            {'id': Ids.household, 'name': 'Attacker'},
          ],
        },
      },
    };
    for (final MapEntry(key: label, value: body) in cases.entries) {
      await expectLater(kernel.importSnapshot(body, restore: true), throwsFormatException, reason: label);
      await expectLater(kernel.importSnapshot(body), throwsFormatException, reason: '$label (snapshot flag)');
      expect(await kernel.store.readRow('households', Ids.household), beforeHousehold, reason: '$label keeps household');
      expect(await kernel.store.readRow('profiles', 'p-placeholder'), beforeProfile, reason: '$label keeps profile');
      expect(await kernel.maxSeq(), beforeSeq, reason: '$label writes no ops');
      expect(beforeHousehold!['deleted'] != 1, isTrue);
      expect(beforeProfile!['deleted'] != 1, isTrue);
    }
  });
}
