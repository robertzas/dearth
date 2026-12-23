import 'package:dearth_core/dearth_core.dart';
import 'package:material_ui/material_ui.dart';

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
