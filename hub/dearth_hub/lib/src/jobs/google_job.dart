import 'dart:async';
import 'dart:convert';

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_integrations/dearth_integrations.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';

import '../integrations.dart';
import '../kernel.dart';
import '../storage.dart';
import 'basic_jobs.dart';
import 'google_outbox.dart';
import 'scheduler.dart';

final _log = Logger('google');

/// Test hook run after the outbox pending snapshot and before a pull reads rows
/// or imports drafts: lets tests interleave a device edit with a pull
/// (FR-CAL-03/H2).
FutureOr<void> Function(String sourceId)? debugGoogleBeforeImport;

/// Two-way Google Calendar sync (SPEC §13.2).
///
/// Order matters: device edits are pushed first, then remote changes are
/// pulled, and rows with pending local edits are never overwritten by stale
/// remote data in between. An edit waits in the [GoogleOutbox] until Google
/// has it.
class GoogleCalendarJob implements HubJob, StoppableJob {
  GoogleCalendarJob(this.integrations, this.jobs, {this.onTrigger}) {
    integrations.kernel.addListener(_onOps);
  }

  final Integrations integrations;
  final JobStore jobs;

  /// Asks the scheduler to run this job soon.
  final void Function()? onTrigger;
  late final GoogleOutbox _outbox = GoogleOutbox(kernel, jobs);

  /// Runs in a row that left something waiting.
  int _failedRuns = 0;
  bool _stopping = false;

  @override
  void requestStop() => _stopping = true;

  /// Bumped when inbound mapping gains a field, so every calendar does one
  /// full resync and existing rows pick it up (2: reminders).
  static const _mappingVersion = 2;

  HubKernel get kernel => integrations.kernel;

  @override
  String get id => 'google-calendar';

  @override
  Duration nextDelay() => Duration(minutes: switch (_failedRuns) { 0 => 10, 1 => 1, 2 => 2, 3 => 4, 4 => 8, _ => 10 });

  void _onOps(List<SeqOp> ops, DeviceIdentity origin) {
    if (origin.deviceId == DeviceIdentity.hub.deviceId) return;
    var touched = false;
    for (final o in ops) {
      if (o.op.table == 'events') {
        touched = true; // the outbox reads it from the op log
      } else if (o.op.table == 'calendar_sources' && o.op.fields.containsKey('enabled')) {
        touched = true;
      }
    }
    if (touched) onTrigger?.call();
  }

  /// Push-notification webhook (verified by channel token).
  Future<bool> webhook({required String channelId, required String token}) async {
    final sources = await _googleSources();
    for (final s in sources) {
      final st = await jobs.data('gcal:${s.id}');
      if (st['channelId'] == channelId) {
        if (st['channelToken'] != token) return false;
        onTrigger?.call();
        return true;
      }
    }
    return false;
  }

  Future<List<CalendarSource>> _googleSources() {
    final db = kernel.db;
    return (db.select(db.calendarSources)..where((t) => t.kind.equals('google') & t.deleted.equals(false))).get();
  }

  @override
  Future<void> run() async {
    if (_stopping) return;
    await _outbox.collect();
    if (_stopping) return;
    final tz = (await integrations.household())?.timezone ?? 'UTC';
    final stuck = _stopping ? null : await _push(tz);
    _failedRuns = stuck == null ? 0 : _failedRuns + 1;
    await _outbox.save();
    if (_stopping) return;
    if (_outbox.isEmpty && (await integrations.googleAccounts()).isEmpty) return;
    final sources = (await _googleSources()).where((s) => s.enabled).toList();
    var ok = true;
    String? message;
    for (final s in sources) {
      if (_stopping) break;
      try {
        await _pull(s, tz);
        if (_stopping) break;
        await _ensureChannel(s, tz);
      } on ProviderException catch (e) {
        ok = false;
        message = e.isAuth ? 'Reconnect Google (${s.accountId})' : (e.isForbidden ? 'Google refused: ${e.message}' : e.message);
        await kernel.upsertChanged('calendar_sources', s.id, {'status': 'error · ${e.isAuth ? 'reconnect needed' : e.message}'});
      } on Object catch (e, st) {
        // One malformed event or unexpected failure must not abort the other
        // calendars or leave status stale (HUB-10).
        ok = false;
        message = 'Google Calendar sync failed: $e';
        _log.warning('Google Calendar sync of ${s.name} failed', e, st);
        await kernel.upsertChanged('calendar_sources', s.id, {'status': 'error · $e'});
      }
    }
    await _outbox.save();
    if (_stopping) return;
    await integrations.report(
      'google',
      ok: ok && stuck == null,
      message: message ?? stuck ?? 'Synced ${sources.length} calendar(s)',
      extra: {
        'waiting': _outbox.waiting.length,
        'waitingFor': ?stuck,
        'refused': [for (final MapEntry(:key, :value) in _outbox.refused.entries.take(20)) {'id': key, ...value}],
      },
    );
  }

  GoogleCalendarApi _api(String accountId, String tz) =>
      GoogleCalendarApi(integrations.fetcher, () => integrations.googleAccessToken(accountId), defaultTz: tz);

  // ─────────────────────────────── Inbound ─────────────────────────────────

  Future<void> _pull(CalendarSource s, String tz) async {
    final api = _api(s.accountId!, tz);
    final stateId = 'gcal:${s.id}';
    final state = await jobs.data(stateId);
    var syncToken = state['mapping'] == _mappingVersion ? state['syncToken'] as String? : null;
    final drafts = <RemoteEvent>[];
    String? next;
    var full = syncToken == null;
    final timeMinMs = integrations.fetcher.nowMs(GoogleCalendarApi.provider) - const Duration(days: 365).inMilliseconds;
    while (true) {
      try {
        String? page;
        do {
          final res = await api.listEvents(
            s.remoteId!,
            syncToken: full ? null : syncToken,
            pageToken: page,
            timeMinMs: full ? timeMinMs : null,
          );
          if (_stopping) return;
          drafts.addAll(res.events);
          page = res.nextPageToken;
          next = res.nextSyncToken ?? next;
          if (_stopping) return;
        } while (page != null);
        break;
      } on SyncTokenExpired {
        _log.info('Sync token expired for ${s.name}; full resync');
        full = true;
        syncToken = null;
        drafts.clear();
      }
    }
    await _outbox.collect(); // edits made while Google answered
    if (_stopping) return;
    final pending = _outbox.waiting.keys.toSet();
    final hook = debugGoogleBeforeImport;
    if (hook != null) await hook(s.id);
    if (_stopping) return;
    final db = kernel.db;
    final rows = {
      for (final e in await (db.select(db.events)..where((t) => t.remoteSourceId.equals(s.id) & t.remoteId.isNotNull())).get()) e.remoteId!: e,
    };
    // A new event can be in Google before its row knows: the answer to the
    // insert got lost. It is still pending, under the id it was given.
    final inserting = {for (final id in pending) googleEventId(s.id, id)};
    final instances = {
      for (final e in await (db.select(db.events)..where((t) => t.id.isIn(pending) & t.remoteId.isNull() & t.recurringParentId.isNotNull())).get())
        (e.recurringParentId, e.originalStartMs ?? e.startMs),
    };
    bool isPending(RemoteEvent d) =>
        pending.contains(rows[d.remoteId]?.id ?? RemoteEvent.localId(s.id, d.remoteId)) ||
        inserting.contains(d.remoteId) ||
        (d.recurringRemoteId != null && instances.contains((rows[d.recurringRemoteId]?.id, d.originalStartMs)));
    var apply = [for (final d in drafts) if (!isPending(d)) _keepWallOnly(d, rows[d.remoteId])];
    // A full sync's 365-day window must not tombstone recurring masters that
    // started before it: their old series still owns future days (HUB-10).
    final oldMasters = full
        ? {
            for (final e in await (db.select(db.events)
                  ..where((t) => t.remoteSourceId.equals(s.id) & t.rrule.isNotNull() & t.startMs.isSmallerThanValue(timeMinMs)))
                .get())
              e.id,
          }
        : const <String>{};
    await kernel.writeBuilt(() async {
      // Device edits accepted after the snapshot above must stay on the wall
      // and go up on the next push, so re-collect inside the write transaction:
      // an op cannot slip between this check and the imported drafts (H2).
      await _outbox.collect();
      final livePending = _outbox.waiting.keys.toSet();
      final liveInserting = {for (final id in livePending) googleEventId(s.id, id)};
      bool liveIsPending(RemoteEvent d) =>
          livePending.contains(rows[d.remoteId]?.id ?? RemoteEvent.localId(s.id, d.remoteId)) ||
          liveInserting.contains(d.remoteId) ||
          (d.recurringRemoteId != null && instances.contains((rows[d.recurringRemoteId]?.id, d.originalStartMs)));
      apply = [for (final d in drafts) if (!liveIsPending(d)) _keepWallOnly(d, rows[d.remoteId])];
      return [await draftOps(kernel, s.id, apply, tombstoneMissing: full, keep: {...livePending, ...oldMasters})];
    });
    final n = apply.where((d) => !d.isCancelled).length;
    if (_stopping) return;
    // Google's newer copy replaced an edit it had refused: nothing to fix.
    final replaced = {for (final d in apply) if (rows[d.remoteId] case final row? when row.etag != d.etag) row.id};
    _outbox.forgetRefusals((id, _) => replaced.contains(id));
    await jobs.write(stateId, data: {...state, 'syncToken': next ?? syncToken, 'mapping': _mappingVersion});
    await kernel.upsertChanged('calendar_sources', s.id, {'status': full ? 'ok · $n events' : 'ok'});
  }

  /// All-day "Morning of" has no Google form, so it never went up; keep it
  /// on the row when Google's copy comes back.
  RemoteEvent _keepWallOnly(RemoteEvent d, Event? row) {
    if (row == null || !d.allDay || d.reminders == null || followsCalendarReminders(d.reminders)) return d;
    final local = wallOnlyReminders(row.reminders, allDay: true);
    if (local.isEmpty) return d;
    return d.withReminders(jsonEncode(({...decodeReminders(d.reminders), ...local}.toList()..sort())));
  }

  // ─────────────────────────────── Outbound ────────────────────────────────

  /// Sends the waiting edits up. One leaves the outbox when Google has it, or
  /// refuses it; through anything else (no internet, sign-in, a Google
  /// outage) it stays for the next run. Returns what is in the way.
  Future<String?> _push(String tz) async {
    final waiting = _outbox.waiting;
    if (_outbox.isEmpty) return null;
    final db = kernel.db;
    final sources = {for (final s in await _googleSources()) s.id: s};
    _outbox.forgetRefusals((_, why) => !sources.containsKey(why['source']));
    await _splitOffMovedDays(sources);
    CalendarSource? writable(String? id) => switch (sources[id]) {
          final s? when s.writable && s.remoteId != null && s.accountId != null => s,
          _ => null,
        };
    final rows = {for (final e in await (db.select(db.events)..where((t) => t.id.isIn(waiting.keys))).get()) e.id: e};
    // An edit Google keeps failing on goes behind the others, so it can't hold
    // them up. Then series before their exceptions: an instance needs its
    // master's id.
    final ids = waiting.keys.toList()
      ..sort((a, b) {
        final tries = waiting[a]!.tries - waiting[b]!.tries;
        return tries != 0 ? tries : (rows[a]?.recurringParentId == null ? 0 : 1) - (rows[b]?.recurringParentId == null ? 0 : 1);
      });
    String? stuck;
    final unreachable = <String>{};
    for (var i = 0; i < ids.length; i++) {
      if (_stopping) break;
      final id = ids[i];
      var row = await _event(id); // a series sent before it may have changed it
      final home = row?.remoteId == null ? null : writable(row!.remoteSourceId); // where Google has it
      final to = row != null && row.deleted && home != null ? home : writable(row?.sourceId);
      if (row == null || (to == null && home == null)) {
        _outbox.done(id); // not Google's
        continue;
      }
      if (unreachable.contains(to?.accountId) || unreachable.contains(home?.accountId)) continue;
      var s = to ?? home!; // the calendar being asked
      try {
        if (!row.deleted && row.remoteId != null && row.remoteSourceId != row.sourceId) {
          if (row.recurringParentId != null) {
            _outbox.failed(id); // it moves with its series
            continue;
          }
          s = home ?? s;
          final days = await _leave(home, to, row, tz);
          ids.addAll([for (final d in days) if (!ids.skip(i + 1).contains(d)) d]);
          s = to ?? s;
          row = (await _event(id))!;
          if (writable(row.sourceId)?.id != to?.id) continue; // moved again meanwhile: the next run's
        }
        if (to == null || await _send(_api(to.accountId!, tz), to, row, waiting[id]!, tz)) {
          _outbox.done(id);
        } else {
          _outbox.failed(id); // its series isn't on Google yet
        }
      } on ProviderException catch (e) {
        if (_refusal(e) case final reason?) {
          _log.warning('Google refused ${row!.title}: $e ${e.body ?? ''}');
          _outbox.refuse(id, {'title': row.title, 'calendar': s.name, 'source': s.id, 'reason': reason});
        } else {
          _log.info('${row!.title} waits for Google: $e');
          _outbox.failed(id);
          unreachable.add(s.accountId!); // the rest would fail the same way, 20 s each
          stuck ??= switch (e.status) {
            401 => 'Reconnect Google (${s.accountId})',
            null => 'Google can’t be reached',
            final status => 'Google isn’t taking changes right now (HTTP $status)',
          };
        }
      } on Object catch (e, st) {
        _log.severe('Pushing ${row!.title} failed: $e', e, st);
        _outbox.failed(id);
        stuck ??= 'An event couldn’t be sent; the Hub’s log says why';
      }
    }
    return stuck;
  }

  Future<Event?> _event(String id) => (kernel.db.select(kernel.db.events)..where((t) => t.id.equals(id))).getSingleOrNull();

  static const _notInGoogle = <String, Object?>{'remote_id': null, 'remote_source_id': null, 'etag': null, 'updated_ms': null};

  /// "This event" of a series given another calendar than the series has.
  /// Google keeps all days of a series in one calendar, so that day becomes an
  /// event of its own, and is cancelled in the series.
  Future<void> _splitOffMovedDays(Map<String, CalendarSource> sources) async {
    final db = kernel.db;
    final days = await (db.select(db.events)
          ..where((t) => t.id.isIn(_outbox.waiting.keys) & t.recurringParentId.isNotNull() & t.deleted.equals(false) & t.status.equals('cancelled').not()))
        .get();
    final masters = {for (final e in await (db.select(db.events)..where((t) => t.id.isIn({for (final d in days) d.recurringParentId!}))).get()) e.id: e};
    final ops = <Op>[];
    for (final d in days) {
      final m = masters[d.recurringParentId];
      if (m == null || m.deleted || d.sourceId == m.sourceId) continue;
      if (m.remoteId != null && d.sourceId == m.remoteSourceId) continue; // the series is the one that moves: [_leave] takes the day along
      if (!sources.containsKey(d.sourceId) && !sources.containsKey(m.sourceId)) continue; // neither is Google's
      final original = d.originalStartMs ?? d.startMs;
      ops
        ..add(kernel.mutator.makeOp('events', stableId('event_moved_day', [m.id, original]), {
          'source_id': m.sourceId,
          'recurring_parent_id': m.id,
          'original_start_ms': original,
          'title': m.title,
          'all_day': m.allDay,
          'start_ms': original,
          'end_ms': original + m.endMs - m.startMs,
          'status': 'cancelled',
          'deleted': false,
        }))
        ..add(kernel.mutator.makeOp('events', d.id, {'recurring_parent_id': null, 'original_start_ms': null, ..._notInGoogle}));
    }
    if (ops.isEmpty) return;
    await kernel.write(ops);
    await _outbox.collect(); // the cancelled days
  }

  /// Takes an event out of [home], the calendar it is in, when the wall gave it
  /// another one; [to] is null for one that isn't Google's. Google moves it
  /// within an account, guests and all. Otherwise it is deleted there and
  /// [_send] makes it anew in [to]: its row holds it until then. A series takes
  /// its changed days along; those that have to go up again are returned.
  Future<List<String>> _leave(CalendarSource? home, CalendarSource? to, Event row, String tz) async {
    final db = kernel.db;
    RemoteEvent? moved;
    var newer = const <String, Object?>{};
    if (home != null) {
      final api = _api(home.accountId!, tz);
      final old = await api.get(home.remoteId!, row.remoteId!);
      // Gone can be our own doing (the answer to an earlier try got lost), so
      // unlike in [_resolveConflict] it never deletes the event.
      final gone = old == null || old.isCancelled;
      if (!gone && row.etag != null && old.etag != row.etag && (old.updatedMs ?? 0) > _editedMs(row)) {
        newer = old.toFields(home.id)..remove('source_id'); // changed on a phone since: that, in the wall's calendar
      }
      if (to != null && to.accountId == home.accountId) {
        try {
          moved = gone ? await api.get(to.remoteId!, row.remoteId!) : await api.move(home.remoteId!, row.remoteId!, to.remoteId!);
          if (moved?.isCancelled ?? false) moved = null;
        } on ProviderException catch (e) {
          if (_refusal(e) == null && e.status != 409) rethrow;
        }
      }
      if (moved == null && !gone) await api.delete(home.remoteId!, row.remoteId!);
    }
    final days = await (db.select(db.events)..where((t) => t.recurringParentId.equals(row.id))).get();
    await kernel.write([
      kernel.mutator.makeOp('events', row.id, {
        ...newer,
        if (moved == null) ..._notInGoogle else ...{'remote_id': moved.remoteId, 'remote_source_id': to!.id, 'etag': moved.etag, 'updated_ms': moved.updatedMs},
      }),
      for (final d in days)
        kernel.mutator.makeOp('events', d.id, {
          'source_id': d.sourceId == row.remoteSourceId ? row.sourceId : d.sourceId,
          if (moved == null || d.remoteId == null) ..._notInGoogle else ...{'remote_id': d.remoteId, 'remote_source_id': to!.id},
        }),
    ]);
    if (days.isEmpty || to == null) return const [];
    await _outbox.collect(); // the days without a Google id
    return [for (final d in days) if (!d.deleted && (moved == null || d.remoteId == null)) d.id];
  }

  /// Why Google won't take this one event, or null when trying again can
  /// help. A 403 is mostly about the account or its quota, and those pass.
  static String? _refusal(ProviderException e) {
    final body = e.body ?? '';
    return switch (e.status) {
      403 when body.contains('forbiddenForNonOrganizer') => 'only its organizer can change it',
      403 when body.contains('requiredAccessLevel') => 'this account can’t change that calendar',
      401 || 403 || 408 || 409 || 412 || 429 => null,
      404 || 410 => 'it isn’t in that calendar any more',
      final status? when status >= 400 && status < 500 => 'it doesn’t accept the event as it is',
      _ => null,
    };
  }

  /// Sends one edit; false while its series isn't on Google.
  Future<bool> _send(GoogleCalendarApi api, CalendarSource s, Event row, WaitingEdit edit, String tz) async {
    final cal = s.remoteId!;
    if (row.deleted) {
      if (!edit.deleted) return true;
      if (await _asInSeries(row, s, tz) case (final day, final series)?) {
        await _restoreDay(api, s, day, series, tz);
      } else if (row.remoteId != null) {
        try {
          await api.delete(cal, row.remoteId!, etag: row.etag);
        } on EtagConflict {
          await _resolveConflict(api, s, row, const {});
        }
      } else if (row.recurringParentId == null) {
        // Never went up, or its insert did and the answer got lost. (An
        // instance edit that never went up has nothing to undo.)
        await api.delete(cal, googleEventId(s.id, row.id));
      }
      return true;
    }
    if (row.recurringParentId != null && (row.remoteId == null || row.status == 'cancelled')) return _pushInstance(api, s, row, tz);
    if (row.remoteId == null) {
      final id = googleEventId(s.id, row.id);
      final body = googleBodyFromEvent(row, householdTz: tz, withReminders: true);
      RemoteEvent made;
      try {
        made = await api.insert(cal, {...body, 'id': id});
      } on ProviderException catch (e) {
        if (e.status != 409) rethrow;
        // An earlier try did arrive: only its answer got lost.
        made = await api.patch(cal, id, {...body, ..._withoutRepeat(row, await api.get(cal, id)), 'status': 'confirmed'});
      }
      await kernel.upsert('events', row.id, {'remote_id': made.remoteId, 'remote_source_id': s.id, 'etag': made.etag, 'updated_ms': made.updatedMs});
      return true;
    }
    // Email reminders aren't on the wall: fetch them to send them back. Nor
    // does the row say whether Google has a repeat the wall took away.
    final remote = edit.reminders || (edit.repeat && _single(row)) ? await api.get(cal, row.remoteId!) : null;
    final body = {
      ...googleBodyFromEvent(row, householdTz: tz, withReminders: edit.reminders, kept: remote?.keptReminders ?? const []),
      if (edit.repeat) ..._withoutRepeat(row, remote),
      if (row.recurringParentId != null) 'status': 'confirmed', // an instance brought back
    };
    await _patch(api, s, row, body);
    return true;
  }

  static bool _single(Event row) => row.recurringParentId == null && (row.rrule ?? '').isEmpty;

  /// "Never repeats", for an event that repeats in Google: a patch keeps what
  /// it doesn't name, and an empty list replaces the one there. A series of
  /// `RDATE`s alone has no rule on the wall either, and keeps its days.
  static Map<String, Object?> _withoutRepeat(Event row, RemoteEvent? remote) =>
      _single(row) && remote?.rrule != null ? const {'recurrence': <String>[]} : const {};

  Future<void> _patch(GoogleCalendarApi api, CalendarSource s, Event row, Map<String, Object?> body) async {
    try {
      final updated = await api.patch(s.remoteId!, row.remoteId!, body, etag: row.etag);
      await kernel.upsert('events', row.id, {'etag': updated.etag, 'updated_ms': updated.updatedMs});
    } on EtagConflict {
      await _resolveConflict(api, s, row, body);
    }
  }

  /// A deleted change to one day of a series, as the series has that day, and
  /// the series' own Google id. Null when Google never got the change, or the
  /// series is gone from [s] or has no such day any more.
  Future<(Event, String)?> _asInSeries(Event row, CalendarSource s, String tz) async {
    final original = row.originalStartMs;
    if (row.remoteId == null || row.recurringParentId == null || original == null) return null;
    final m = await _event(row.recurringParentId!);
    if (m == null || m.deleted || m.remoteId == null || m.remoteSourceId != s.id) return null;
    // A minute: the expander counts in whole seconds.
    final o = RecurrenceExpander(HouseholdTime.named(tz)).expand([m], fromMs: original, toMs: original + 60000).where((o) => o.startMs == original).firstOrNull;
    if (o == null) return null;
    final day = row.copyWith(
      title: m.title,
      icon: Value(m.icon),
      allDay: m.allDay,
      startMs: o.startMs,
      endMs: o.endMs,
      startDate: Value(o.startDate?.iso),
      endDate: Value(o.endDate?.iso),
      tz: Value(m.tz),
      rrule: const Value(null),
      location: Value(m.location),
      notes: Value(m.notes),
      countdown: m.countdown,
      reminders: m.reminders,
      profileIds: m.profileIds,
      status: 'confirmed',
      deleted: false,
    );
    return (day, m.remoteId!);
  }

  /// The wall dropped its change to one day of a series (Undo). Google can't
  /// forget a changed day, and deleting it there would cancel it: it gets back
  /// what the series says. The next pull brings it down as a changed day like
  /// any other; what Google doesn't know about it comes from the series here.
  Future<void> _restoreDay(GoogleCalendarApi api, CalendarSource s, Event day, String series, String tz) async {
    try {
      final kept = (await api.get(s.remoteId!, series))?.keptReminders ?? const <Map<String, Object?>>[];
      await _patch(api, s, day, {...googleBodyFromEvent(day, householdTz: tz, withReminders: true, kept: kept), 'status': 'confirmed'});
    } on ProviderException catch (e) {
      if (e.status != 404 && e.status != 410) rethrow;
      return; // deleted in Google meanwhile: the pull takes the series off the wall
    }
    await kernel.upsertChanged('events', day.id, {'icon': day.icon, 'profile_ids': day.profileIds, 'countdown': day.countdown, 'reminders': day.reminders});
  }

  /// "This event" of a series (SPEC §13.2): Google keeps one instance per
  /// original start under a derived id, so a wall edit patches that
  /// instance and a wall delete cancels it. False while the series itself
  /// hasn't reached Google.
  Future<bool> _pushInstance(GoogleCalendarApi api, CalendarSource s, Event row, String tz) async {
    final db = kernel.db;
    final master = await (db.select(db.events)..where((t) => t.id.equals(row.recurringParentId!))).getSingleOrNull();
    if (master == null || master.deleted) return true;
    if (master.remoteId == null) {
      // Not on its way either (its own edit was lost, before the outbox kept them).
      if (!_outbox.waiting.containsKey(master.id) && !_outbox.refused.containsKey(master.id)) {
        _outbox.add(master.id);
        onTrigger?.call();
      }
      return false;
    }
    final original = row.originalStartMs ?? row.startMs;
    final instanceId = row.remoteId ??
        googleInstanceId(master.remoteId!, originalStartMs: original, allDayDate: master.allDay ? HouseholdTime.named(master.tz ?? tz).dateOfMs(original).iso : null);
    if (row.status == 'cancelled') {
      await api.delete(s.remoteId!, instanceId);
      await kernel.upsert('events', row.id, {'remote_id': instanceId, 'remote_source_id': s.id});
      return true;
    }
    final updated = await api.patch(s.remoteId!, instanceId, {...googleBodyFromEvent(row, householdTz: tz, withReminders: true), 'status': 'confirmed'});
    await kernel.upsert('events', row.id, {'remote_id': instanceId, 'remote_source_id': s.id, 'etag': updated.etag, 'updated_ms': updated.updatedMs});
    return true;
  }

  /// Field-level LWW against the remote copy: whichever side changed last
  /// wins (SPEC §13.2). The device edit time is the newest field HLC. A
  /// delete is a change like any other, on either side.
  Future<void> _resolveConflict(GoogleCalendarApi api, CalendarSource s, Event row, Map<String, Object?> body) async {
    final remote = await api.get(s.remoteId!, row.remoteId!);
    if (remote == null) {
      if (row.deleted) return;
      throw ProviderException(GoogleCalendarApi.provider, 'The event is gone', status: 404);
    }
    final localMs = _editedMs(row);
    final gone = remote.isCancelled && remote.recurringRemoteId == null;
    if ((remote.updatedMs ?? 0) > localMs) {
      if (gone) {
        if (!row.deleted) await kernel.delete('events', row.id);
      } else {
        await kernel.upsert('events', row.id, {...remote.toFields(s.id), 'recurring_parent_id': row.recurringParentId});
      }
    } else if (row.deleted) {
      await api.delete(s.remoteId!, row.remoteId!);
    } else {
      final forced = await api.patch(s.remoteId!, row.remoteId!, {...body, if (gone) 'status': 'confirmed'});
      await kernel.upsert('events', row.id, {'etag': forced.etag, 'updated_ms': forced.updatedMs});
    }
  }

  /// When the row last changed: the newest of its fields' clocks.
  static int _editedMs(Event row) {
    final clocks = decodeClock(row.syncClock).values.map(Hlc.tryParse).whereType<Hlc>();
    return clocks.isEmpty ? 0 : clocks.map((h) => h.millis).reduce((a, b) => a > b ? a : b);
  }

  // ─────────────────────────── Family calendar ─────────────────────────────

  /// FR-CAL-04: a shared "Family" calendar in [account]'s Google, shared
  /// with [share] (they get Google's email to add it), made the default for
  /// new events. With [move], the Hub's own Family calendar hands its events
  /// over (they go up on the next push) and steps aside. Asking again
  /// returns the calendar already made.
  Future<Map<String, Object?>> createFamilyCalendar({required String account, List<String> share = const [], bool move = false}) async {
    final db = kernel.db;
    final setting = await integrations.setting(SettingKeys.calendarGoogleFamily);
    if (setting['source'] is String) {
      final existing = await (db.select(db.calendarSources)..where((t) => t.id.equals(setting['source']! as String))).getSingleOrNull();
      if (existing != null && !existing.deleted) return {'source': existing.id, 'account': existing.accountId, 'shared': setting['shared'] ?? const <String>[], 'failed': const <String>[], 'moved': 0};
    }
    final tz = (await integrations.household())?.timezone ?? 'UTC';
    final api = _api(account, tz);
    final remoteId = await api.createCalendar('Family', timeZone: tz, description: 'The family calendar on Dearth: events added on the wall land here.');
    final shared = <String>[], failed = <String>[];
    for (final raw in share) {
      final email = raw.trim().toLowerCase();
      if (email.isEmpty || email == account.toLowerCase() || shared.contains(email)) continue;
      try {
        await api.share(remoteId, email);
        shared.add(email);
      } on ProviderException catch (e) {
        _log.warning('Sharing the Family calendar with $email failed: $e');
        failed.add(email);
      }
    }

    final id = stableId('gcal', [account, remoteId]);
    final local = await (db.select(db.calendarSources)..where((t) => t.id.equals(Ids.familyCalendar))).getSingleOrNull();
    final others = await (db.select(db.calendarSources)..where((t) => t.isDefault.equals(true) & t.id.equals(id).not())).get();
    final moving = move ? await (db.select(db.events)..where((t) => t.sourceId.equals(Ids.familyCalendar) & t.deleted.equals(false))).get() : const <Event>[];
    final reminders = await integrations.setting(SettingKeys.calendarReminders);
    final m = kernel.mutator;
    Op put(String key, Object? value) => m.makeOp('settings', Ids.setting('household', key), {'scope': 'household', 'key': key, 'value': value});
    await kernel.write([
      m.makeOp('calendar_sources', id, {
        'kind': 'google',
        'account_id': account,
        'remote_id': remoteId,
        'name': 'Family',
        'color': local?.color ?? 0xFF5B5BD6,
        'default_profile_ids': local?.defaultProfileIds ?? '[]',
        'writable': true,
        'enabled': true,
        'is_default': true,
        'deleted': false,
      }),
      for (final o in others) m.makeOp('calendar_sources', o.id, {'is_default': false}),
      if (move && local != null) m.makeOp('calendar_sources', local.id, {'enabled': false, 'is_default': false}),
      for (final e in moving) m.makeOp('events', e.id, {'source_id': id}),
      put(SettingKeys.calendarGoogleFamily, {'source': id, 'account': account, 'shared': shared}),
      // New events in it start with the reminders the Hub's Family had.
      if (reminders[Ids.familyCalendar] case final List<Object?> leads) put(SettingKeys.calendarReminders, {...reminders, id: leads}),
    ]);
    onTrigger?.call();
    return {'source': id, 'account': account, 'shared': shared, 'failed': failed, 'moved': moving.length};
  }

  // ───────────────────────────── Push channels ─────────────────────────────

  Future<void> _ensureChannel(CalendarSource s, String tz) async {
    if (_stopping) return;
    final origin = integrations.publicOrigin;
    if (origin == null || !origin.startsWith('https://')) return;
    final stateId = 'gcal:${s.id}';
    final state = await jobs.data(stateId);
    final exp = (state['channelExpiration'] as num?)?.toInt() ?? 0;
    if (exp - DateTime.now().millisecondsSinceEpoch > const Duration(hours: 24).inMilliseconds) return;
    final api = _api(s.accountId!, tz);
    if (state['channelId'] is String && state['resourceId'] is String) {
      unawaited(api.stopChannel(state['channelId']! as String, state['resourceId']! as String).catchError((Object _) {}));
    }
    final channelId = newId();
    final token = randomToken(bytes: 16);
    try {
      final ch = await api.watch(s.remoteId!, address: '$origin/api/webhooks/google/calendar', channelId: channelId, channelToken: token);
      await jobs.write(stateId, data: {...state, 'channelId': ch.id, 'resourceId': ch.resourceId, 'channelToken': token, 'channelExpiration': ch.expirationMs});
    } on ProviderException catch (e) {
      _log.info('Push channel not available for ${s.name} (${e.message}); polling instead');
    }
  }
}
