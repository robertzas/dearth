import 'dart:convert';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../backups.dart';
import '../blobs.dart';
import '../integrations.dart';
import '../kernel.dart';
import '../storage.dart';
import 'scheduler.dart';

final _log = Logger('jobs');

/// Merged weather → `weather_reports/current` (SPEC §13.4).
class WeatherJob implements HubJob, StoppableJob {
  WeatherJob(this.integrations);
  final Integrations integrations;
  Duration _every = weatherRefresh(const {}, hasStation: false);
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

  @override
  String get id => 'weather';

  /// The household's choice (Settings → Household), read at every run.
  @override
  Duration nextDelay() => _every;

  @override
  Future<void> run() async {
    if (_stopping) return;
    final cfg = await integrations.weatherConfig();
    if (_stopping) return;
    if (cfg == null) {
      await integrations.report('weather', ok: false, message: 'Set the household location to get weather');
      return;
    }
    _every = weatherRefresh(await integrations.setting(SettingKeys.weatherRefresh), hasStation: cfg.hasStation);
    if (_stopping) return;
    final db = integrations.db;
    final prevRow = await (db.select(db.weatherReports)..where((t) => t.id.equals(Ids.weather))).getSingleOrNull();
    if (_stopping) return;
    final previous = WeatherReport.tryDecode(prevRow?.data);
    final source = integrations.weatherSource();
    final WeatherReport report;
    try {
      report = await source.fetch(cfg, previous: previous);
    } on Object catch (e) {
      if (_stopping) return;
      // Every source is down and there is no report to keep: Settings says why.
      await integrations.report('weather', ok: false, message: e is ProviderException ? e.message : '$e');
      rethrow;
    }
    if (_stopping) return;
    await integrations.kernel.upsert('weather_reports', Ids.weather, {'data': report.encode(), 'fetched_ms': report.fetchedMs});
    if (_stopping) return;
    final errors = source is WeatherService ? source.lastErrors : const <String, String>{};
    await integrations.report(
      'weather',
      ok: errors.isEmpty || report.current != null,
      message: errors.isEmpty ? 'Updated from ${report.sources.values.toSet().join(', ')}' : errors.entries.map((e) => '${e.key}: ${e.value}').join('; '),
      extra: {'sources': report.sources},
    );
  }
}

/// ICS subscriptions (SPEC §13.3): conditional fetch, deterministic upserts,
/// tombstones for events that disappeared from the feed. A feed that fails, in
/// any way, keeps its events, says why in its status, and stops no other.
class IcsJob implements HubJob, StoppableJob {
  IcsJob(this.integrations, this.jobs);
  final Integrations integrations;
  final JobStore jobs;
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

  /// How feeds are read. A feed last read another way is fetched whole and
  /// compared event by event once more, or its server's "not changed" would keep
  /// what the old way got wrong: 1 took UTF-8 for Latin-1 (no charset named).
  static const _reading = 2;

  @override
  String get id => 'ics';

  @override
  Duration nextDelay() => const Duration(minutes: 30);

  @override
  Future<void> run() async {
    if (_stopping) return;
    final db = integrations.db;
    final sources = await (db.select(db.calendarSources)..where((t) => t.kind.equals('ics') & t.enabled.equals(true) & t.deleted.equals(false))).get();
    final h = await integrations.household();
    final tz = h?.timezone ?? 'UTC';
    // Bounded concurrency and per-feed backoff (HUB-19): a slow or broken
    // feed no longer holds up the rest or gets hammered every 30 minutes.
    for (var i = 0; i < sources.length; i += 3) {
      if (_stopping) break;
      await Future.wait([for (final s in sources.skip(i).take(3)) _syncSource(s, tz)]);
    }
  }

  Future<void> _syncSource(CalendarSource s, String tz) async {
    if (_stopping || s.url == null || s.url!.isEmpty) return;
    final stateId = 'ics:${s.id}';
    final state = await jobs.data(stateId);
    final now = DateTime.now().millisecondsSinceEpoch;
    final nextTry = (state['nextTryMs'] as num?)?.toInt() ?? 0;
    if (now < nextTry) return;
    final last = (state['fetchedMs'] as num?)?.toInt() ?? 0;
    if (now - last < const Duration(hours: 6).inMilliseconds && state['force'] != true && s.lastSyncMs != null) return;
    try {
      final url = s.url!.replaceFirst(RegExp('^webcal://', caseSensitive: false), 'https://');
      final uri = Uri.tryParse(url);
      // Defense in depth behind the hubFields ACL: never fetch a file:// or
      // other non-web scheme a legacy row or internal writer left behind (H1).
      if (uri == null || uri.host.isEmpty || (uri.scheme != 'http' && uri.scheme != 'https')) throw ProviderException('ics', 'This link isn’t a web address');
      final sameReading = state['reading'] == _reading;
      final res = await integrations.fetcher.send('ics', 'GET', uri, timeout: Fetcher.downloadTimeout, headers: {
        'Accept': 'text/calendar, */*',
        if (sameReading && state['etag'] is String) 'If-None-Match': state['etag']! as String,
      });
      if (_stopping) return;
      final text = _feedText(res.bodyBytes, res.headers['content-type']);
      // A sign-in or "moved" page: read as a calendar it has no events, and
      // every one there is would go.
      if (!text.contains('BEGIN:VCALENDAR')) throw ProviderException('ics', 'The link opens something that isn’t a calendar');
      if (_stopping) return;
      final drafts = parseIcs(text, defaultTz: tz);
      final n = await importDrafts(integrations.kernel, s.id, drafts, trustStamps: sameReading, shouldStop: () => _stopping);
      if (_stopping) return;
      final okState = Map<String, Object?>.from(state)
        ..remove('failures')
        ..remove('nextTryMs')
        ..addAll({'etag': res.headers['etag'], 'fetchedMs': DateTime.now().millisecondsSinceEpoch, 'reading': _reading});
      await jobs.write(stateId, data: okState);
      await integrations.kernel.upsert('calendar_sources', s.id, {'status': 'ok · $n events', 'last_sync_ms': DateTime.now().millisecondsSinceEpoch});
    } on Object catch (e) {
      if (_stopping) return;
      if (e is ProviderException && e.status == 304) {
        final okState = Map<String, Object?>.from(state)
          ..remove('failures')
          ..remove('nextTryMs')
          ..addAll({'fetchedMs': DateTime.now().millisecondsSinceEpoch});
        await jobs.write(stateId, data: okState);
        // Back after an error, with nothing new.
        if (!(s.status ?? '').startsWith('ok')) await integrations.kernel.upsertChanged('calendar_sources', s.id, {'status': 'ok · ${await _eventCount(s.id)} events'});
        return;
      }
      final failures = ((state['failures'] as num?)?.toInt() ?? 0) + 1;
      final backoff = math.min(15 << math.min(failures - 1, 5), 360); // 15 min … 6 h
      await jobs.write(stateId, data: {...state, 'failures': failures, 'nextTryMs': DateTime.now().millisecondsSinceEpoch + Duration(minutes: backoff).inMilliseconds});
      final problem = _icsError(e);
      _log.warning('ICS ${s.name} failed (try $failures, next in $backoff min): $problem');
      await integrations.kernel.upsertChanged('calendar_sources', s.id, {'status': 'error · $problem'});
    }
  }

  /// The events of [source] as [importDrafts] counts them.
  Future<int> _eventCount(String source) async {
    final db = integrations.db;
    final rows = await (db.select(db.events)..where((t) => t.remoteSourceId.equals(source) & t.remoteId.isNotNull() & t.deleted.equals(false))).get();
    return rows.where((e) => e.status != 'cancelled').length;
  }
}

/// A feed error safe for synced status and logs: HTTP failures keep only the
/// status, and any URL in another error loses its path/query tokens (feeds
/// often carry secrets there).
String _icsError(Object e) {
  if (e is ProviderException) {
    if (e.status != null) return 'HTTP ${e.status}';
    return _redactIcsError(e.message);
  }
  return _redactIcsError('$e');
}

String _redactIcsError(String text) => text
    .replaceAllMapped(RegExp(r'https?://[^\s<>]+', caseSensitive: false), (m) {
      final uri = Uri.tryParse(m[0]!);
      return uri == null || uri.host.isEmpty ? '[link]' : '${uri.scheme}://${uri.host}';
    })
    .replaceAllMapped(RegExp(r'\b[a-z0-9-]+(?:\.[a-z0-9-]+)+/[^\s<>]+', caseSensitive: false), (m) => m[0]!.split('/').first)
    .replaceAll(RegExp(r'[?#][^\s<>]*'), '');

/// A feed's text: UTF-8 (RFC 5545 §3.1.4) unless the server names another
/// charset, and Latin-1 when the bytes aren't what they should be.
String _feedText(List<int> bytes, String? contentType) {
  final named = RegExp(r'charset\s*=\s*"?([^\s;"]+)', caseSensitive: false).firstMatch(contentType ?? '')?[1];
  try {
    return (Encoding.getByName(named) ?? utf8).decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}

/// Upserts drafts for a source and tombstones rows that vanished. Returns the
/// number of live events. Device annotations (people, icon) survive because
/// drafts never carry those fields. Rows in [keep] are never tombstoned. An
/// event with the stamp its row has is taken as unchanged, unless [trustStamps]
/// is false: then its fields are compared.
Future<int> importDrafts(HubKernel kernel, String sourceId, List<RemoteEvent> drafts, {bool tombstoneMissing = true, bool trustStamps = true, Set<String> keep = const {}, bool Function()? shouldStop}) async {
  await kernel.writeBuilt(() async {
    if (shouldStop?.call() ?? false) return const [];
    final ops = await draftOps(kernel, sourceId, drafts, tombstoneMissing: tombstoneMissing, trustStamps: trustStamps, keep: keep);
    return [
      for (var i = 0; i < ops.length; i += 500)
        if (!(shouldStop?.call() ?? false)) ops.sublist(i, math.min(i + 500, ops.length)),
    ];
  });
  return drafts.where((d) => !d.isCancelled).length;
}

/// The ops [importDrafts] would write for [drafts], without writing them, so
/// a caller can build them inside the transaction that writes them.
Future<List<Op>> draftOps(HubKernel kernel, String sourceId, List<RemoteEvent> drafts, {bool tombstoneMissing = true, bool trustStamps = true, Set<String> keep = const {}}) async {
  final db = kernel.db;
  // By where the event is, not by the calendar the wall gave it: one on its way
  // to another calendar is still here, and one that has left isn't.
  final existing = await (db.select(db.events)..where((t) => t.remoteSourceId.equals(sourceId) & t.remoteId.isNotNull())).get();
  final byRemote = {for (final e in existing) e.remoteId!: e};
  final series = {...byRemote.keys, for (final d in drafts) if (!d.isCancelled && d.recurringRemoteId == null) d.remoteId};
  final ops = <Op>[];
  final seen = <String>{};
  final written = <String>{};
  for (final d in drafts) {
    final row = byRemote[d.remoteId];
    final id = row?.id ?? RemoteEvent.localId(sourceId, d.remoteId);
    seen.add(id);
    if (trustStamps && row != null && !row.deleted && row.updatedMs != null && row.updatedMs == d.updatedMs && row.etag == d.etag && (d.isCancelledDay || d.reminders == null || d.reminders == row.reminders)) continue;
    // A series that moved to another calendar leaves its changed days behind,
    // cancelled: they must not cancel those days where it is now.
    if (d.isCancelled && (d.recurringRemoteId == null || (row == null && !series.contains(d.recurringRemoteId)))) {
      if (row != null && !row.deleted) ops.add(kernel.mutator.makeOp('events', id, const {}, kind: OpKind.delete));
      continue;
    }
    final op = kernel.mutator.makeOp('events', id, {
      ...d.toFields(sourceId),
      // A series made on a display keeps its own row id: link to that.
      if (d.recurringRemoteId case final parent?) 'recurring_parent_id': byRemote[parent]?.id ?? RemoteEvent.localId(sourceId, parent),
    });
    // Unless the feed lists the event twice and the first one is being written:
    // the last one counts.
    if (row != null && !written.contains(id) && _onlyRestamped(row, op)) continue;
    written.add(id);
    ops.add(op);
  }
  if (tombstoneMissing) {
    for (final e in existing) {
      if (!e.deleted && !seen.contains(e.id) && !keep.contains(e.id)) ops.add(kernel.mutator.makeOp('events', e.id, const {}, kind: OpKind.delete));
    }
  }
  return ops;
}

/// Whether [op] brings [row] nothing but a new `updated_ms`. Many feeds have no
/// `LAST-MODIFIED` and stamp every event with the time of the download
/// (`DTSTAMP`): writing that would send the whole feed to every display each
/// time it is fetched.
bool _onlyRestamped(Event row, Op op) {
  final stored = row.toColumns(false);
  return op.fields.entries.every((f) => f.key == 'updated_ms' || (stored[f.key]! as Variable).value == f.value);
}

/// The nightly work at 03:30 household time (SPEC §14.3): backup (with its
/// off-box copy and weekly test restore), op-log compaction and blob garbage
/// collection. It also runs at start when last night's was missed, so a Hub
/// that restarts more often than daily (updates) still backs up: the old
/// "every 24 h from start, skip the first" never did.
class MaintenanceJob implements HubJob, StoppableJob {
  MaintenanceJob(this.kernel, this.blobs, this.backups, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final HubKernel kernel;
  final BlobStore blobs;
  final HubBackups backups;
  final DateTime Function() _clock;
  String? _zone;
  int _failedRetries = 0;
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

  static const hour = 3, minute = 30;

  @override
  String get id => 'maintenance';

  @override
  Duration nextDelay() {
    if (_failedRetries > 0) {
      // Back off from 1 h up to 6 h before retrying a failed backup/copy,
      // instead of waiting another full day (OPS-2).
      final hours = 1 << (_failedRetries.clamp(1, 3) - 1);
      return Duration(hours: hours);
    }
    return untilNext(HouseholdTime.named(_zone, clock: _clock));
  }

  /// Time until the next 03:30 on the household's clock (at least a minute).
  static Duration untilNext(HouseholdTime time) {
    final now = time.nowMs();
    final today = time.today();
    var at = time.msAt(today, hour, minute);
    if (at <= now + 60000) at = time.msAt(today.addDays(1), hour, minute);
    return Duration(milliseconds: at - now);
  }

  @override
  Future<void> run() async {
    if (_stopping) return;
    _zone = (await (kernel.db.select(kernel.db.households)..where((t) => t.id.equals(Ids.household))).getSingleOrNull())?.timezone;
    if (_stopping) return;
    Object? failed;
    // Read due state before the run: after a successful nightly the file is
    // fresh, and a copy/restore failure has its own pending retry state (OPS-2).
    final due = await backups.dueNow;
    // Cleanup/compaction/GC/pairing expiry run on every maintenance pass,
    // independent of whether a backup is due (HUB-12): a catch-up backup at
    // 10:00 must not postpone them until the day after next 03:30.
    if (_stopping) return;
    if (due) {
      try {
        await backups.nightly(shouldStop: () => _stopping);
      } on Object catch (e) {
        failed = e;
      }
    }
    if (_stopping) {
      // Preserve the persisted pending copy/restore state and the retry
      // backoff: the next start retries instead of counting this as success.
      return;
    }
    final dropped = await _compactInBatches(kernel);
    if (_stopping) return;
    final removed = await blobs.garbageCollect(const {}, referenceScan: () => referencedBlobs(kernel.db), shouldStop: () => _stopping);
    if (_stopping) return;
    final pairings = await expirePairings(kernel.db);
    if (_stopping) return;
    _log.info('Maintenance: backup ${!due ? 'not due' : (failed == null ? 'done' : 'failed')}, compacted $dropped ops, removed $removed blobs and $pairings old pairing codes');
    if (failed != null) {
      _failedRetries++;
      throw StateError('Backup failed: $failed');
    }
    _failedRetries = 0;
  }

  /// Drops op-log entries older than 30 days in bounded batches so shutdown
  /// can interrupt between batches; partial compaction is safe (the next
  /// maintenance pass finishes it and devices far behind re-snapshot).
  Future<int> _compactInBatches(HubKernel kernel, {int keepDays = 30}) async {
    final cutoff = DateTime.now().subtract(Duration(days: keepDays)).millisecondsSinceEpoch;
    const batch = 500;
    var dropped = 0;
    while (!_stopping) {
      final n = await kernel.db.customUpdate(
        'DELETE FROM op_log WHERE seq IN (SELECT seq FROM op_log WHERE received_ms < ? ORDER BY seq LIMIT $batch)',
        variables: [Variable<int>(cutoff)],
        updates: {kernel.db.opLog},
        updateKind: UpdateKind.delete,
      );
      dropped += n;
      if (n < batch) break;
    }
    return dropped;
  }
}

/// Deletes pairing codes a day past their expiry (Hub-local auth rows, not
/// synced): every unauthenticated pairing request adds one.
Future<int> expirePairings(DearthDb db, {int? nowMs}) {
  final cutoff = (nowMs ?? DateTime.now().millisecondsSinceEpoch) - const Duration(days: 1).inMilliseconds;
  return (db.delete(db.pairings)..where((t) => t.expiresMs.isSmallerThanValue(cutoff))).go();
}

/// Every blob sha referenced by synced rows. JSON references count by their
/// sha: compared raw, a face crop's photo looked unreferenced and the
/// clean-up removed it a week later.
///
/// Deleted rows count too (Undo, or a device that was away, can bring one
/// back), except photos: their source still has them, and a removed album
/// would keep its pictures forever.
Future<Set<String>> referencedBlobs(DearthDb db) async {
  final refs = <String>{};
  Future<void> col(String table, String column, {bool live = false}) async {
    final rows = await db.customSelect('SELECT "$column" AS v FROM "$table" WHERE "$column" IS NOT NULL${live ? ' AND deleted = 0' : ''}').get();
    for (final r in rows) {
      final sha = blobSha(r.read<String>('v'));
      if (sha != null) refs.add(sha);
    }
  }

  await col('photo_items', 'blob_ref', live: true);
  await col('photo_items', 'thumb_blob', live: true);
  await col('profiles', 'avatar_blob');
  await col('recipes', 'image_blob');
  await col('chores', 'photo_blob');
  await col('chores', 'voice_blob');
  await col('notes', 'blob_ref');
  await col('artworks', 'blob_ref');
  await col('music_tiles', 'art_blob');
  await col('routines', 'cover_blob');
  final files = await db.customSelect("SELECT ref FROM music_tiles WHERE source = 'file'").get();
  refs.addAll(files.map((r) => blobSha(r.read<String>('ref'))).nonNulls);
  final routines = await db.select(db.routines).get();
  for (final r in routines) {
    for (final s in decodeSteps(r.steps)) {
      if (blobSha(s.voiceBlob) case final sha?) refs.add(sha);
    }
  }
  // Shown by their web address: a display keeps its own copy and may not ask
  // again for months, and by then the site may have dropped the picture.
  final links = <String>{};
  void link(String? url) {
    // As `/api/img` files it.
    if (url != null && Uri.tryParse(url) != null) links.add('${Uri.parse(url)}');
  }

  for (final r in await db.customSelect('SELECT source, source_id, image_url FROM recipes WHERE deleted = 0').get()) {
    link(r.read<String?>('image_url') ?? (r.read<String>('source') == 'catalog' ? catalogPhotoUrl(r.read<String?>('source_id')) : null));
  }
  for (final r in await db.customSelect('SELECT art_url FROM music_tiles WHERE deleted = 0').get()) {
    link(r.read<String?>('art_url'));
  }
  for (final o in await db.select(db.blobOrigins).get()) {
    if (links.contains(o.origin)) refs.add(o.sha);
  }
  return refs;
}

