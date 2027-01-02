import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/calendar.dart';
import '../../../core/data/household.dart';
import '../../../core/format.dart';
import '../agenda_row.dart';
import '../calendar_state.dart';
import '../event_draft.dart';
import '../event_editor.dart';
import '../event_visuals.dart';
import 'painted.dart';

/// Month grid with event chips and "+N" overflow (FR-CAL-07).
class MonthView extends ConsumerWidget {
  const MonthView({super.key, required this.anchor, required this.range});
  final LocalDate anchor;
  final DayRange range;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final c = t.colors;
    final time = ref.watch(householdTimeProvider);
    final today = ref.watch(todayProvider);
    final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
    final occAsync = ref.watch(occurrencesProvider(range));
    final ctx = EventContext.watch(ref);
    final h24 = ref.watch(clock24Provider);

    final base = DefaultTextStyle.of(context).style;
    final caption = base.merge(t.text.caption);
    final label = base.merge(t.text.label);

    return Column(
      children: [
        Row(
          children: [
            for (var i = 0; i < 7; i++)
              Expanded(child: Center(child: Text(weekdayShort(range.start.addDays(i)).toUpperCase(), style: t.text.overline))),
          ],
        ),
        SizedBox(height: t.space.xs),
        Expanded(
          child: DecoratedBox(
            decoration: BoxDecoration(color: c.surfaceRaised, borderRadius: t.radius.card, border: Border.all(color: c.outline)),
            child: occAsync.when(
              data: (occ) {
                final byDay = groupByDay([for (final o in occ) if (passesFilter(o, filter)) o], range, time);
                final days = range.dates.toList();
                return LayoutBuilder(builder: (context, box) {
                  final cellH = box.maxHeight / 6;
                  final chipH = (t.isPhone ? 18 : 26) * t.scale;
                  final headH = (t.isPhone ? 24 : 34) * t.scale;
                  final maxChips = math.max(0, ((cellH - headH - 4) / (chipH + 3 * t.scale)).floor());
                  final cells = <MonthCell>[];
                  final chips = <MonthChip>[];
                  for (final (i, day) in days.indexed) {
                    final items = byDay[day] ?? const <Occurrence>[];
                    final overflow = items.length > maxChips;
                    final shown = overflow ? math.max(0, maxChips - 1) : items.length;
                    cells.add((day: day.day, inMonth: day.month == anchor.month, isToday: day == today, more: items.length - shown));
                    for (final o in items.take(shown)) {
                      final p = eventPalette(t, o, ctx.people, ctx.sources);
                      chips.add((
                        cell: i,
                        emoji: t.isPhone ? null : eventEmoji(o.event, learned: ctx.learned),
                        text: o.allDay || t.isPhone ? o.event.title : '${formatTime(time.wall(o.startMs), h24: h24, compact: true)} ${o.event.title}',
                        fill: o.allDay ? p.solid : p.tint,
                        ink: !o.allDay ? p.ink : (p.solid.computeLuminance() > 0.45 ? const Color(0xFF1E1C24) : Colors.white),
                      ));
                    }
                  }
                  return PaintedTargets(
                    radius: t.radius.card.topLeft,
                    targets: [
                      for (final (i, day) in days.indexed)
                        PaintedTarget(
                          id: 'cal.month.${day.iso}',
                          label: '${longDate(day)}, ${(byDay[day] ?? const []).length} events',
                          box: (size) => Rect.fromLTWH(i % 7 * size.width / 7, i ~/ 7 * size.height / 6, size.width / 7, size.height / 6),
                          onTap: () => showDaySheet(context, ref, day),
                        ),
                    ],
                    // Its own layer: the web paints it live, and the view switcher's
                    // animation would lay every word out again on each frame.
                    child: RepaintBoundary(
                      child: DStillPaint(
                        crisp: true,
                        painter: MonthFace(
                          cells: cells,
                          chips: chips,
                          scale: t.scale,
                          headH: headH,
                          chipH: chipH,
                          line: c.outline,
                          outside: c.surfaceSunken.withValues(alpha: 0.5),
                          accent: c.accent,
                          dayStyle: label.copyWith(fontSize: (t.isPhone ? 13 : 17) * t.scale, fontWeight: FontWeight.w700, color: c.inkPrimary),
                          outsideInk: c.inkTertiary,
                          todayInk: c.onAccent,
                          chipStyle: caption.copyWith(fontSize: (t.isPhone ? 11 : 14) * t.scale, fontWeight: FontWeight.w700),
                          moreStyle: caption.copyWith(fontSize: 13 * t.scale, fontWeight: FontWeight.w800),
                          textScaler: MediaQuery.textScalerOf(context),
                          ratio: MediaQuery.devicePixelRatioOf(context),
                        ),
                      ),
                    ),
                  );
                });
              },
              loading: () => const _MonthLoading(),
              error: (_, _) => DEmptyState(
                id: 'cal.month.error',
                emoji: '⚠️',
                title: 'Couldn’t load the calendar',
                message: 'Events couldn’t be read on this device.',
                action: DButton(label: 'Try again', id: 'cal.month.retry', onPressed: () => ref.invalidate(occurrencesProvider(range))),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Static grid placeholders while the month's events are read.
class _MonthLoading extends StatelessWidget {
  const _MonthLoading();

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    return LayoutBuilder(builder: (context, box) {
      return Column(
        children: [
          for (var r = 0; r < 6; r++)
            Expanded(
              child: Row(
                children: [
                  for (var d = 0; d < 7; d++)
                    Expanded(child: Padding(padding: EdgeInsets.all(t.space.xxs), child: const DSkeleton())),
                ],
              ),
            ),
        ],
      );
    });
  }
}

/// A day of the month grid, and how many of its events don't fit.
typedef MonthCell = ({int day, bool inMonth, bool isToday, int more});

/// An event's chip in the grid's [cell]th day.
typedef MonthChip = ({int cell, String? emoji, String text, Color fill, Color ink});

/// The month's 42 days with their numbers, event chips and "+N", in one
/// painter: as widgets they were 2,400 built in one frame, the slowest thing
/// after opening the week (SPEC §12.1). The taps and the words for screen
/// readers are the [PaintedTargets] over it.
class MonthFace extends CustomPainter {
  MonthFace({
    required this.cells,
    required this.chips,
    required this.scale,
    required this.headH,
    required this.chipH,
    required this.line,
    required this.outside,
    required this.accent,
    required this.dayStyle,
    required this.outsideInk,
    required this.todayInk,
    required this.chipStyle,
    required this.moreStyle,
    required this.textScaler,
    required this.ratio,
  }) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late

  final List<MonthCell> cells;

  /// In cell order, each cell's from the top.
  final List<MonthChip> chips;
  final double scale, headH, chipH;
  final Color line, outside, accent, outsideInk, todayInk;
  final TextStyle dayStyle, chipStyle, moreStyle;
  final TextScaler textScaler;
  final double ratio;

  Object get _look => (scale, headH, chipH, line, outside, accent, (outsideInk, todayInk, dayStyle, chipStyle, moreStyle, textScaler, ratio));

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width / 7, h = size.height / 6;
    final pad = 3 * scale;
    final fill = Paint();
    final next = List.filled(cells.length, 0); // chips drawn in each cell
    for (final (i, cell) in cells.indexed) {
      final lastCol = i % 7 == 6, lastRow = i ~/ 7 == 5;
      final r = Rect.fromLTWH(i % 7 * w, i ~/ 7 * h, w, h);
      if (!cell.inMonth) canvas.drawRect(r, fill..color = outside);
      fill.color = line;
      if (!lastCol) canvas.drawRect(Rect.fromLTWH(r.right - 1, r.top, 1, h), fill);
      if (!lastRow) canvas.drawRect(Rect.fromLTWH(r.left, r.bottom - 1, w, 1), fill);
      final disc = headH * 0.92;
      final center = r.topLeft + Offset(pad + disc / 2, pad + disc / 2);
      if (cell.isToday) canvas.drawCircle(center, disc / 2, fill..color = accent);
      final number = paintedText('${cell.day}', dayStyle.copyWith(color: cell.isToday ? todayInk : (cell.inMonth ? null : outsideInk), fontWeight: cell.isToday ? FontWeight.w800 : null), textScaler);
      number
        ..paint(canvas, center - Offset(number.width / 2, number.height / 2))
        ..dispose();
    }
    final radius = Radius.circular(6 * scale);
    final icon = chipH * 0.7;
    for (final chip in chips) {
      final i = chip.cell;
      final box = Rect.fromLTWH(
        i % 7 * w + pad,
        i ~/ 7 * h + pad + headH + next[i]++ * (chipH + pad),
        w - 2 * pad - (i % 7 == 6 ? 0 : 1),
        chipH,
      );
      canvas.drawRRect(RRect.fromRectAndRadius(box, radius), fill..color = chip.fill);
      var x = box.left + 4 * scale;
      final emoji = chip.emoji;
      if (emoji != null) {
        EmojiImages.paint(canvas, emoji, Rect.fromLTWH(x, box.top + (chipH - icon) / 2, icon, icon), ratio);
        x += icon + pad;
      }
      final room = Rect.fromLTRB(x, box.top, box.right - 4 * scale, box.bottom);
      final text = paintedText(chip.text, chipStyle.copyWith(color: chip.ink), textScaler);
      final clip = text.width > room.width;
      if (clip) {
        canvas
          ..save()
          ..clipRect(room);
      }
      text
        ..paint(canvas, Offset(x, box.top + (chipH - text.height) / 2))
        ..dispose();
      if (clip) canvas.restore();
    }
    for (final (i, cell) in cells.indexed) {
      if (cell.more == 0) continue;
      paintedText('+${cell.more}', moreStyle, textScaler)
        ..paint(canvas, Offset(i % 7 * w + pad + 4 * scale, i ~/ 7 * h + pad + headH + next[i] * (chipH + pad)))
        ..dispose();
    }
  }

  @override
  bool shouldRepaint(MonthFace old) => old._look != _look || !listEquals(old.cells, cells) || !listEquals(old.chips, chips);
}

/// A day's events in a sheet (month view taps; FR-CAL-07).
Future<void> showDaySheet(BuildContext context, WidgetRef ref, LocalDate day) => showDSheet<void>(
      context,
      title: longDate(day),
      id: 'cal.daysheet',
      builder: (sheet) => Consumer(builder: (context, ref, _) {
        final t = DTheme.of(context);
        final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
        final occAsync = ref.watch(occurrencesProvider(DayRange.single(day)));
        final ctx = EventContext.watch(ref);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            occAsync.when(
              data: (occ) {
                final items = [for (final o in occ) if (passesFilter(o, filter)) o];
                if (items.isEmpty) return const DEmptyState(emoji: '🗓️', title: 'A free day', message: 'Nothing planned yet.', compact: true);
                return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [for (final o in items) AgendaRow(occurrence: o, ctx: ctx)]);
              },
              loading: () => Column(
                children: [
                  for (var i = 0; i < 3; i++) Padding(padding: EdgeInsets.only(bottom: t.space.sm), child: DSkeleton(height: 52 * t.scale)),
                ],
              ),
              error: (_, _) => DEmptyState(
                id: 'cal.daysheet.error',
                emoji: '⚠️',
                title: 'Couldn’t load this day',
                message: 'Events couldn’t be read on this device.',
                compact: true,
                action: DButton(label: 'Try again', id: 'cal.daysheet.retry', onPressed: () => ref.invalidate(occurrencesProvider(DayRange.single(day)))),
              ),
            ),
            SizedBox(height: t.space.md),
            Row(
              children: [
                Expanded(
                  child: DButton(
                    label: 'Open day',
                    tone: DButtonTone.neutral,
                    expand: true,
                    id: 'cal.daysheet.open',
                    onPressed: () {
                      Navigator.of(sheet).pop();
                      ref.read(calNavProvider.notifier).show(day, view: CalView.day);
                    },
                  ),
                ),
                SizedBox(width: t.space.sm),
                Expanded(
                  child: DButton(
                    label: 'Add event',
                    icon: Icons.add_rounded,
                    expand: true,
                    id: 'cal.daysheet.add',
                    onPressed: () {
                      Navigator.of(sheet).pop();
                      showEventEditor(context, ref, draft: EventDraft(title: '', date: day, sourceId: ref.read(defaultCalendarProvider)?.id ?? Ids.familyCalendar));
                    },
                  ),
                ),
              ],
            ),
          ],
        );
      }),
    );
