import 'package:drift/drift.dart';

import 'tables.dart';

export 'tables.dart';

part 'database.g.dart';

/// The single Dearth database class. Devices and the Hub use the same schema;
/// device-local tables stay empty on the Hub and Hub-only tables stay empty on
/// devices (SPEC §8.1).
@DriftDatabase(
  tables: [
    Households,
    Profiles,
    Devices,
    Settings,
    CalendarSources,
    Events,
    Lists,
    ListItems,
    Notes,
    Recipes,
    MealEntries,
    ShoppingStates,
    RecipeRatings,
    Chores,
    ChoreInstances,
    Routines,
    RoutineRuns,
    Rewards,
    Redemptions,
    LedgerEntries,
    StickerPlacements,
    FeelingEntries,
    GameEvents,
    Artworks,
    MusicTiles,
    PhotoSources,
    PhotoItems,
    PhotoCollections,
    WeatherReports,
    KitchenTimers,
    HomeLayouts,
    Outbox,
    KvEntries,
    OpLog,
    DeviceAuths,
    Pairings,
    Secrets,
    Blobs,
    JobStates,
    RecipeCache,
  ],
)
class DearthDb extends _$DearthDb {
  DearthDb(super.executor);

  /// Bump for every schema change (SPEC §8.4.5). The Hub snapshots its
  /// database before an upgrade to this version (SPEC §8.7).
  static const int currentSchemaVersion = 4;

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
        onCreate: (m) => m.createAll(),
        onUpgrade: (m, from, to) async {
          // Additive migrations go here, keyed by version (SPEC §8.4.5).
          if (from < 2) await m.createTable(recipeCache);
          // IF NOT EXISTS: a database first made at version 1 or 2 by this
          // code's createAll already has it.
          if (from < 3) await customStatement('CREATE INDEX IF NOT EXISTS game_events_kid ON game_events (profile_id, at_ms)');
          if (from < 4) {
            // Not twice: a Hub put back to version 3 for a while keeps the column.
            final has = await customSelect("SELECT 1 FROM pragma_table_info('events') WHERE name = 'remote_source_id'").get();
            if (has.isEmpty) await m.addColumn(events, events.remoteSourceId);
            await customStatement('UPDATE events SET remote_source_id = source_id WHERE remote_id IS NOT NULL AND remote_source_id IS NULL');
          }
        },
      );

  // ── Device-local key/value helpers ────────────────────────────────────────

  Future<String?> kvGet(String key) async =>
      (await (select(kvEntries)..where((t) => t.key.equals(key))).getSingleOrNull())?.value;

  Future<void> kvSet(String key, String value) =>
      into(kvEntries).insertOnConflictUpdate(KvEntry(key: key, value: value));

  Future<void> kvDelete(String key) => (delete(kvEntries)..where((t) => t.key.equals(key))).go();

  Stream<String?> kvWatch(String key) =>
      (select(kvEntries)..where((t) => t.key.equals(key))).watchSingleOrNull().map((e) => e?.value);
}
