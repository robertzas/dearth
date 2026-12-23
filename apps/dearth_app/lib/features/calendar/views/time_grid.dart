import 'dart:async';
import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/grown_up.dart';
import '../../../core/data/calendar.dart';
import '../../../core/data/household.dart';
import '../../../core/providers.dart';
import '../event_ops.dart';
import '../event_sheet.dart';
import '../event_visuals.dart';
import 'all_day_lane.dart';
import 'event_blocks.dart';
import 'grid_headers.dart';
import 'grid_model.dart';
import 'grid_painters.dart';

/// Day, 3-day, week and People time grid (FR-CAL-05/06/09). The hour lines
/// are one cached painter; event blocks are laid out once per data change;
/// only the now-line repaints each minute (SPEC §12.3). A long press lifts
/// an event to move it, or near its bottom edge to resize it (FR-CAL-14).
class TimeGrid extends ConsumerStatefulWidget {
  const TimeGrid({super.key, required this.range, this.people = false});
  final DayRange range;

  /// One lane per person per day (FR-CAL-09).
  final bool people;

  @override
  ConsumerState<TimeGrid> createState() => _TimeGridState();
}

class _TimeGridState extends ConsumerState<TimeGrid> {
  final _scroll = ScrollController();
  final _gridKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _drag = ValueNotifier<GridDrag?>(null);
  Timer? _autoScroll;
  bool _scrolled = false;

  // Geometry of the last build, for drag hit-testing.
  List<GridColumn> _columns = const [];
  double _hourH = 64;
  double _gutter = 68;

  @override
  void dispose() {
    _autoScroll?.cancel();
    _drag.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _initialScroll(double hourH) {
    // Wait for the household's time zone; the first frames may still be UTC.
    if (_scrolled || !ref.read(householdProvider).hasValue) return;
    _scrolled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      final time = ref.read(householdTimeProvider);
      final today = ref.read(todayProvider);
      // Open on a whole hour, with its line a little below the top edge so
      // the hour label (centered on the line) isn't clipped.
      final hour = widget.range.contains(today) ? (time.minuteOfDay(time.nowMs()) - 90) ~/ 60 : 7;
      _scroll.jumpTo((hour * hourH - hourH * 0.2).clamp(0, _scroll.position.maxScrollExtent));
    });
  }

  // ─────────────────────────── Drag & resize ────────────────────────────

  Offset? _gridLocal(Offset global) {
    final box = _gridKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.globalToLocal(global);
  }

  Future<void> _lift(int column, PlacedItem<Occurrence> placed, LongPressStartDetails d, {required bool resize}) async {
    final o = placed.value;
    final source = ref.read(calendarSourceMapProvider)[o.event.sourceId];
    if (source != null && !source.writable) {
      ref.read(toastProvider).show('“${source.name}” is read-only', emoji: '🔒');
      return;
    }
    if (!ref.read(grownUpProvider.notifier).isOpen) {
      await ensureGrownUp(context, ref, reason: 'Moving events needs a grown-up');
      return;
    }
    final local = _gridLocal(d.globalPosition);
    if (local == null) return;
    final time = ref.read(householdTimeProvider);
    final day = _columns[column].day;
    final start = time.dateOfMs(o.startMs);
    final startMin = day.daysUntil(start) * 1440 + time.minuteOfDay(o.startMs);
    final duration = ((o.endMs - o.startMs) / 60000).round();
    unawaited(HapticFeedback.mediumImpact());
    setState(() => _drag.value = GridDrag(occurrence: o, column: column, startMin: startMin, endMin: startMin + duration, resize: resize, anchor: local));
  }

  void _move(Offset global) {
    final d = _drag.value;
    final local = _gridLocal(global);
    if (d == null || local == null) return;
    d.lastGlobal = global;
    final dy = (local.dy - d.anchor.dy) / _hourH * 60;
    final int start;
    final int end;
    if (d.resize) {
      start = d.startMin;
      end = snap15(d.endMin + dy).clamp(math.max(d.startMin, 0) + 15, 24 * 60);
    } else {
      final duration = d.endMin - d.startMin;
      start = snap15(d.startMin + dy).clamp(math.min(d.startMin, 0), 24 * 60 - 15);
      end = start + duration;
    }
    // Days follow the finger across columns; a lane keeps its person.
    var column = d.column;
    if (!d.resize && _columns.length > 1) {
      final box = _gridKey.currentContext!.findRenderObject()! as RenderBox;
      final colW = (box.size.width - _gutter) / _columns.length;
      final under = ((local.dx - _gutter) / colW).floor().clamp(0, _columns.length - 1);
      final origin = _columns[d.column];
      if (_columns[under].sameLane(origin)) column = under;
    }
    if (start != d.newStart || end != d.newEnd || column != d.targetColumn) {
      unawaited(HapticFeedback.selectionClick());
      _drag.value = d.copyWith(newStart: start, newEnd: end, targetColumn: column);
    }
    _edgeScroll(global);
  }

  /// Scrolls while the finger rests near the top or bottom edge.
  void _edgeScroll(Offset global) {
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final y = box.globalToLocal(global).dy;
    final edge = 56 * DTheme.of(context).scale;
    final dir = y < edge ? -1 : (y > box.size.height - edge ? 1 : 0);
    if (dir == 0) {
      _autoScroll?.cancel();
      _autoScroll = null;
      return;
    }
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      final d = _drag.value;
      if (d == null || !_scroll.hasClients) return;
      final p = _scroll.position;
      final next = (p.pixels + dir * 9).clamp(0.0, p.maxScrollExtent);
      if (next == p.pixels) return;
      _scroll.jumpTo(next);
      _move(d.lastGlobal ?? global);
    });
  }

  Future<void> _drop() async {
    _autoScroll?.cancel();
    _autoScroll = null;
    final d = _drag.value;
    setState(() => _drag.value = null);
    if (d == null || !d.changed) return;
    unawaited(HapticFeedback.lightImpact());
    final time = ref.read(householdTimeProvider);
    final o = d.occurrence;
    final (date, minute) = wallAt(_columns[d.targetColumn].day, d.newStart);
    final moved = EventDraft.fromOccurrence(o, time).copyWith(date: date, startMinute: minute, durationMinutes: d.newEnd - d.newStart);
    final when = dragLabel(time, d, _columns, h24: ref.read(clock24Provider));
    await moveOccurrence(context, ref, o, moved, summary: when, resized: d.resize);
  }

  void _cancelDrag() {
    _autoScroll?.cancel();
    _autoScroll = null;
    if (_drag.value != null) setState(() => _drag.value = null);
  }

  // ────────────────────────────── Build ─────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final range = widget.range;
    final hourH = (t.isPhone ? 52 : 64) * t.scale;
    final gutter = (t.isPhone ? 44 : 68) * t.scale;
    final time = ref.watch(householdTimeProvider);
    final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
    final occ = ref.watch(occurrencesProvider(range)).value ?? const <Occurrence>[];
    final ctx = EventContext.watch(ref);
    final days = range.dates.toList();
    final columns = widget.people ? peopleColumns(days, ref.watch(familyProvider), filter, occ) : [for (final d in days) GridColumn(d)];
    // The People view filters lanes, not events.
    final visible = widget.people ? occ : [for (final o in occ) if (passesFilter(o, filter)) o];
    final byDay = groupByDay(visible, range, time);

    final allDay = [
      for (final c in columns) [for (final o in byDay[c.day]!) if (c.accepts(o) && (o.allDay || _coversWholeDay(o, c.day, time))) o],
    ];
    final timed = [
      for (final c in columns)
        layoutDay([
          for (final o in byDay[c.day]!)
            if (c.accepts(o) && !o.allDay && !_coversWholeDay(o, c.day, time)) _clip(o, c.day, time),
        ], minDuration: 30),
    ];
    final maxAllDay = allDay.fold<int>(0, (m, l) => math.max(m, l.length));
    _columns = columns;
    _hourH = hourH;
    _gutter = gutter;
    _initialScroll(hourH);

    if (columns.isEmpty) {
      return const DEmptyState(emoji: '👪', title: 'Nobody to show yet', message: 'Add family members in Settings → People to see who’s where.');
    }
    final lanesPerDay = columns.length ~/ days.length;
    final dragging = _drag.value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.people) PeopleHeaders(columns: columns, gutter: gutter, days: days) else DayHeaders(days: days, gutter: gutter),
        if (maxAllDay > 0) AllDayLane(columns: columns, gutter: gutter, items: allDay, ctx: ctx, rows: math.min(maxAllDay, 3)),
        SizedBox(height: t.space.xs),
        Expanded(
          child: DecoratedBox(
            key: _viewportKey,
            decoration: BoxDecoration(color: t.colors.surfaceRaised, borderRadius: t.radius.card, border: Border.all(color: t.colors.outline)),
            child: ClipRRect(
              borderRadius: t.radius.card,
              child: SingleChildScrollView(
                controller: _scroll,
                // A lifted event owns the finger; the grid scrolls at the edges.
                physics: dragging != null ? const NeverScrollableScrollPhysics() : null,
                child: SizedBox(
                  key: _gridKey,
                  height: hourH * 24,
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: RepaintBoundary(
                          child: CustomPaint(
                            painter: GridPainter(
                              hourH: hourH,
                              gutter: gutter,
                              columns: columns.length,
                              groupEvery: widget.people && days.length > 1 ? lanesPerDay : 0,
                              line: t.colors.outline,
                              halfLine: t.colors.outline.withValues(alpha: 0.45),
                              groupLine: t.colors.inkTertiary,
                              label: t.text.caption.copyWith(fontSize: 13 * t.scale, fontWeight: FontWeight.w700),
                              h24: ref.watch(clock24Provider),
                            ),
                          ),
                        ),
                      ),
                      Positioned.fill(
                        left: gutter,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (i, c) in columns.indexed)
                              Expanded(
                                child: DayColumn(
                                  column: c,
                                  placed: timed[i],
                                  hourH: hourH,
                                  ctx: ctx,
                                  lifted: dragging?.column == i ? dragging!.key : null,
                                  onLift: (p, d, {required resize}) => _lift(i, p, d, resize: resize),
                                  onDrag: _move,
                                  onDrop: _drop,
                                  onCancel: _cancelDrag,
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (dragging != null)
                        Positioned.fill(
                          child: ValueListenableBuilder<GridDrag?>(
                            valueListenable: _drag,
                            builder: (context, d, _) => d == null ? const SizedBox.shrink() : LiftedBlock(drag: d, columns: columns, gutter: gutter, hourH: hourH, ctx: ctx),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  static bool _coversWholeDay(Occurrence o, LocalDate d, HouseholdTime time) =>
      !o.allDay && o.startMs <= time.startOfDayMs(d) && o.endMs >= time.startOfDayMs(d.addDays(1));

  static TimedItem<Occurrence> _clip(Occurrence o, LocalDate d, HouseholdTime time) {
    final dayStart = time.startOfDayMs(d);
    final dayEnd = time.startOfDayMs(d.addDays(1));
    final s = math.max(o.startMs, dayStart);
    final e = math.min(o.endMs, dayEnd);
    return TimedItem(o, ((s - dayStart) / 60000).round(), ((e - dayStart) / 60000).round());
  }
}
