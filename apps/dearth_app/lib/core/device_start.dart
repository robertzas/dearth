import 'package:dearth_core/dearth_core.dart';

import 'session.dart';

/// Device-local keys (`kv_entries`) that the first frame needs.
abstract final class StartKeys {
  static const nodeId = 'node.id';
  static const calendarView = 'calendar.view';
  static const perfTier = 'perf.tier';

  /// Device-local privacy request (FR-DSP-01): pictures+clock only until a
  /// grown-up enters a PIN. Never synced.
  static const privacy = 'device.privacy';
}

/// What the app reads from its replica before the first frame (SPEC §12.8).
/// Every query is a round trip to the database's worker, so all the keys come
/// in one, and the rest is asked for together.
class DeviceStart {
  const DeviceStart._({required this.nodeId, required this.clock, required this.session, required this.privacy, this.household, this.calendarView, this.perfTier});

  final String nodeId;
  final HlcClock clock;
  final Session session;

  /// Whether privacy mode was requested before the last stop/reload
  /// (FR-DSP-01). Loaded before the first frame so a reload cannot expose the
  /// family UI; cleared only by exitPrivacy after the grown-up PIN.
  final bool privacy;

  /// So that the first frame uses the household's time zone.
  final Household? household;
  final String? calendarView;

  /// The performance tier this device settled on last time.
  final String? perfTier;

  static Future<DeviceStart> read(DearthDb db, SessionStore sessions) async {
    final kv = await db.kvGetAll([StartKeys.nodeId, StartKeys.calendarView, StartKeys.perfTier, StartKeys.privacy, ...SessionStore.kvKeys]);
    var nodeId = kv[StartKeys.nodeId];
    if (nodeId == null) {
      nodeId = 'd${randomCode(10).toLowerCase()}';
      await db.kvSet(StartKeys.nodeId, nodeId);
    }
    final (clock, session, household) = await (
      SyncStore(db).openClock(nodeId),
      sessions.load(kv: kv),
      (db.select(db.households)..where((h) => h.id.equals(Ids.household))).getSingleOrNull(),
    ).wait;
    final privacy = parseStoredPrivacy(kv[StartKeys.privacy]);
    return DeviceStart._(
      nodeId: nodeId,
      clock: clock,
      session: session,
      privacy: privacy,
      household: household,
      calendarView: kv[StartKeys.calendarView],
      perfTier: kv[StartKeys.perfTier],
    );
  }
}

/// A missing privacy key means off; any stored request other than an explicit
/// false fails closed into privacy mode so a corrupt/old value cannot expose
/// the family UI.
bool parseStoredPrivacy(String? raw) => raw != null && raw != 'false';
