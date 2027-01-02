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
import '../event_sheet.dart';
import '../event_visuals.dart';
import 'all_day_lane.dart';
import 'event_blocks.dart';
import 'grid_headers.dart';
import 'grid_model.dart';
import 'grid_painters.dart';

/// Day, 3-day, week and People time grid (FR-CAL-05/06/09). The hour lines
/// are one cached painter; event blocks are laid out once per data change;
/// only the now-line repaints each minute (SPEC §12.3). It opens with the hours
/// and fills in a column a frame; the days it's paged to are got ready the same
/// way behind the ones on screen, then take their place (SPEC §12.1). A long
/// press lifts an event to move it, or near its bottom edge to resize it
/// (FR-CAL-14).
class TimeGrid extends ConsumerStatefulWidget {
  const TimeGrid({super.key, required this.range, this.people = false});
  final DayRange range;

  /// One lane per person per day (FR-CAL-09).
  final bool people;

  @override
  ConsumerState<TimeGrid> createState() => _TimeGridState();
}

/// Some days of the grid, built over frames: first the all-day lane, then each
/// column. Keeps its widgets, so a part more, or taking the screen, builds
/// nothing again.
class _Page {
  _Page(this.range);
  final DayRange range;

  /// How many parts are in. The web paints them live, when they are shown: there
  /// is nothing to get ready, and a frame each would only draw more often.
  final parts = ValueNotifier<int>(DStillPaint.rasterize ? 0 : 1000);

  (Object, Widget)? _head;
  (Object, Widget)? _body;
  Widget head(Object madeOf, Widget Function() make) => (_head?.$1 == madeOf ? _head! : _head = (madeOf, make())).$2;
  Widget body(Object madeOf, Widget Function() make) => (_body?.$1 == madeOf ? _body! : _body = (madeOf, make())).$2;
}

/// A [part] of a [_Page], once its turn has come.
class _InTurn extends StatelessWidget {
  const _InTurn(this.page, this.part, {required this.child});
  final _Page page;
  final int part;
  final Widget child;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<int>(valueListenable: page.parts, child: child, builder: (context, parts, child) => parts > part ? child! : const SizedBox.shrink());
}

class _TimeGridState extends ConsumerState<TimeGrid> {
  final _scroll = ScrollController();
  final _gridKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _drag = ValueNotifier<GridDrag?>(null);
  Timer? _autoScroll;
  bool _scrolled = false;

  /// The Haptics accessibility setting (FR-SET-04).
  bool get _haptics => ref.read(deviceSettingsProvider).haptics;

  /// The days on screen, and those being got ready to take their place.
  late _Page _shown = _Page(widget.range);
  _Page? _next;
  bool _working = false;
  bool _visible = true;

  // Geometry of the last build, for drag hit-testing.
  List<GridColumn> _columns = const [];
  double _hourH = 64;
  double _gutter = 68;

  @override
  void didUpdateWidget(TimeGrid old) {
    super.didUpdateWidget(old);
    if (widget.range == (_next ?? _shown).range) return;
    if (widget.range == _shown.range) {
      _next = null;
    } else if (_visible) {
      _next = _Page(widget.range);
    } else {
      // Sent to other days from another screen: the old ones must not show first.
      _shown = _Page(widget.range);
      _next = null;
    }
  }

  ({DayRange range, bool people}) _of(_Page p) => (range: p.range, people: widget.people);

  /// Builds what comes next in the next frame, or shows the days that are ready.
  /// Waits for their events, and for a lifted event to land.
  void _getReady() {
    if (_working) return;
    _working = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _working = false;
      if (!mounted) return;
      final page = _next ?? _shown;
      final days = ref.read(gridDaysProvider(_of(page)));
      if (!days.loaded || _drag.value != null) return; // the build that follows takes it up again
      if (page.parts.value <= days.columns.length) {
        // A column a frame while the screen arrives or fills in. Behind the old
        // days nothing moves: three weigh what showing them does, and the new
        // ones are there in half the time.
        page.parts.value += page == _next ? 3 : 1;
        _getReady();
        WidgetsBinding.instance.ensureVisualUpdate(); // no lane to show yet is no reason to stop
      } else if (page == _next) {
        setState(() {
          _shown = page;
          _next = null;
        });
      }
    });
  }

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
      final ok = await ensureGrownUp(context, ref, reason: resize ? 'Resizing events needs a grown-up' : 'Moving events needs a grown-up');
      if (ok && mounted) {
        // The long press is over by the time the PIN is entered: ask for it
        // again, rather than silently doing nothing (FR-CAL-14).
        ref.read(toastProvider).show(resize ? 'Long-press the event again to resize it' : 'Long-press the event again to move it', emoji: '✋');
      }
      return;
    }
    final local = _gridLocal(d.globalPosition);
    if (local == null) return;
    final time = ref.read(householdTimeProvider);
    final day = _columns[column].day;
    final start = time.dateOfMs(o.startMs);
    final startMin = day.daysUntil(start) * 1440 + time.minuteOfDay(o.startMs);
    final duration = ((o.endMs - o.startMs) / 60000).round();
    if (_haptics) unawaited(HapticFeedback.mediumImpact());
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
      if (_haptics) unawaited(HapticFeedback.selectionClick());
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
    if (_haptics) unawaited(HapticFeedback.lightImpact());
    final time = ref.read(householdTimeProvider);
    final o = d.occurrence;
    final (date, minute) = wallAt(_columns[d.targetColumn].day, d.newStart);
    final when = dragLabel(time, d, _columns, h24: ref.read(clock24Provider));
    await moveOccurrence(context, ref, o, date: date, startMinute: minute, durationMinutes: d.newEnd - d.newStart, summary: when, resized: d.resize);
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
    final hourH = (t.isPhone ? 52 : 64) * t.scale;
    final gutter = (t.isPhone ? 44 : 68) * t.scale;
    final ctx = EventContext.watch(ref);
    final occAsync = ref.watch(occurrencesProvider(_shown.range));
    final next = _next;
    // Watching it is what loads the next days; until then there is nothing to build.
    final pages = [_shown, if (next != null && ref.watch(gridDaysProvider(_of(next))).loaded) next];
    final data = [for (final p in pages) ref.watch(gridDaysProvider(_of(p)))];
    final columns = data.first.columns;
    _visible = TickerMode.valuesOf(context).enabled;
    _columns = columns;
    _hourH = hourH;
    _gutter = gutter;
    _getReady();

    if (!occAsync.hasValue) {
      if (occAsync.hasError) {
        return DEmptyState(
          id: 'cal.grid.error',
          emoji: '⚠️',
          title: 'Couldn’t load the calendar',
          message: 'Events couldn’t be read on this device.',
          action: DButton(label: 'Try again', id: 'cal.grid.retry', onPressed: () => ref.invalidate(occurrencesProvider(_shown.range))),
        );
      }
      return _TimeGridLoading(gutter: gutter);
    }

    if (columns.isEmpty) {
      return const DEmptyState(emoji: '👪', title: 'Nobody to show yet', message: 'Add family members in Settings → People to see who’s where.');
    }
    _initialScroll(hourH);
    final dragging = _drag.value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, p) in pages.indexed) Offstage(key: ObjectKey(p), offstage: p != _shown, child: _head(p, data[i], t, gutter, ctx)),
        SizedBox(height: t.space.xs),
        Expanded(
          child: DecoratedBox(
            key: _viewportKey,
            // Rounded card background, but no rounded clip over the scrolling
            // viewport (SPEC §12.3): it re-clips every frame the grid scrolls.
            // SingleChildScrollView clips its own hard edge.
            decoration: BoxDecoration(color: t.colors.surfaceRaised, borderRadius: t.radius.card, border: Border.all(color: t.colors.outline)),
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
                            groupEvery: widget.people && data.first.lanesPerDay < columns.length ? data.first.lanesPerDay : 0,
                            line: t.colors.outline,
                            halfLine: t.colors.outline.withValues(alpha: 0.45),
                            groupLine: t.colors.inkTertiary,
                            label: t.text.caption.copyWith(fontSize: 13 * t.scale, fontWeight: FontWeight.w700),
                            h24: ref.watch(clock24Provider),
                          ),
                        ),
                      ),
                    ),
                    for (final (i, p) in pages.indexed)
                      Positioned.fill(
                        key: ObjectKey(p),
                        left: gutter,
                        child: Offstage(offstage: p != _shown, child: _body(p, data[i], hourH, ctx, p == _shown ? dragging : null)),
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
      ],
    );
  }

  /// The days over the hours, with room for the all-day lane from the start.
  Widget _head(_Page page, GridDays data, DTheme t, double gutter, EventContext ctx) => page.head((data, t, gutter, ctx.people, ctx.sources, ctx.learned), () {
        final days = page.range.dates.toList();
        final rows = data.laneRows;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (widget.people) PeopleHeaders(columns: data.columns, gutter: gutter, days: days) else DayHeaders(days: days, gutter: gutter),
            if (rows > 0)
              SizedBox(
                height: AllDayLane.heightOf(t, rows),
                child: _InTurn(page, 0, child: AllDayLane(columns: data.columns, gutter: gutter, items: data.allDay, ctx: ctx, rows: rows)),
              ),
          ],
        );
      });

  Widget _body(_Page page, GridDays data, double hourH, EventContext ctx, GridDrag? lifted) =>
      page.body((data, hourH, ctx.people, ctx.sources, ctx.learned, lifted?.column, lifted?.key), () => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, c) in data.columns.indexed)
                Expanded(
                  child: _InTurn(
                    page,
                    i + 1,
                    child: DayColumn(
                      column: c,
                      placed: data.timed[i],
                      hourH: hourH,
                      ctx: ctx,
                      lifted: lifted?.column == i ? lifted!.key : null,
                      onLift: (p, d, {required resize}) => _lift(i, p, d, resize: resize),
                      onDrag: _move,
                      onDrop: _drop,
                      onCancel: _cancelDrag,
                    ),
                  ),
                ),
            ],
          ));
}

/// Static grid placeholders while the days' events are read.
class _TimeGridLoading extends StatelessWidget {
  const _TimeGridLoading({required this.gutter});
  final double gutter;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            SizedBox(width: gutter),
            for (var i = 0; i < 3; i++) Expanded(child: Padding(padding: EdgeInsets.all(t.space.xxs), child: const DSkeleton(height: 20))),
          ],
        ),
        SizedBox(height: t.space.xs),
        const Expanded(child: SizedBox.expand(child: DSkeleton())),
      ],
    );
  }
}
