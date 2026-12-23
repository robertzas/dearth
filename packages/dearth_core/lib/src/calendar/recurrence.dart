import 'dart:math' as math;

import 'package:meta/meta.dart';
import 'package:rrule/rrule.dart';
import 'package:timezone/timezone.dart' as tz;

import '../db/database.dart';
import '../time/household_time.dart';
import '../time/local_date.dart';
import '../util/json.dart';

/// One concrete appearance of an event on the calendar (a single event, a
/// recurring instance, or an exception that replaced an instance).
@immutable
class Occurrence {
  const Occurrence({
    required this.event,
    required this.startMs,
    required this.endMs,
    required this.allDay,
    this.startDate,
    this.endDate,
    this.recurring = false,
  });

  final Event event;
  final int startMs;
  final int endMs;
  final bool allDay;

  /// All-day only: first day (inclusive) and end day (exclusive).
  final LocalDate? startDate;
  final LocalDate? endDate;
  final bool recurring;

  /// Stable key for widgets and selection.
  String get key => '${event.id}@$startMs';
  /// Decoded once per distinct value (lanes, filters and chips ask on every
  /// build and paint; a household has a few dozen combinations).
  List<String> get profileIds {
    final raw = event.profileIds;
    final hit = _profileIds[raw];
    if (hit != null) return hit;
    if (_profileIds.length > 512) _profileIds.clear();
    return _profileIds[raw] = List.unmodifiable(decodeStringList(raw));
  }

  static final Map<String, List<String>> _profileIds = {};
  int get durationMs => endMs - startMs;

  /// Days this occurrence touches (household-local), inclusive.
  List<LocalDate> daysTouched(HouseholdTime time) {
    if (allDay && startDate != null) {
      final end = endDate ?? startDate!.addDays(1);
      return [for (var d = startDate!; d.isBefore(end); d = d.addDays(1)) d];
    }
    final first = time.dateOfMs(startMs);
    final last = time.dateOfMs(endMs <= startMs ? startMs : endMs - 1);
    return [for (var d = first; !d.isAfter(last); d = d.addDays(1)) d];
  }

  bool get isMultiDay => allDay ? (endDate != null && startDate!.daysUntil(endDate!) > 1) : endMs - startMs >= 24 * 3600 * 1000;
}

/// Expands stored events into occurrences within a time window (SPEC
/// FR-CAL-23). Handles RRULE masters, EXDATEs, cancelled and modified
/// instances (Google's exception model) and all-day events. Recurrence is
/// computed in the event's wall-clock time so DST never shifts "9 am".
class RecurrenceExpander {
  RecurrenceExpander(this.time, {this.maxInstancesPerEvent = 1000});

  final HouseholdTime time;
  final int maxInstancesPerEvent;

  /// Shared by every expander: providers make a new one on each recompute,
  /// and a household has a handful of distinct rules.
  static final Map<String, Recurrence?> _ruleCache = {};

  /// Occurrences overlapping [fromMs, toMs), sorted by start then title.
  /// [perSeries] stops each recurring series after that many instances (a
  /// countdown wants only the next one, not a year of them).
  List<Occurrence> expand(Iterable<Event> events, {required int fromMs, required int toMs, int? perSeries}) {
    final masters = <Event>[];
    final exceptionsByParent = <String, List<Event>>{};
    final out = <Occurrence>[];

    for (final e in events) {
      if (e.deleted) continue;
      if (e.recurringParentId != null) {
        exceptionsByParent.putIfAbsent(e.recurringParentId!, () => []).add(e);
      } else if (e.rrule != null && e.rrule!.isNotEmpty) {
        masters.add(e);
      } else if (e.status != 'cancelled') {
        final o = _single(e);
        if (o.startMs < toMs && _effectiveEnd(o) > fromMs) out.add(o);
      }
    }

    for (final m in masters) {
      if (m.status == 'cancelled') continue;
      final exceptions = exceptionsByParent.remove(m.id) ?? const [];
      final overridden = {for (final x in exceptions) if (x.originalStartMs != null) x.originalStartMs!};
      final exdates = decodeJsonList(m.exdates).whereType<num>().map((n) => n.toInt()).toSet();
      var taken = 0;
      for (final o in _instances(m, fromMs: fromMs, toMs: toMs)) {
        if (exdates.contains(o.startMs) || overridden.contains(o.startMs)) continue;
        out.add(o);
        if (perSeries != null && ++taken >= perSeries) break;
      }
      for (final x in exceptions) {
        if (x.status == 'cancelled') continue;
        final o = _single(x, recurring: true);
        if (o.startMs < toMs && _effectiveEnd(o) > fromMs) out.add(o);
      }
    }
    // Orphan exceptions (master outside the loaded set) still render.
    for (final list in exceptionsByParent.values) {
      for (final x in list) {
        if (x.status == 'cancelled') continue;
        final o = _single(x, recurring: true);
        if (o.startMs < toMs && _effectiveEnd(o) > fromMs) out.add(o);
      }
    }

    out.sort(compareOccurrences);
    return out;
  }

  /// Occurrences touching one household-local day.
  List<Occurrence> forDay(Iterable<Event> events, LocalDate day) =>
      expand(events, fromMs: time.startOfDayMs(day), toMs: time.startOfDayMs(day.addDays(1)));

  /// How many instances [m]'s rule makes before the one at [originalStartMs].
  /// Skipped and changed days are in it, as they are in the rule's COUNT.
  int instancesBefore(Event m, int originalStartMs) {
    final loc = locationOrUtc(m.tz ?? time.zoneName);
    final rule = _rule(m.rrule ?? '', loc);
    if (rule == null) return 0;
    final (start, before) = m.allDay
        ? ((LocalDate.tryParse(m.startDate) ?? time.dateOfMs(m.startMs)).utcMidnight, time.dateOfMs(originalStartMs).utcMidnight)
        : (_floating(tz.TZDateTime.fromMillisecondsSinceEpoch(loc, m.startMs)), _floating(tz.TZDateTime.fromMillisecondsSinceEpoch(loc, originalStartMs)));
    return before.isAfter(start) ? rule.getInstances(start: start, before: before).take(maxInstancesPerEvent * 10).length : 0;
  }

  int _effectiveEnd(Occurrence o) => o.endMs > o.startMs ? o.endMs : o.startMs + 1;

  Occurrence _single(Event e, {bool recurring = false}) {
    if (e.allDay) {
      final s = LocalDate.tryParse(e.startDate) ?? time.dateOfMs(e.startMs);
      final end = LocalDate.tryParse(e.endDate) ?? s.addDays(1);
      return Occurrence(
        event: e,
        startMs: time.startOfDayMs(s),
        endMs: time.startOfDayMs(end.isAfter(s) ? end : s.addDays(1)),
        allDay: true,
        startDate: s,
        endDate: end.isAfter(s) ? end : s.addDays(1),
        recurring: recurring,
      );
    }
    return Occurrence(event: e, startMs: e.startMs, endMs: e.endMs < e.startMs ? e.startMs : e.endMs, allDay: false, recurring: recurring);
  }

  Iterable<Occurrence> _instances(Event m, {required int fromMs, required int toMs}) sync* {
    final loc = locationOrUtc(m.tz ?? time.zoneName);
    final rule = _rule(m.rrule!, loc);
    if (rule == null) {
      yield _single(m);
      return;
    }
    if (m.allDay) {
      final s = LocalDate.tryParse(m.startDate) ?? time.dateOfMs(m.startMs);
      final spanDays = () {
        final e = LocalDate.tryParse(m.endDate);
        return e != null && e.isAfter(s) ? s.daysUntil(e) : 1;
      }();
      final fromDate = time.dateOfMs(fromMs).addDays(-spanDays);
      final toDate = time.dateOfMs(toMs).addDays(1);
      if (!toDate.utcMidnight.isAfter(s.utcMidnight)) return;
      final after = fromDate.utcMidnight.isBefore(s.utcMidnight) ? s.utcMidnight : fromDate.utcMidnight;
      final (seeded, seedStart) = _seeded(m.rrule!, loc, rule, s.utcMidnight, after);
      final instances = seeded.getInstances(start: seedStart, after: after, includeAfter: true, before: toDate.utcMidnight);
      var n = 0;
      for (final f in instances) {
        if (++n > maxInstancesPerEvent) break;
        final d = LocalDate(f.year, f.month, f.day);
        final o = Occurrence(
          event: m,
          startMs: time.startOfDayMs(d),
          endMs: time.startOfDayMs(d.addDays(spanDays)),
          allDay: true,
          startDate: d,
          endDate: d.addDays(spanDays),
          recurring: true,
        );
        if (o.startMs < toMs && o.endMs > fromMs) yield o;
      }
      return;
    }
    final duration = (m.endMs - m.startMs).clamp(0, 400 * 24 * 3600 * 1000);
    final start = _floating(tz.TZDateTime.fromMillisecondsSinceEpoch(loc, m.startMs));
    final after = _floating(tz.TZDateTime.fromMillisecondsSinceEpoch(loc, fromMs - duration - 1));
    final before = _floating(tz.TZDateTime.fromMillisecondsSinceEpoch(loc, toMs));
    if (!before.isAfter(start)) return;
    final from = after.isBefore(start) ? start : after;
    final (seeded, seedStart) = _seeded(m.rrule!, loc, rule, start, from);
    final instances = seeded.getInstances(start: seedStart, after: from, includeAfter: true, before: before);
    var n = 0;
    for (final f in instances) {
      if (++n > maxInstancesPerEvent) break;
      final startMs = tz.TZDateTime(loc, f.year, f.month, f.day, f.hour, f.minute, f.second).millisecondsSinceEpoch;
      if (startMs >= toMs) break;
      if (startMs + (duration == 0 ? 1 : duration) <= fromMs) continue;
      yield Occurrence(event: m, startMs: startMs, endMs: startMs + duration, allDay: false, recurring: true);
    }
  }

  Recurrence? _rule(String raw, tz.Location loc) {
    final key = '${loc.name}|$raw';
    return _ruleCache.putIfAbsent(key, () => parseRrule(raw, loc));
  }

  /// The rule and a start to iterate from so the walk begins near [after]
  /// instead of at the series' first instance. The rrule package skips ahead
  /// only for INTERVAL=1 rules without COUNT (and up to daily), so a biweekly
  /// swim lesson from 2019 or a COUNT=520 series otherwise walks every
  /// occurrence since it began on every expansion.
  ///
  /// The seed is the series start moved by whole periods (INTERVAL × FREQ),
  /// so the phase of every later instance is unchanged, whatever day the weeks
  /// of the rule start on: the seed is the same weekday. The defaults the
  /// package derives from the start (the month day and month of a plain
  /// monthly or yearly rule) are written into the rule first, because the
  /// seed moves to the first of a month. A COUNT becomes the UNTIL of its
  /// last instance, found by one full walk per series and remembered.
  (Recurrence, DateTime) _seeded(String raw, tz.Location loc, Recurrence parsed, DateTime start, DateTime after) {
    var rule = parsed._rule;
    (Recurrence, DateTime) from(DateTime seed) => (Recurrence._(rule, parsed._ahead), seed);
    if (rule.count != null) {
      final last = _countEnds.putIfAbsent('${loc.name}|$raw|${start.microsecondsSinceEpoch}', () {
        if (_countEnds.length > 512) _countEnds.clear();
        return parsed.getInstances(start: start).take(maxInstancesPerEvent * 10).lastOrNull;
      });
      if (last == null) return from(start);
      final end = last.add(parsed._ahead);
      rule = rule.copyWith(clearCount: true, until: rule.until == null || end.isBefore(rule.until!) ? end : rule.until);
    }
    final n = rule.actualInterval;
    final freq = rule.frequency;
    if (freq == Frequency.daily || freq == Frequency.weekly) {
      final period = freq == Frequency.daily ? n : 7 * n;
      final k = after.difference(start).inDays ~/ period;
      return from(k <= 0 ? start : start.add(Duration(days: k * period)));
    }
    if (freq == Frequency.monthly || freq == Frequency.yearly) {
      final months = (after.year - start.year) * 12 + after.month - start.month;
      final step = freq == Frequency.monthly ? n : 12 * n;
      final k = months ~/ step - 1; // a period early: the seed sits on the 1st
      if (k <= 0) return from(start);
      final byDatesEmpty = rule.byWeekDays.isEmpty && rule.byMonthDays.isEmpty && rule.byYearDays.isEmpty && rule.byWeeks.isEmpty;
      if (byDatesEmpty) {
        rule = rule.copyWith(byMonthDays: [start.day], byMonths: freq == Frequency.yearly && rule.byMonths.isEmpty ? [start.month] : null);
      }
      final m0 = start.month - 1 + k * step;
      return from(DateTime.utc(start.year + m0 ~/ 12, m0 % 12 + 1, 1, start.hour, start.minute, start.second));
    }
    return from(start);
  }

  /// The last instance of each COUNT series (see [_seeded]).
  static final Map<String, DateTime?> _countEnds = {};

  static DateTime _floating(tz.TZDateTime t) => DateTime.utc(t.year, t.month, t.day, t.hour, t.minute, t.second);
}

/// A rule as [parseRrule] reads it, over *floating* wall-clock time.
///
/// The rrule package only knows weeks that start on Monday and refuses any other
/// `WKST`, but Google writes `WKST=SU` for a family whose week starts on Sunday.
/// It matters to "every two weeks on Tuesday and Sunday": is that Sunday in the
/// same week? So [_rule] has every day of such a rule [_ahead] later, which puts
/// the start of its weeks on a Monday, and all that goes in or comes out moves
/// along.
@immutable
class Recurrence {
  const Recurrence._(this._rule, this._ahead);

  /// [rule] with weeks that start on [weekStart] (0 is Monday).
  factory Recurrence._weeksFrom(int weekStart, RecurrenceRule rule) {
    final days = (7 - weekStart) % 7;
    // Only a weekly rule counts by it (and BYWEEKNO, which keeps the package's
    // Mondays). A weekly one that names months keeps them too: its days, moved,
    // could be in another month.
    if (days == 0 || rule.frequency != Frequency.weekly || rule.hasByMonths) return Recurrence._(rule, Duration.zero);
    final ahead = Duration(days: days);
    return Recurrence._(
      rule.copyWith(byWeekDays: [for (final d in rule.byWeekDays) ByWeekDayEntry((d.day - 1 + days) % 7 + 1, d.occurrence)], until: rule.until?.add(ahead)),
      ahead,
    );
  }

  final RecurrenceRule _rule;
  final Duration _ahead;

  /// The last moment an instance can start.
  DateTime? get until => _rule.until?.subtract(_ahead);

  /// The instances of a series that starts at [start], from [after] on and before
  /// [before]. The one at [after] itself only counts with [includeAfter].
  Iterable<DateTime> getInstances({required DateTime start, DateTime? after, bool includeAfter = false, DateTime? before}) => _rule
      .getInstances(start: start.add(_ahead), after: after?.add(_ahead), includeAfter: includeAfter, before: before?.add(_ahead))
      .map((t) => t.subtract(_ahead));
}

/// Parses an RRULE string (with or without the `RRULE:` prefix) into a rule
/// over *floating* wall-clock time. A UTC `UNTIL` is converted to the event's
/// wall clock first so the last instance is neither lost nor duplicated.
Recurrence? parseRrule(String raw, tz.Location loc) {
  var body = raw.trim();
  if (body.isEmpty) return null;
  if (body.toUpperCase().startsWith('RRULE:')) body = body.substring(6);
  final parts = <String>[];
  var weekStart = 0;
  for (final part in body.split(';')) {
    if (part.isEmpty) continue;
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    final k = part.substring(0, eq).toUpperCase();
    var v = part.substring(eq + 1);
    if (k == 'UNTIL') {
      v = _untilToFloating(v, loc);
    }
    if (k == 'WKST' && _byDayCodes.contains(v.toUpperCase())) {
      weekStart = _byDayCodes.indexOf(v.toUpperCase());
      continue;
    }
    parts.add('$k=$v');
  }
  try {
    return Recurrence._weeksFrom(weekStart, RecurrenceRule.fromString('RRULE:${parts.join(';')}'));
  } on Object {
    return null;
  }
}

String _untilToFloating(String v, tz.Location loc) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})(Z)?)?$').firstMatch(v);
  if (m == null) return v;
  final y = int.parse(m[1]!), mo = int.parse(m[2]!), d = int.parse(m[3]!);
  if (m[4] == null) {
    // Date-only UNTIL: include the whole day.
    return '${m[1]}${m[2]}${m[3]}T235959Z';
  }
  final h = int.parse(m[4]!), mi = int.parse(m[5]!), s = int.parse(m[6]!);
  if (m[7] == null) return '${m[1]}${m[2]}${m[3]}T${m[4]}${m[5]}${m[6]}Z';
  final local = tz.TZDateTime.from(DateTime.utc(y, mo, d, h, mi, s), loc);
  String p2(int n) => n.toString().padLeft(2, '0');
  return '${local.year}${p2(local.month)}${p2(local.day)}T${p2(local.hour)}${p2(local.minute)}${p2(local.second)}Z';
}

/// Recurrence presets offered by the event and chore editors (FR-CAL-13).
enum RepeatPreset { none, daily, weekdays, weekly, biweekly, monthlyByDay, monthlyByWeekday, yearly, custom }

const _byDayCodes = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];

/// Builds an RRULE body (no `RRULE:` prefix) for a preset anchored on [anchor].
String? buildRrule(RepeatPreset preset, LocalDate anchor, {Set<int>? weekdays, LocalDate? until, int? count}) {
  String suffix() => [
        if (until != null) 'UNTIL=${until.iso.replaceAll('-', '')}T235959Z',
        if (until == null && count != null) 'COUNT=$count',
      ].map((e) => ';$e').join();
  switch (preset) {
    case RepeatPreset.none:
    case RepeatPreset.custom:
      return null;
    case RepeatPreset.daily:
      return 'FREQ=DAILY${suffix()}';
    case RepeatPreset.weekdays:
      return 'FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR${suffix()}';
    case RepeatPreset.weekly:
    case RepeatPreset.biweekly:
      final days = (weekdays == null || weekdays.isEmpty) ? {anchor.weekday} : weekdays;
      final byDay = (days.toList()..sort()).map((d) => _byDayCodes[d - 1]).join(',');
      return 'FREQ=WEEKLY${preset == RepeatPreset.biweekly ? ';INTERVAL=2' : ''};BYDAY=$byDay${suffix()}';
    case RepeatPreset.monthlyByDay:
      return 'FREQ=MONTHLY;BYMONTHDAY=${anchor.day}${suffix()}';
    case RepeatPreset.monthlyByWeekday:
      final nth = ((anchor.day - 1) ~/ 7) + 1;
      final isLast = anchor.addDays(7).month != anchor.month;
      return 'FREQ=MONTHLY;BYDAY=${isLast && nth >= 4 ? -1 : nth}${_byDayCodes[anchor.weekday - 1]}${suffix()}';
    case RepeatPreset.yearly:
      return 'FREQ=YEARLY${suffix()}';
  }
}

/// A repeating event whose day on [from] moves to [to]: the rule it has then,
/// and where that puts its other days.
///
/// What names the old day in the rule names the new one: a weekday, a "second
/// Tuesday", a day of the month. A rule with several days keeps its others where
/// they are, and one that has the new day already stays as it is: a weekday
/// event moved from Wednesday to Thursday is still every weekday. A rule that
/// names no day moves as a whole, with the start of its series.
///
/// Every two weeks on several weekdays, a day can move into a week between. The
/// others keep their weeks when all of them are in one again once it starts on
/// another day (`WKST`): Tuesday, and the Monday after it. Two days always are.
/// Of three or more, those that aren't go to the nearest week the rule has.
class RruleMove {
  factory RruleMove(String? rrule, {required LocalDate from, required LocalDate to}) {
    final weeks = _Weeks.of(rrule);
    for (final key in const ['BYDAY', 'BYMONTHDAY']) {
      final part = RegExp('\\b$key=([^;]*)', caseSensitive: false).firstMatch(rrule ?? '');
      if (part == null) continue;
      final days = part[1]!.toUpperCase().split(',');
      final old = days.where((n) => _dayNamed(n, from) == n).firstOrNull;
      if (old == null) break;
      final now = _dayNamed(old, to);
      final others = weeks.daysNamed(days.where((n) => n != old), from);
      if (now != old && days.contains(now) && !weeks.together(from, to)) {
        // The same weekday in two weeks: a rule can say that of two days, every
        // two weeks on Tuesday and Friday, when it is every week on Tuesday then.
        final half = weeks.halved(others, to);
        if (half != null && days.length == 2) {
          return RruleMove._(half.writtenIn(rrule!.replaceRange(part.start, part.end, '$key=$now')), from, to, days, old, now, weeks, half);
        }
      }
      if (days.contains(now) && (now != old || weeks.together(from, to))) return RruleMove._(rrule, from, to, days, old, now, weeks, weeks, stays: true);
      final moved = [for (final n in days) n == old ? now : n];
      if (key == 'BYDAY') moved.sort((a, b) => _weekdayOf(a).compareTo(_weekdayOf(b)));
      final after = weeks.keeping(others, to);
      final rule = after.writtenIn(rrule!.replaceRange(part.start, part.end, '$key=${moved.join(',')}'));
      return RruleMove._(_inMonthOf(rule, from, to), from, to, days, old, now, weeks, after);
    }
    return RruleMove._(rrule, from, to, const [], null, null, weeks, weeks);
  }

  RruleMove._(this.rrule, this.from, this.to, this._days, this._old, this._now, this._before, this._after, {this._stays = false});

  final String? rrule;
  final LocalDate from;
  final LocalDate to;

  /// The rule's days before the move, and what the moved one was and is called.
  /// Empty when none of them names [from].
  final List<String> _days;
  final String? _old;
  final String? _now;

  /// The weeks the rule has before the move, counted from [from], and after it,
  /// counted from [to].
  final _Weeks _before;
  final _Weeks _after;

  /// The rule has the new day already.
  final bool _stays;

  String? _nameOf(LocalDate day) => _before.together(from, day) ? _days.where((n) => _dayNamed(n, day) == n).firstOrNull : null;

  /// The new day was one of the rule's others.
  late final bool _taken = _stays && _now != _old;

  /// The whole series moves: its rule has one day, or none, or the moved one
  /// went to where the series has it again (a week later).
  late final bool _whole = _days.length <= 1 || (_stays && _now == _old);

  /// Whether the series has [day] before the move and still has it after.
  bool keeps(LocalDate day) {
    final name = _nameOf(day);
    return !_whole && name != null && (_taken || (name != _old && this.day(day) == day));
  }

  /// Where the series' [day] is after the move.
  LocalDate day(LocalDate day) {
    final name = _nameOf(day);
    if (!_whole && (_taken || name == null)) return day;
    final moved = _whole || name == _old ? day.addDays(from.daysUntil(to)) : day;
    final now = name == _old ? _now : name;
    if (now == null) return moved;
    // The second Wednesday can come before the second Tuesday, and a week can be
    // one the rule doesn't have now.
    for (var k = 0; k <= 7 * _after.every; k++) {
      for (final d in [moved.addDays(k), moved.addDays(-k)]) {
        if (_dayNamed(now, d) == now && _after.together(to, d)) return d;
      }
    }
    return moved;
  }

  /// The first day after the move of the series, or the part of it, that
  /// started on [first]: another of its days can come first now.
  LocalDate start(LocalDate first) {
    if (_taken) return first == from ? to : first;
    final round = [for (var i = 0; i < 7 * _before.every; i++) if (_nameOf(first.addDays(i)) != null) day(first.addDays(i))]..sort();
    return round.firstOrNull ?? first.addDays(from.daysUntil(to));
  }
}

/// The weeks a weekly rule has: every [every]th, starting on [first] (0 is
/// Monday). Any other rule has them all.
@immutable
class _Weeks {
  const _Weeks(this.every, this.first);

  factory _Weeks.of(String? rrule) {
    String? part(String key) => RegExp('\\b$key=([^;]*)', caseSensitive: false).firstMatch(rrule ?? '')?[1]?.toUpperCase();
    final every = part('FREQ') == 'WEEKLY' ? int.tryParse(part('INTERVAL') ?? '') ?? 1 : 1;
    return _Weeks(math.max(every, 1), math.max(_byDayCodes.indexOf(part('WKST') ?? 'MO'), 0));
  }

  final int every;
  final int first;

  static const _monday = LocalDate(1970, 1, 5);

  int _week(LocalDate day) => ((_monday.daysUntil(day) - first) / 7).floor();

  /// Whether a rule that has the week of [a] has that of [b].
  bool together(LocalDate a, LocalDate b) => (_week(a) - _week(b)) % every == 0;

  /// The days called one of [names] in the week of [day].
  List<LocalDate> daysNamed(Iterable<String> names, LocalDate day) => [
        for (var i = 0; i < 7; i++)
          if (day.startOfWeek(first + 1).addDays(i) case final d when names.any((n) => _dayNamed(n, d) == n)) d,
      ];

  /// These weeks, starting on the day that keeps the most of [others] in a week
  /// together with [day]. The nearest one to [first], which stays if it can.
  _Weeks keeping(List<LocalDate> others, LocalDate day) {
    var best = this;
    var most = -1;
    for (final by in const [0, -1, 1, -2, 2, -3, 3]) {
      final weeks = _Weeks(every, (first + by) % 7);
      final kept = others.where((d) => weeks.together(d, day)).length;
      if (kept > most) (best, most) = (weeks, kept);
    }
    return best;
  }

  /// Twice as many weeks, when those have the only one of [others] and [day] in
  /// turn. Null when they don't.
  _Weeks? halved(List<LocalDate> others, LocalDate day) {
    final half = _Weeks(every ~/ 2, first);
    return every.isEven && others.length == 1 && !together(others.single, day) && half.together(others.single, day) ? half : null;
  }

  /// [rule] with these weeks.
  String writtenIn(String rule) {
    final was = _Weeks.of(rule);
    if (was.every != every) {
      // Every week needs neither, and is "Weekly" in the editor then.
      if (every == 1) return rule.replaceAll(RegExp(r';(INTERVAL|WKST)=[^;]*|\b(INTERVAL|WKST)=[^;]*;', caseSensitive: false), '');
      rule = rule.replaceFirst(RegExp(r'\bINTERVAL=[^;]*', caseSensitive: false), 'INTERVAL=$every');
    }
    if (was.first == first) return rule;
    final now = 'WKST=${_byDayCodes[first]}';
    final part = RegExp(r'\bWKST=[^;]*', caseSensitive: false);
    return part.hasMatch(rule) ? rule.replaceFirst(part, now) : '$rule;$now';
  }
}

/// [rrule] as the days of its series are called in a time zone where [from], one
/// of them, is [to]: a Tuesday 8:00 in Tokyo is a Monday in Denver. Unlike a
/// [RruleMove], it takes every day the rule names along, and the start of its
/// weeks when they would come apart: Monday and Friday become Sunday and Thursday.
String? rruleInZone(String? rrule, {required LocalDate from, required LocalDate to}) {
  final by = from.daysUntil(to);
  if (rrule == null || by == 0) return rrule;
  String named(String name) {
    for (var k = 0; k <= 31; k++) {
      for (final d in [from.addDays(k), from.addDays(-k)]) {
        if (_dayNamed(name, d) != name) continue;
        final there = d.addDays(by);
        // The day before the 1st is the last one, whatever its number.
        return _dayNamed(by < 0 && there.month != d.month && !name.startsWith('-') ? '-$name' : name, there);
      }
    }
    return name;
  }

  final weeks = _Weeks.of(rrule);
  var week = const <LocalDate>[];
  final rule = rrule.replaceAllMapped(RegExp(r'\b(BYDAY|BYMONTHDAY)=([^;]*)', caseSensitive: false), (m) {
    final were = m[2]!.toUpperCase().split(',');
    final days = [for (final n in were) named(n)];
    if (m[1]!.toUpperCase() == 'BYDAY') {
      days.sort((a, b) => _weekdayOf(a).compareTo(_weekdayOf(b)));
      week = [for (final d in weeks.daysNamed(were, from)) d.addDays(by)];
    }
    return '${m[1]}=${days.join(',')}';
  });
  return _inMonthOf(weeks.keeping(week, to).writtenIn(rule), from, to);
}

/// A yearly [rule] whose day [from] becomes [to], which can be in another month.
String _inMonthOf(String rule, LocalDate from, LocalDate to) => RegExp(r'\bFREQ=YEARLY\b', caseSensitive: false).hasMatch(rule)
    ? rule.replaceFirst(RegExp('\\bBYMONTH=${from.month}(?=;|\$)', caseSensitive: false), 'BYMONTH=${to.month}')
    : rule;

int _weekdayOf(String name) => _byDayCodes.indexWhere(name.endsWith);

/// [day] named the way [name] names one in a rule: `MO`, `2TU`, `-1FR`, or a day
/// of the month, `13` or `-1`. Counted from the end only in a month's second
/// half, and a fifth weekday is the last one: not every month has five.
String _dayNamed(String name, LocalDate day) {
  final m = RegExp(r'^(-?)(\d*)([A-Z]{2})?$').firstMatch(name);
  if (m == null) return '';
  final weekday = m[3] == null ? '' : _byDayCodes[day.weekday - 1];
  if (m[2]!.isEmpty) return weekday;
  final fromEnd = m[1] == '-' && day.day > 15;
  final before = fromEnd ? day.daysInMonth - day.day : day.day - 1;
  final nth = weekday.isEmpty ? before + 1 : before ~/ 7 + 1;
  return weekday.isNotEmpty && nth == 5 ? '-1$weekday' : '${fromEnd ? '-' : ''}$nth$weekday';
}

const _dayNames = {
  'MO': 'Mon', 'TU': 'Tue', 'WE': 'Wed', 'TH': 'Thu', 'FR': 'Fri', 'SA': 'Sat', 'SU': 'Sun', //
};

/// A short human description of common RRULEs ("Every week on Tue, Thu").
String describeRrule(String? raw) {
  if (raw == null || raw.trim().isEmpty) return 'Does not repeat';
  var body = raw.trim();
  if (body.toUpperCase().startsWith('RRULE:')) body = body.substring(6);
  final map = <String, String>{};
  for (final p in body.split(';')) {
    final i = p.indexOf('=');
    if (i > 0) map[p.substring(0, i).toUpperCase()] = p.substring(i + 1).toUpperCase();
  }
  final interval = int.tryParse(map['INTERVAL'] ?? '1') ?? 1;
  final every = interval == 1 ? 'Every' : 'Every $interval';
  String tail() {
    if (map['COUNT'] != null) return ', ${map['COUNT']} times';
    final u = map['UNTIL'];
    if (u != null && u.length >= 8) return ', until ${u.substring(0, 4)}-${u.substring(4, 6)}-${u.substring(6, 8)}';
    return '';
  }

  switch (map['FREQ']) {
    case 'DAILY':
      return '${interval == 1 ? 'Every day' : '$every days'}${tail()}';
    case 'WEEKLY':
      final days = (map['BYDAY'] ?? '').split(',').where((d) => d.isNotEmpty).toList();
      if (days.length == 5 && !days.contains('SA') && !days.contains('SU')) return 'Every weekday${tail()}';
      final names = days.map((d) => _dayNames[d] ?? d).join(', ');
      return '${interval == 1 ? 'Every week' : '$every weeks'}${names.isEmpty ? '' : ' on $names'}${tail()}';
    case 'MONTHLY':
      if (map['BYMONTHDAY'] != null) return '${interval == 1 ? 'Every month' : '$every months'} on day ${map['BYMONTHDAY']}${tail()}';
      final m = RegExp(r'^(-?\d)(\w\w)$').firstMatch(map['BYDAY'] ?? '');
      if (m != null) {
        const ord = {'1': 'first', '2': 'second', '3': 'third', '4': 'fourth', '-1': 'last'};
        return '${interval == 1 ? 'Every month' : '$every months'} on the ${ord[m[1]] ?? m[1]} ${_dayNames[m[2]] ?? m[2]}${tail()}';
      }
      return '${interval == 1 ? 'Every month' : '$every months'}${tail()}';
    case 'YEARLY':
      return '${interval == 1 ? 'Every year' : '$every years'}${tail()}';
    default:
      return 'Custom repeat';
  }
}

/// Calendar order: by start, all-day first, then by title.
int compareOccurrences(Occurrence a, Occurrence b) {
  final c = a.startMs.compareTo(b.startMs);
  if (c != 0) return c;
  if (a.allDay != b.allDay) return a.allDay ? -1 : 1;
  return a.event.title.compareTo(b.event.title);
}
