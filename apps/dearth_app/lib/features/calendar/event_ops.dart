import 'package:collection/collection.dart';
import 'package:dearth_core/dearth_core.dart';
import 'package:drift/drift.dart' show Value, Variable;
import 'package:flutter/foundation.dart';

/// What a recurring edit or delete applies to (FR-CAL-13).
enum EditScope { single, following, all }

/// Editable fields of an event, in household-local terms.
@immutable
class EventDraft {
  const EventDraft({
    required this.title,
    required this.date,
    required this.sourceId,
    this.icon,
    this.allDay = false,
    this.endDate,
    this.startMinute = 9 * 60,
    this.durationMinutes = 60,
    this.rrule,
    this.profileIds = const [],
    this.location,
    this.notes,
    this.countdown = false,
    this.reminders = const [],
    this.followsCalendar = false,
  });

  factory EventDraft.fromOccurrence(Occurrence o, HouseholdTime time, {Event? master}) {
    final e = o.event;
    final start = o.allDay ? o.startDate! : time.dateOfMs(o.startMs);
    final series = master ?? e;
    return EventDraft(
      title: e.title,
      icon: e.icon,
      date: start,
      sourceId: e.sourceId,
      allDay: o.allDay,
      endDate: o.allDay ? o.endDate : null,
      startMinute: o.allDay ? 9 * 60 : time.minuteOfDay(o.startMs),
      durationMinutes: o.allDay ? 60 : ((o.endMs - o.startMs) / 60000).round().clamp(5, 24 * 60 * 14),
      rrule: _rruleAt(series, e.originalStartMs ?? o.startMs, _zoneOf(series, time), time),
      profileIds: o.profileIds,
      location: e.location,
      notes: e.notes,
      countdown: e.countdown,
      reminders: decodeReminders(e.reminders),
      followsCalendar: followsCalendarReminders(e.reminders),
    );
  }

  final String title;
  final String? icon;
  final LocalDate date;
  final String sourceId;
  final bool allDay;

  /// All-day only: exclusive end date (null = one day).
  final LocalDate? endDate;
  final int startMinute;
  final int durationMinutes;

  /// Names the days as the household has them, whatever the series' time zone.
  final String? rrule;
  final List<String> profileIds;
  final String? location;
  final String? notes;
  final bool countdown;

  /// Minutes before the start (FR-CAL-20); empty = no reminder.
  final List<int> reminders;

  /// The event reminds with its calendar's default instead of [reminders]
  /// (a Google event on "use default"), until the reminders are changed.
  final bool followsCalendar;

  EventDraft copyWith({
    String? title,
    String? icon,
    bool clearIcon = false,
    LocalDate? date,
    String? sourceId,
    bool? allDay,
    LocalDate? endDate,
    bool clearEndDate = false,
    int? startMinute,
    int? durationMinutes,
    String? rrule,
    bool clearRrule = false,
    List<String>? profileIds,
    String? location,
    String? notes,
    bool? countdown,
    List<int>? reminders,
    bool? followsCalendar,
  }) =>
      EventDraft(
        title: title ?? this.title,
        icon: clearIcon ? null : (icon ?? this.icon),
        date: date ?? this.date,
        sourceId: sourceId ?? this.sourceId,
        allDay: allDay ?? this.allDay,
        endDate: clearEndDate ? null : (endDate ?? this.endDate),
        startMinute: startMinute ?? this.startMinute,
        durationMinutes: durationMinutes ?? this.durationMinutes,
        rrule: clearRrule ? null : (rrule ?? this.rrule),
        profileIds: profileIds ?? this.profileIds,
        location: location ?? this.location,
        notes: notes ?? this.notes,
        countdown: countdown ?? this.countdown,
        reminders: reminders ?? this.reminders,
        // Picking reminders makes them the event's own.
        followsCalendar: followsCalendar ?? (reminders == null && this.followsCalendar),
      );

  /// The same event on another day.
  EventDraft startingOn(LocalDate day) => copyWith(date: day, endDate: endDate == null ? null : day.addDays(date.daysUntil(endDate!)));

  int get _days => endDate == null ? 1 : date.daysUntil(endDate!);

  /// [series] with what is different here from [before], the same day as it was.
  /// The day and time are one thing: the series goes where the day was put. A
  /// new length alone leaves them. [apart] takes a day without a new time from
  /// here, and a time without a new day.
  EventDraft changesOn(EventDraft series, {required EventDraft before, bool apart = false}) {
    T pick<T>(T now, T was, T theirs) => now == was ? theirs : now;
    String text(String? s) => s?.trim() ?? ''; // an empty field in the editor is null here
    final redated = date != before.date;
    final retimed = allDay != before.allDay || startMinute != before.startMinute;
    final resized = allDay != before.allDay || (allDay ? _days != before._days : durationMinutes != before.durationMinutes);
    final day = redated || (retimed && !apart) ? date : series.date;
    final when = retimed || (redated && !apart) ? this : series;
    final length = (allDay == series.allDay ? resized : when == this) ? this : series;
    final remind = followsCalendar == before.followsCalendar && listEquals(reminders, before.reminders) ? series : this;
    return EventDraft(
      title: pick(text(title), text(before.title), series.title),
      icon: pick(icon, before.icon, series.icon),
      date: day,
      sourceId: pick(sourceId, before.sourceId, series.sourceId),
      allDay: when.allDay,
      endDate: when.allDay ? day.addDays(length._days) : null,
      startMinute: when.startMinute,
      durationMinutes: length.durationMinutes,
      rrule: pick(rrule, before.rrule, series.rrule),
      profileIds: listEquals(profileIds, before.profileIds) ? series.profileIds : profileIds,
      location: pick(text(location), text(before.location), series.location),
      notes: pick(text(notes), text(before.notes), series.notes),
      countdown: pick(countdown, before.countdown, series.countdown),
      reminders: remind.reminders,
      followsCalendar: remind.followsCalendar,
    );
  }

  /// When it starts on [day], to the millisecond: an `exdates` entry only
  /// counts when it is the exact start.
  int startMsOn(LocalDate day, HouseholdTime time) => allDay ? time.startOfDayMs(day) : time.msAt(day, startMinute ~/ 60, startMinute % 60);

  int startsMs(HouseholdTime time) => startMsOn(date, time);

  /// Column values for `events` (SPEC §8.2), computed in household time, or that
  /// of a series which keeps its own zone ([_Zones]).
  Map<String, Object?> fields(HouseholdTime time, {bool includeRrule = true}) {
    final end = allDay ? (endDate != null && endDate!.isAfter(date) ? endDate! : date.addDays(1)) : null;
    final startMs = startsMs(time);
    return {
      'title': title.trim(),
      'icon': icon,
      'all_day': allDay,
      'start_date': allDay ? date.iso : null,
      'end_date': allDay ? end!.iso : null,
      'start_ms': startMs,
      'end_ms': allDay ? time.startOfDayMs(end!) : startMs + durationMinutes * 60000,
      'tz': time.zoneName,
      if (includeRrule) 'rrule': rrule,
      'profile_ids': profileIds,
      'location': (location?.trim().isEmpty ?? true) ? null : location!.trim(),
      'notes': (notes?.trim().isEmpty ?? true) ? null : notes!.trim(),
      'countdown': countdown,
      'reminders': followsCalendar ? kCalendarReminders : ([...reminders]..sort()),
      'source_id': sourceId,
    };
  }
}

/// The default reminders of [d]'s calendar that fit it (timed or all-day),
/// for new events from any path: editor, quick add (FR-CAL-20).
List<int> defaultReminders(Map<String, List<int>> byCalendar, EventDraft d) {
  final choices = d.allDay ? kAllDayReminderChoices : kTimedReminderChoices;
  return [for (final m in byCalendar[d.sourceId] ?? const <int>[]) if (choices.contains(m)) m];
}

/// Deterministic id of the exception row overriding one instance, so two
/// devices editing the same instance converge (SPEC §8.3).
String exceptionId(String masterId, int originalStartMs) => stableId('event_exception', [masterId, originalStartMs]);

typedef MakeOp = Op Function(String table, String id, Map<String, Object?> fields, {OpKind kind});

/// Ops to create a new event; [exdates] are the days a series starts without.
List<Op> createEventOps(MakeOp op, EventDraft d, HouseholdTime time, {String? id, List<int> exdates = const []}) =>
    [op('events', id ?? newId(), {...d.fields(time), if (exdates.isNotEmpty) 'exdates': exdates, 'status': 'confirmed', 'deleted': false})];

/// The master row of [o] (itself for single events and masters).
String masterIdOf(Occurrence o) => o.event.recurringParentId ?? o.event.id;

bool isRecurring(Occurrence o) => o.recurring || o.event.recurringParentId != null || (o.event.rrule?.isNotEmpty ?? false);

/// Ops to apply [d] to occurrence [o] with [scope].
///
/// [master] is required for recurring occurrences; [exceptions] are the
/// master's exception rows: the days deleted or changed before stay so, in the
/// new series too that "this and following" makes.
///
/// A changed day keeps what was its own, and is like the series in the rest.
/// Changed from such a day, the series gets only what [d] changes about it.
List<Op> updateEventOps(
  MakeOp op,
  Occurrence o,
  EventDraft d,
  EditScope scope,
  HouseholdTime time, {
  Event? master,
  List<Event> exceptions = const [],
}) {
  if (!isRecurring(o)) return [op('events', o.event.id, d.fields(time))];
  final m = master ?? o.event;
  final original = o.event.originalStartMs ?? o.startMs;
  final changed = o.event.recurringParentId != null;
  if (scope == EditScope.single) return [_changedDay(op, changed ? o.event.id : exceptionId(m.id, o.startMs), d, m.id, original, time)];
  if (!changed || master == null) return _updateFrom(op, o, d, scope, time, m, exceptions);
  final day = _dayOf(m, original, time);
  final before = EventDraft.fromOccurrence(o, time, master: m);
  final onSeries = d.changesOn(EventDraft.fromOccurrence(day, time), before: before);
  return _updateFrom(op, day, onSeries, scope, time, m, exceptions, own: (row: o.event, was: before, now: d));
}

/// The row that makes one day of the series [masterId] what [d] says.
Op _changedDay(MakeOp op, String id, EventDraft d, String masterId, int originalStartMs, HouseholdTime time) => op('events', id, {
      ...d.fields(time, includeRrule: false),
      'rrule': null,
      'recurring_parent_id': masterId,
      'original_start_ms': originalStartMs,
      'status': 'confirmed',
      'deleted': false,
    });

/// [e] on the day it has at [startMs]. Of a series, that is the day as the
/// series has it, whatever it was changed to.
Occurrence _dayOf(Event e, int startMs, HouseholdTime time) {
  if (!e.allDay) return Occurrence(event: e, startMs: startMs, endMs: startMs + e.endMs - e.startMs, allDay: false, recurring: true);
  final day = time.dateOfMs(startMs);
  final first = LocalDate.tryParse(e.startDate) ?? time.dateOfMs(e.startMs);
  final end = day.addDays(first.daysUntil(LocalDate.tryParse(e.endDate) ?? first.addDays(1)));
  return Occurrence(event: e, startMs: time.startOfDayMs(day), endMs: time.startOfDayMs(end), allDay: true, startDate: day, endDate: end, recurring: true);
}

/// A changed day of a series: its row, what that was, and what it is now.
typedef _ChangedDay = ({Event row, EventDraft was, EventDraft now});

/// The changed day [x] of [m]'s series, with its day in the series, when that
/// becomes [series] and [move] says where its days go. What was the day's own
/// stays: a new date or time as much as a name. Null when the series has no such
/// day any more.
(_ChangedDay, EventDraft)? _carried(Event x, Event m, EventDraft series, RruleMove move, _Zones zones) {
  final plain = series.startingOn(move.day(zones.day(x.originalStartMs!)));
  if (!_has(m, series, plain.startsMs(zones.of(plain)), zones)) return null;
  final start = x.allDay ? LocalDate.tryParse(x.startDate) : null;
  final was = EventDraft.fromOccurrence(_dayOf(x, start == null ? x.startMs : zones.home.startOfDayMs(start), zones.home), zones.now);
  final before = EventDraft.fromOccurrence(_dayOf(m, x.originalStartMs!, zones.home), zones.now);
  return ((row: x, was: was, now: was.changesOn(plain, before: before, apart: true)), plain);
}

/// Whether [m]'s series has an instance at [startMs] once it is [series].
bool _has(Event m, EventDraft series, int startMs, _Zones zones) {
  final f = series.fields(zones.of(series));
  final e = m.copyWith(
    allDay: series.allDay,
    startDate: Value(f['start_date'] as String?),
    endDate: Value(f['end_date'] as String?),
    startMs: f['start_ms']! as int,
    endMs: f['end_ms']! as int,
    tz: Value(f['tz'] as String?),
    rrule: Value(series.rrule),
    exdates: '[]',
  );
  // A minute: the expander counts in whole seconds.
  return RecurrenceExpander(zones.home).expand([e], fromMs: startMs, toMs: startMs + 60000).any((o) => o.startMs == startMs);
}

/// The columns that differ between [a] and [b], as [b] has them. A changed day
/// has no rule.
Map<String, Object?> _difference(EventDraft a, EventDraft b, _Zones zones) {
  final was = a.fields(zones.of(a), includeRrule: false);
  return {
    for (final MapEntry(:key, :value) in b.fields(zones.of(b), includeRrule: false).entries)
      if (!const DeepCollectionEquality().equals(was[key], value)) key: value,
  };
}

/// [updateEventOps] for a series, from its day [o]. When that was a changed one,
/// it is [own].
List<Op> _updateFrom(MakeOp op, Occurrence o, EventDraft d, EditScope scope, HouseholdTime time, Event m, List<Event> exceptions, {_ChangedDay? own}) {
  final original = o.event.originalStartMs ?? o.startMs;
  final zones = _Zones(m, original, d, time);
  d = zones.draft(d, rrule: m.rrule);
  if (own != null) own = (row: own.row, was: zones.draft(own.was), now: zones.draft(own.now));
  if (scope == EditScope.all || _isFirstInstance(m, original, time)) return _updateSeries(op, o, d, m, zones, exceptions, own: own);
  final from = zones.day(original);
  final (move, rule) = _seriesMove(m, d, from, d.date, zones);
  var start = move.start(from);
  // Back onto another of the series' days, which the part that ends has already.
  if (start.isBefore(from) && move.keeps(start)) start = from;
  final twice = [for (var x = start; x.isBefore(from); x = x.addDays(1)) if (move.keeps(x)) x];
  final (ending, past) = _ruleReaching(rule, m, d, move, zones);
  final rest = _ruleFrom(ending, m, original, time, more: twice.length);
  final deleted = [for (final x in _deletedDays(m, exceptions)) if (x > original) move.day(zones.day(x))];
  final id = newId();
  final next = d.startingOn(start).copyWith(rrule: rest);
  final day = move.day(from);
  final starts = zones.of(d);
  return [
    op('events', m.id, {'rrule': rruleWithUntil(m.rrule ?? '', untilBefore(original, m.allDay, time))}),
    for (final x in exceptions)
      if ((x.originalStartMs ?? 0) >= original) op('events', x.id, const {}, kind: OpKind.delete),
    if (rest == null)
      ...createEventOps(op, (own?.now ?? d).copyWith(clearRrule: true), zones.of(own?.now ?? d))
    else ...[
      ...createEventOps(op, next, starts, id: id, exdates: [for (final x in [...twice, ...deleted, ...past]..sort()) d.startMsOn(x, starts)]),
      for (final (x, plain) in [
        if (own != null) (own, next.startingOn(day.isBefore(start) ? start : day)),
        for (final x in exceptions)
          if (x.status != 'cancelled' && (x.originalStartMs ?? 0) > original) ?_carried(x, m, next, move, zones),
      ])
        if (_difference(plain, x.now, zones).isNotEmpty) _changedDay(op, exceptionId(id, plain.startsMs(starts)), x.now, id, plain.startsMs(starts), zones.of(x.now)),
    ],
  ];
}

/// Ops to delete occurrence [o] with [scope].
List<Op> deleteEventOps(MakeOp op, Occurrence o, EditScope scope, HouseholdTime time, {Event? master, List<Event> exceptions = const []}) {
  if (!isRecurring(o)) return [op('events', o.event.id, const {}, kind: OpKind.delete)];
  final m = master ?? o.event;
  switch (scope) {
    case EditScope.single:
      final id = o.event.recurringParentId != null ? o.event.id : exceptionId(m.id, o.startMs);
      // A cancelled exception hides the instance and merges cleanly.
      return [
        op('events', id, {
          'recurring_parent_id': m.id,
          'original_start_ms': o.event.originalStartMs ?? o.startMs,
          'source_id': m.sourceId,
          'title': o.event.title,
          'start_ms': o.startMs,
          'end_ms': o.endMs,
          'status': 'cancelled',
          'deleted': false, // the row can be there, from a change the series left behind
        }),
      ];
    case EditScope.following:
      final original = o.event.originalStartMs ?? o.startMs;
      if (_isFirstInstance(m, original, time)) return _deleteSeries(op, m, exceptions);
      return [
        op('events', m.id, {'rrule': rruleWithUntil(m.rrule ?? '', untilBefore(original, m.allDay, time))}),
        for (final x in exceptions)
          if ((x.originalStartMs ?? 0) >= original) op('events', x.id, const {}, kind: OpKind.delete),
      ];
    case EditScope.all:
      return _deleteSeries(op, m, exceptions);
  }
}

/// Ops that take [ops] back (FR-CAL-13). [before] has the event rows they write,
/// deleted ones too, as they were: each gets back the columns that were written,
/// and one that wasn't there, or was deleted, is deleted.
///
/// The calendar and the status go back even when [ops] left them alone: the Hub
/// may have sent the change to Google since, and a day deleted there comes back
/// down as a cancelled one. Make these when Undo is tapped, not before, or what
/// the Hub wrote in between is the later change and wins.
List<Op> undoEventOps(MakeOp op, List<Op> ops, List<Event> before) {
  final rows = {for (final e in before) if (!e.deleted) e.id: e};
  return [
    for (final o in ops)
      if (o.table == 'events')
        if (rows[o.rowId] case final row?)
          op('events', row.id, {
            for (final MapEntry(:key, :value) in row.toColumns(false).entries)
              if (o.fields.containsKey(key) || key == 'source_id' || key == 'status' || key == 'deleted') key: (value as Variable).value,
          })
        else
          op('events', o.rowId, const {}, kind: OpKind.delete),
  ];
}

/// "All events": patch the master, moved as far as this occurrence was. Its
/// deleted and changed days move with it, and in another calendar they go along.
List<Op> _updateSeries(MakeOp op, Occurrence o, EventDraft d, Event m, _Zones zones, List<Event> exceptions, {_ChangedDay? own}) {
  final from = zones.day(o.event.originalStartMs ?? o.startMs);
  final to = from.addDays((o.startDate ?? zones.day(o.startMs)).daysUntil(d.date));
  final (move, rule) = _seriesMove(m, d, from, to, zones);
  final first = m.allDay ? LocalDate.tryParse(m.startDate) ?? zones.day(m.startMs) : zones.day(m.startMs);
  // By days and time of day, not milliseconds: the clocks can change in between.
  // In a new zone every day has the time this one was given.
  final minute = zones.change ? d.startMinute : (zones.now.minuteOfDay(m.startMs) + d.startMinute - (o.allDay ? 0 : zones.now.minuteOfDay(o.startMs))) % (24 * 60);
  final timed = d.startingOn(move.start(first)).copyWith(startMinute: minute);
  final (ending, past) = _ruleReaching(rule, m, timed, move, zones);
  final series = timed.copyWith(rrule: ending);
  final starts = zones.of(series);
  final f = series.fields(starts);
  final moved = zones.change || from != to || f['start_ms'] != m.startMs || f['start_date'] != m.startDate;
  int on(int instance) => series.startMsOn(move.day(zones.day(instance)), starts);
  final dropped = [for (final x in exceptions) if (moved && (x.originalStartMs == null || on(x.originalStartMs!) != x.originalStartMs)) x];
  final deleted = moved ? ([for (final x in _deletedDays(m, dropped)) on(x), for (final x in past) series.startMsOn(x, starts)]..sort()) : const <int>[];
  // A day that comes where the series had a changed one takes over its row: that
  // is Google's instance of the day, and has to be dropped or changed, not both.
  final rows = {for (final x in exceptions) ?x.originalStartMs: x.id};
  final days = <String, Op?>{}; // by row; null when it stays as it is
  for (final (x, plain) in [
    if (own != null) (own, series.startingOn(move.day(from))),
    for (final x in exceptions)
      if (x.status != 'cancelled' && x.originalStartMs != null && x.id != own?.row.id) ?_carried(x, m, series, move, zones),
  ]) {
    final at = plain.startsMs(starts);
    if (at == x.row.originalStartMs) {
      final now = _difference(x.was, x.now, zones);
      days[x.row.id] = now.isEmpty ? null : op('events', x.row.id, now);
    } else if (_difference(plain, x.now, zones).isNotEmpty) {
      final id = rows[at] ?? exceptionId(m.id, at);
      days[id] = _changedDay(op, id, x.now, m.id, at, zones.of(x.now));
    }
  }
  return [
    op('events', m.id, {...f, if (deleted.isNotEmpty) 'exdates': deleted}),
    for (final x in exceptions)
      if (!days.containsKey(x.id))
        if (dropped.contains(x))
          op('events', x.id, const {}, kind: OpKind.delete)
        else if (d.sourceId != m.sourceId)
          op('events', x.id, {'source_id': d.sourceId}),
    ...days.values.nonNulls,
  ];
}

/// The time zones of a series that changes. One made in another zone than the
/// household's keeps it while its days, time and rule stay: the rule names the
/// days there (a Tuesday 8:00 in Tokyo is a Monday in Denver), and the clocks
/// change on that zone's dates. With a new day, time or rule it is the
/// household's, like everything made on the wall.
class _Zones {
  factory _Zones(Event m, int originalStartMs, EventDraft d, HouseholdTime home) {
    final was = _zoneOf(m, home);
    if (identical(was, home)) return _Zones._(home, home, home, 0);
    final day = EventDraft.fromOccurrence(_dayOf(m, originalStartMs, home), home);
    final stays = !d.allDay && d.date == day.date && d.startMinute == day.startMinute && d.rrule == day.rrule;
    return stays ? _Zones._(home, was, was, 0) : _Zones._(home, was, home, was.dateOfMs(originalStartMs).daysUntil(home.dateOfMs(originalStartMs)));
  }

  _Zones._(this.home, this._was, this.now, this.shift);

  final HouseholdTime home;
  final HouseholdTime _was;

  /// The zone the series has from now on.
  final HouseholdTime now;

  /// How many days later the changed day is in [now] than in the old zone. The
  /// others go by it too: an hour's difference in winter can't split a rule.
  final int shift;

  bool get change => !identical(_was, now);

  /// The series' day at [startMs], as its new rule names it.
  LocalDate day(int startMs) => _was.dateOfMs(startMs).addDays(shift);

  /// What [d]'s columns are computed in. All-day events have no zone.
  HouseholdTime of(EventDraft d) => d.allDay ? home : now;

  /// [d], in household terms, in those of [now]. A series that keeps its zone
  /// keeps its [rrule].
  EventDraft draft(EventDraft d, {String? rrule}) {
    if (d.allDay || identical(now, home)) return d;
    final ms = d.startsMs(home);
    return d.copyWith(date: now.dateOfMs(ms), startMinute: now.minuteOfDay(ms), rrule: rrule);
  }
}

/// The time zone whose days [e]'s rule names. All-day events have the household's.
HouseholdTime _zoneOf(Event e, HouseholdTime time) => e.allDay || e.tz == null || e.tz == time.zoneName ? time : HouseholdTime.named(e.tz);

/// [e]'s rule with the days as [time] has them, by the one at [startMs].
String? _rruleAt(Event e, int startMs, HouseholdTime zone, HouseholdTime time) => rruleInZone(e.rrule, from: zone.dateOfMs(startMs), to: time.dateOfMs(startMs));

/// How [m]'s series moves when its day [from] becomes [to], and its rule then.
/// A rule picked in the editor stays as picked, and the series moves as a whole.
(RruleMove, String?) _seriesMove(Event m, EventDraft d, LocalDate from, LocalDate to, _Zones zones) {
  final rrule = rruleInZone(m.rrule, from: from.addDays(-zones.shift), to: from);
  final move = RruleMove(rrule, from: from, to: to);
  if (d.rrule == rrule || d.rrule == move.rrule) return (move, move.rrule);
  return (RruleMove(null, from: from, to: to), d.rrule);
}

/// The instances deleted from [m]'s series, by original start: on the wall and
/// in Google each is a cancelled exception, an imported series lists them.
Set<int> _deletedDays(Event m, List<Event> exceptions) => {
      ...decodeJsonList(m.exdates).whereType<num>().map((n) => n.toInt()),
      for (final x in exceptions)
        if (x.status == 'cancelled') ?x.originalStartMs,
    };

List<Op> _deleteSeries(MakeOp op, Event m, List<Event> exceptions) => [
      op('events', m.id, const {}, kind: OpKind.delete),
      for (final x in exceptions) op('events', x.id, const {}, kind: OpKind.delete),
    ];

bool _isFirstInstance(Event m, int originalStartMs, HouseholdTime time) =>
    m.allDay ? time.dateOfMs(originalStartMs) == (LocalDate.tryParse(m.startDate) ?? time.dateOfMs(m.startMs)) : originalStartMs <= m.startMs;

/// [rrule] for the part of [m]'s series that starts at the instance at
/// [originalStartMs]. A COUNT is the whole series' (the editor's own rules have
/// none), so the new part gets what the instances before it leave: 10 lessons
/// changed from the 5th on stay 10. [more] are days its rule makes for nothing.
String? _ruleFrom(String? rrule, Event m, int originalStartMs, HouseholdTime time, {int more = 0}) {
  final count = RegExp(r'\bCOUNT=(\d+)', caseSensitive: false).firstMatch(rrule ?? '');
  if (count == null) return rrule;
  final left = int.parse(count[1]!) - RecurrenceExpander(time).instancesBefore(m, originalStartMs);
  return left > 0 ? rrule!.replaceRange(count.start, count.end, 'COUNT=${left + more}') : null;
}

/// [rule], which [m]'s series has when it becomes [series] and [move] says where
/// its days go, with an end date late enough for its last day. The end never gets
/// earlier, and it stays as it was set while no day comes after it. In a new time
/// zone it is always the last day: the old end can have another day before it.
///
/// With it the days the rule makes for nothing on the way there: when the last
/// Tuesday goes to Friday, the Thursday in between was after the end.
(String?, List<LocalDate>) _ruleReaching(String? rule, Event m, EventDraft series, RruleMove move, _Zones zones) {
  final (time, starts) = (zones.home, zones.of(series));
  final part = RegExp(r'\bUNTIL=([^;]*)', caseSensitive: false).firstMatch(rule ?? '');
  // A rule picked in the editor ends where it says.
  final end = part == null || rule != move.rrule ? null : parseRrule(rule!, starts.location)?.until;
  if (end == null) return (rule, const []);
  // Days further from the end than the move is long can't pass it. The new name
  // of a day can take it a week further ([RruleMove.day]), a time zone one day.
  final day = LocalDate(end.year, end.month, end.day);
  final near = day.addDays(-9 - move.from.daysUntil(move.to).abs());
  final had = [
    for (final o in RecurrenceExpander(time).expand([m.copyWith(exdates: '[]')], fromMs: time.startOfDayMs(near), toMs: time.startOfDayMs(day.addDays(3)))) zones.day(o.startMs),
  ];
  final last = [for (final x in had) move.day(x)].maxOrNull;
  if (last == null) return (rule, const []);
  if (!zones.change && !last.utcMidnight.add(Duration(minutes: series.allDay ? 0 : series.startMinute)).isAfter(end)) return (rule, const []);
  final until = part![1]!.toUpperCase().contains('T') ? _utcStamp(series.startMsOn(last, starts)) : last.iso.replaceAll('-', '');
  return (
    rule!.replaceRange(part.start, part.end, 'UNTIL=$until'),
    [for (var x = had.last.addDays(1); !x.isAfter(last); x = x.addDays(1)) if (move.keeps(x)) x],
  );
}

/// UNTIL value ending a series just before the instance at [originalStartMs].
String untilBefore(int originalStartMs, bool allDay, HouseholdTime time) =>
    allDay ? time.dateOfMs(originalStartMs).addDays(-1).iso.replaceAll('-', '') : _utcStamp(originalStartMs - 1000);

/// [ms] as a rule writes a time: `20261019T150000Z`.
String _utcStamp(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  String p(int n) => n.toString().padLeft(2, '0');
  return '${t.year}${p(t.month)}${p(t.day)}T${p(t.hour)}${p(t.minute)}${p(t.second)}Z';
}

/// Sets UNTIL on an RRULE (dropping COUNT, which can't coexist with it).
String rruleWithUntil(String rrule, String until) {
  var body = rrule.trim();
  final prefixed = body.toUpperCase().startsWith('RRULE:');
  if (prefixed) body = body.substring(6);
  final parts = [
    for (final p in body.split(';'))
      if (p.isNotEmpty && !p.toUpperCase().startsWith('UNTIL=') && !p.toUpperCase().startsWith('COUNT=')) p,
    'UNTIL=$until',
  ];
  return '${prefixed ? 'RRULE:' : ''}${parts.join(';')}';
}
