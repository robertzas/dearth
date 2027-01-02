import 'dart:convert';

import 'package:meta/meta.dart';

/// Per-table replication rules shared by devices and the Hub (SPEC §8.4–8.5).
@immutable
class SyncTableSpec {
  const SyncTableSpec(this.name, {this.appendOnly = false, this.hubOnly = false, this.hubFields = const {}, this.kidVisible = false, this.kidWritable = false});

  /// SQL table name.
  final String name;

  /// Rows are created once and never updated (ledgers, event logs).
  final bool appendOnly;

  /// Only the Hub node may write this table (integration-owned data).
  final bool hubOnly;

  /// Fields only the Hub may write (e.g. Google `etag`, `remote_id`).
  final Set<String> hubFields;

  /// Replicated to `kid_room` devices.
  final bool kidVisible;

  /// `kid_room` devices may write this table.
  final bool kidWritable;
}

/// Columns every synced table has; never written through op fields except
/// `deleted`.
const Set<String> kSyncSystemColumns = {'id', 'sync_clock', 'sync_hlc', 'sync_seq'};

const List<SyncTableSpec> _specs = [
  SyncTableSpec('households', kidVisible: true),
  SyncTableSpec('profiles', kidVisible: true),
  // Identity/authority columns on a device row are Hub/admin-owned: a device
  // may only update its own row's display preferences (SEC-15).
  SyncTableSpec('devices', kidVisible: true, hubFields: {'role', 'owner_profile_id', 'name', 'platform', 'model', 'deleted'}),
  SyncTableSpec('settings', kidVisible: true),
  // url and writable are Hub/admin-owned: IcsJob fetches url with the
  // ordinary client, so a device-chosen address could reach the LAN or
  // loopback, and writable decides which events devices may edit (H1).
  SyncTableSpec('calendar_sources', kidVisible: true, hubFields: {'kind', 'account_id', 'remote_id', 'status', 'last_sync_ms', 'url', 'writable'}),
  SyncTableSpec('events', kidVisible: true, hubFields: {'remote_id', 'remote_source_id', 'etag', 'updated_ms'}),
  SyncTableSpec('lists'),
  SyncTableSpec('list_items'),
  SyncTableSpec('notes', kidVisible: true),
  SyncTableSpec('recipes'),
  SyncTableSpec('meal_entries', kidVisible: true),
  SyncTableSpec('shopping_states'),
  SyncTableSpec('recipe_ratings', kidVisible: true, kidWritable: true),
  SyncTableSpec('chores', kidVisible: true),
  SyncTableSpec('chore_instances', kidVisible: true, kidWritable: true),
  SyncTableSpec('routines', kidVisible: true),
  SyncTableSpec('routine_runs', kidVisible: true, kidWritable: true),
  SyncTableSpec('rewards', kidVisible: true),
  SyncTableSpec('redemptions', kidVisible: true, kidWritable: true),
  SyncTableSpec('ledger_entries', appendOnly: true, kidVisible: true, kidWritable: true),
  SyncTableSpec('sticker_placements', kidVisible: true, kidWritable: true),
  // Feelings are written on kid-room devices and the child sees her own
  // history there (FR-KID-23, SPEC §8.5): they must also be kid-visible or a
  // snapshot silently drops them.
  SyncTableSpec('feeling_entries', appendOnly: true, kidVisible: true, kidWritable: true),
  SyncTableSpec('game_events', appendOnly: true, kidVisible: true, kidWritable: true),
  SyncTableSpec('artworks', kidVisible: true, kidWritable: true),
  SyncTableSpec('music_tiles', kidVisible: true),
  SyncTableSpec('photo_sources', hubFields: {'kind', 'status', 'last_sync_ms', 'item_count', 'config'}),
  SyncTableSpec(
    'photo_items',
    kidVisible: true,
    hubFields: {
      'source_id', 'remote_id', 'taken_ms', 'width', 'height', 'caption', 'location', //
      'blob_ref', 'thumb_blob', 'color', 'added_ms',
    },
  ),
  SyncTableSpec('photo_collections', kidVisible: true),
  SyncTableSpec('weather_reports', hubOnly: true, kidVisible: true),
  SyncTableSpec('kitchen_timers', kidVisible: true, kidWritable: true),
  SyncTableSpec('home_layouts', kidVisible: true),
];

final Map<String, SyncTableSpec> kSyncTables = {for (final s in _specs) s.name: s};

/// Whether [field] is a column devices may write on [table].
bool deviceMayWriteField(SyncTableSpec spec, String field) => !spec.hubOnly && !spec.hubFields.contains(field) && !kSyncSystemColumns.contains(field);

/// Columns on its own `devices` row that a paired device may write (SEC-15):
/// display preferences only. Role, name, platform, owner, deletion and app
/// metadata stay for the Hub/admin.
const Set<String> kDeviceOwnWriteColumns = {'settings', 'orientation', 'diagonal_in', 'viewing_distance', 'tier_override'};

/// Keys allowed inside a device's `settings` JSON for an own-row write from a
/// kid-room/custom display: the display preferences `DeviceSettings` stores.
const Set<String> kDeviceDisplaySettingKeys = {
  'theme',
  'scale',
  'idleMinutes',
  'screensaver',
  'nightMode',
  'keepAwake',
  'reducedMotion',
  'textScale',
  'highContrast',
  'colorBlind',
  'sounds',
  'haptics',
  'toddlerLock',
  'brightness',
  'brightnessBias',
  'nightScreen',
  'darkRoomNight',
  'updates',
};

/// Whether a device with [role] may upsert its own `devices` row with exactly
/// [fields] (display settings; never `role`, `name`, `owner_profile_id`,
/// `deleted` or an admin-only field). Every paired role is row-scoped on the
/// `devices` table so cross-device and authority writes stay Hub/admin-owned.
bool deviceMayWriteOwnRow({required String role, required String table, required String rowId, required String? deviceId, required Map<String, Object?> fields}) {
  if (!DeviceRole.isValid(role)) return false;
  if (table != 'devices' || deviceId == null || deviceId.isEmpty || rowId != deviceId) return false;
  if (fields.isEmpty) return false;
  final spec = kSyncTables['devices']!;
  for (final MapEntry(:key, :value) in fields.entries) {
    if (!deviceMayWriteField(spec, key) || !kDeviceOwnWriteColumns.contains(key)) return false;
    if (key == 'settings' && !_validDeviceDisplaySettings(value)) return false;
  }
  return true;
}

bool _validDeviceDisplaySettings(Object? value) {
  if (value is! String) return false;
  final Object? decoded;
  try {
    decoded = jsonDecode(value);
  } on FormatException {
    return false;
  }
  if (decoded is! Map) return false;
  for (final k in decoded.keys) {
    if (k is! String || !kDeviceDisplaySettingKeys.contains(k)) return false;
  }
  return true;
}

/// Device roles (SPEC §9.2).
abstract final class DeviceRole {
  static const kitchen = 'kitchen';
  static const kidRoom = 'kid_room';
  static const entry = 'entry';
  static const personal = 'personal';
  static const custom = 'custom';
  static const all = [kitchen, kidRoom, entry, personal, custom];

  /// Roles an admin may assign to a device. `custom` is deliberately left out
  /// until its policy is defined; existing custom devices fall back to the
  /// least-privilege profile below.
  static const assignable = [kitchen, kidRoom, entry, personal];

  static bool isValid(String? role) => role != null && all.contains(role);

  static bool isAssignable(String? role) => role != null && assignable.contains(role);

  static String normalize(String? role, {String fallback = kitchen}) => isAssignable(role) ? role! : fallback;
}

/// Roles that may use grown-up/adult feature endpoints (SEC-17): kid-room
/// and custom least-privilege devices are refused; unknown roles fail closed.
const Set<String> kAdultDeviceRoles = {DeviceRole.kitchen, DeviceRole.entry, DeviceRole.personal};

/// Whether a device with [role] receives [table]. Unknown roles and `custom`
/// fail closed to the kid-room profile: an allowlist, not a deny-string.
bool roleReceivesTable(String role, String table) {
  final spec = kSyncTables[table];
  if (spec == null || !DeviceRole.isValid(role)) return false;
  return switch (role) {
    DeviceRole.kidRoom || DeviceRole.custom => spec.kidVisible,
    _ => true,
  };
}

/// Whether a device with [role] may write [spec]. Unknown roles never write;
/// kid-room and custom follow the per-table kid-writable allowlist.
bool roleMayWriteTable(String role, SyncTableSpec spec) {
  if (!DeviceRole.isValid(role)) return false;
  return switch (role) {
    DeviceRole.kidRoom || DeviceRole.custom => spec.kidWritable,
    _ => true,
  };
}
