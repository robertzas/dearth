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
    BlobOrigins,
    JobStates,
    RecipeCache,
  ],
)
class DearthDb extends _$DearthDb {
  DearthDb(super.executor);

  /// Bump for every schema change (SPEC §8.4.5). The Hub snapshots its
  /// database before an upgrade to this version (SPEC §8.7).
  static const int currentSchemaVersion = 8;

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
          if (from < 5) {
            await m.createTable(blobOrigins);
            await customStatement('CREATE INDEX IF NOT EXISTS blob_origins_sha ON blob_origins (sha)');
            await customStatement('INSERT OR REPLACE INTO blob_origins (origin, sha) SELECT origin, sha FROM blobs WHERE origin IS NOT NULL ORDER BY created_ms');
            final has = await customSelect("SELECT 1 FROM pragma_table_info('blobs') WHERE name = 'last_read_ms'").get();
            if (has.isEmpty) await m.addColumn(blobs, blobs.lastReadMs);
            // Nobody noted who looked at these: they count as opened today, or
            // the first night would remove every picture still in use.
            await customStatement("UPDATE blobs SET last_read_ms = CAST(strftime('%s', 'now') AS INTEGER) * 1000 WHERE last_read_ms IS NULL");
          }
          if (from < 6) await customStatement('CREATE INDEX IF NOT EXISTS game_events_ladder ON game_events (profile_id, game, at_ms)');
          if (from < 7) {
            // HUB-21: nightly compaction scans received_ms; the Google outbox
            // reads events after a seq.
            await customStatement('CREATE INDEX IF NOT EXISTS op_log_tbl_seq ON op_log (tbl, seq)');
            await customStatement('CREATE INDEX IF NOT EXISTS op_log_received ON op_log (received_ms)');
          }
          if (from < 8) {
            // Chore completion freezes its reward terms (FR-KID-03/SEC-1).
            // Check each column: a Hub put back to version 7 for a while keeps
            // the ones it already added.
            Future<void> add(String name, Future<void> Function() alter) async {
              final has = await customSelect("SELECT 1 FROM pragma_table_info('chore_instances') WHERE name = '$name'").get();
              if (has.isEmpty) await alter();
            }

            await add('reward_stars', () => m.addColumn(choreInstances, choreInstances.rewardStars));
            await add('reward_jar', () => m.addColumn(choreInstances, choreInstances.rewardJar));
            await add('reward_sticker', () => m.addColumn(choreInstances, choreInstances.rewardSticker));
            await add('reward_needs_approval', () => m.addColumn(choreInstances, choreInstances.rewardNeedsApproval));
          }
        },
      );

  // ── Device-local key/value helpers ────────────────────────────────────────

  Future<String?> kvGet(String key) async =>
      (await (select(kvEntries)..where((t) => t.key.equals(key))).getSingleOrNull())?.value;

  /// The values of [keys] that are set, in one query: each is a round trip to
  /// the database's worker, which startup can't afford one key at a time.
  Future<Map<String, String>> kvGetAll(Iterable<String> keys) async =>
      {for (final e in await (select(kvEntries)..where((t) => t.key.isIn(keys))).get()) e.key: e.value};

  Future<void> kvSet(String key, String value) =>
      into(kvEntries).insertOnConflictUpdate(KvEntry(key: key, value: value));

  Future<void> kvDelete(String key) => (delete(kvEntries)..where((t) => t.key.equals(key))).go();

  Stream<String?> kvWatch(String key) =>
      (select(kvEntries)..where((t) => t.key.equals(key))).watchSingleOrNull().map((e) => e?.value);
}
