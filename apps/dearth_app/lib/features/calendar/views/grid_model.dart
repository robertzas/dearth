import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/calendar.dart';
import '../../../core/data/household.dart';
import '../../../core/format.dart';

/// One column of the time grid: a day (day, 3-day and week views), or one
/// person's day in the People view (FR-CAL-09), where [family] holds the
/// events that have no people.
@immutable
class GridColumn {
  const GridColumn(this.day, {this.person, this.family = false});
  final LocalDate day;
  final Profile? person;
  final bool family;

  bool accepts(Occurrence o) {
    if (person != null) return o.profileIds.contains(person!.id);
    if (family) return o.profileIds.isEmpty;
    return true;
  }

  /// The same lane on another day (a dragged event stays with its person).
  bool sameLane(GridColumn other) => other.person?.id == person?.id && other.family == family;

  String get id => person != null ? '${day.iso}.${person!.id}' : (family ? '${day.iso}.family' : day.iso);
}

/// The People view's lanes for [days]: a Family lane when some event has no
/// people, then one per person. The filter chips choose whose lanes show;
/// pets only get a lane when they have something on.
List<GridColumn> peopleColumns(List<LocalDate> days, List<Profile> family, Set<String> filter, List<Occurrence> occ) {
  final lanes = [
    for (final p in family)
      if ((filter.isEmpty || filter.contains(p.id)) && (p.role != ProfileRole.pet || occ.any((o) => o.profileIds.contains(p.id)))) p,
  ];
  final hasFamily = occ.any((o) => o.profileIds.isEmpty);
  return [
    for (final d in days) ...[
      if (hasFamily) GridColumn(d, family: true),
      for (final p in lanes) GridColumn(d, person: p),
    ],
  ];
}

/// What a time grid shows of some days, a list per column.
@immutable
class GridDays {
  const GridDays({required this.columns, required this.lanesPerDay, required this.allDay, required this.timed, required this.loaded});
  final List<GridColumn> columns;
  final int lanesPerDay;

  /// All-day events, and timed ones that cover the day.
  final List<List<Occurrence>> allDay;
  final List<List<PlacedItem<Occurrence>>> timed;

  /// Whether the events are in: without them the days look free.
  final bool loaded;

  /// The all-day lane's rows; past three it says "+N more".
  int get laneRows => math.min(allDay.fold(0, (m, l) => math.max(m, l.length)), 3);
}

/// [GridDays] of a range, by day or in People lanes: worked out again only when
/// something in it changes, however often the grid is built.
final gridDaysProvider = Provider.autoDispose.family<GridDays, ({DayRange range, bool people})>((ref, of) {
  final range = of.range;
  final time = ref.watch(householdTimeProvider);
  final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
  final events = ref.watch(occurrencesProvider(range));
  final occ = events.value ?? const <Occurrence>[];
  final days = range.dates.toList();
  final columns = of.people ? peopleColumns(days, ref.watch(familyProvider), filter, occ) : [for (final d in days) GridColumn(d)];
  // The People view filters lanes, not events.
  final byDay = groupByDay(of.people ? occ : [for (final o in occ) if (passesFilter(o, filter)) o], range, time);
  bool whole(Occurrence o, LocalDate d) => o.allDay || o.startMs <= time.startOfDayMs(d) && o.endMs >= time.startOfDayMs(d.addDays(1));
  return GridDays(
    columns: columns,
    lanesPerDay: columns.length ~/ days.length,
    allDay: [
      for (final c in columns) [for (final o in byDay[c.day]!) if (c.accepts(o) && whole(o, c.day)) o],
    ],
    timed: [
      for (final c in columns) layoutDay([for (final o in byDay[c.day]!) if (c.accepts(o) && !whole(o, c.day)) _clip(o, c.day, time)], minDuration: 30),
    ],
    loaded: events.hasValue || events.hasError,
  );
});

/// [o]'s part on day [d], in minutes from midnight.
TimedItem<Occurrence> _clip(Occurrence o, LocalDate d, HouseholdTime time) {
  final dayStart = time.startOfDayMs(d);
  final dayEnd = time.startOfDayMs(d.addDays(1));
  final s = math.max(o.startMs, dayStart);
  final e = math.min(o.endMs, dayEnd);
  return TimedItem(o, ((s - dayStart) / 60000).round(), ((e - dayStart) / 60000).round());
}

/// Snaps minutes to the 15-minute grid used by drag and resize (FR-CAL-14).
int snap15(num minutes) => (minutes / 15).round() * 15;

/// A lifted event: where it came from and where the finger has taken it, in
/// minutes from the origin column's midnight (snapped to 15 minutes).
class GridDrag {
  GridDrag({
    required this.occurrence,
    required this.column,
    required this.startMin,
    required this.endMin,
    required this.resize,
    required this.anchor,
    int? newStart,
    int? newEnd,
    int? targetColumn,
  })  : newStart = newStart ?? startMin,
        newEnd = newEnd ?? endMin,
        targetColumn = targetColumn ?? column;

  final Occurrence occurrence;
  final int column;
  final int startMin;
  final int endMin;
  final bool resize;
  final Offset anchor;
  final int newStart;
  final int newEnd;
  final int targetColumn;
  Offset? lastGlobal;

  String get key => occurrence.key;
  bool get changed => newStart != startMin || newEnd != endMin || targetColumn != column;

  GridDrag copyWith({required int newStart, required int newEnd, required int targetColumn}) => GridDrag(
        occurrence: occurrence,
        column: column,
        startMin: startMin,
        endMin: endMin,
        resize: resize,
        anchor: anchor,
        newStart: newStart,
        newEnd: newEnd,
        targetColumn: targetColumn,
      )..lastGlobal = lastGlobal;
}

/// The household-local date and minute of day [minutes] after [day]'s
/// midnight (negative or past 24 h roll into the neighboring days).
(LocalDate, int) wallAt(LocalDate day, int minutes) => (day.addDays((minutes / 1440).floor()), minutes % 1440);

/// "10:15–11:15", with the weekday when the event changes day, or the new
/// length when resizing.
String dragLabel(HouseholdTime time, GridDrag d, List<GridColumn> columns, {required bool h24}) {
  final (date, minute) = wallAt(columns[d.targetColumn].day, d.newStart);
  final startMs = time.msAt(date, minute ~/ 60, minute % 60);
  final minutes = d.newEnd - d.newStart;
  final range = formatTimeRange(time.wall(startMs), time.wall(startMs + minutes * 60000), h24: h24);
  if (d.resize) return '$range · ${formatDuration(minutes)}';
  return d.targetColumn != d.column || date != columns[d.targetColumn].day ? '${weekdayShort(date)} $range' : range;
}
