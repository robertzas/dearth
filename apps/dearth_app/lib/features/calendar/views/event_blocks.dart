import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/calendar.dart';
import '../../../core/data/household.dart';
import '../../../core/format.dart';
import '../event_editor.dart';
import '../event_ops.dart';
import '../event_sheet.dart';
import '../event_visuals.dart';
import 'grid_model.dart';
import 'grid_painters.dart';

typedef LiftCallback = void Function(PlacedItem<Occurrence> placed, LongPressStartDetails details, {required bool resize});

/// One [column] of the grid: its event blocks, and a tap on an empty slot to
/// add an event there.
class DayColumn extends ConsumerWidget {
  const DayColumn({
    super.key,
    required this.column,
    required this.placed,
    required this.hourH,
    required this.ctx,
    required this.lifted,
    required this.onLift,
    required this.onDrag,
    required this.onDrop,
    required this.onCancel,
  });
  final GridColumn column;
  final List<PlacedItem<Occurrence>> placed;
  final double hourH;
  final EventContext ctx;

  /// Key of the event lifted from this column (drawn as a ghost).
  final String? lifted;
  final LiftCallback onLift;
  final ValueChanged<Offset> onDrag;
  final VoidCallback onDrop;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final day = column.day;
    final isToday = ref.watch(todayProvider) == day;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          // Tap an empty slot to add an event there (snapped to 30 min).
          final minute = ((d.localPosition.dy / hourH * 60) ~/ 30 * 30).clamp(0, 23 * 60 + 30);
          showEventEditor(context, ref, draft: EventDraft(
            title: '',
            date: day,
            startMinute: minute,
            profileIds: [?column.person?.id],
            sourceId: ref.read(defaultCalendarProvider)?.id ?? Ids.familyCalendar,
          ));
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (isToday) Positioned.fill(child: ColoredBox(color: t.colors.accent.withValues(alpha: t.colors.isDark ? 0.06 : 0.035))),
            for (final p in placed)
              Builder(builder: (context) {
                final height = math.max((p.endMin - p.startMin) / 60 * hourH - 2, 22 * t.scale);
                final width = p.widthFraction * w - 4 * t.scale;
                return Positioned(
                  top: p.startMin / 60 * hourH + 1,
                  height: height,
                  left: p.leftFraction * w + 2 * t.scale,
                  width: width,
                  child: RawGestureDetector(
                    gestures: {
                      LongPressGestureRecognizer: GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                        () => LongPressGestureRecognizer(duration: const Duration(milliseconds: 600)),
                        (r) => r
                          // Near the bottom edge resizes; anywhere else moves.
                          ..onLongPressStart = (d) {
                            onLift(p, d, resize: d.localPosition.dy > height - math.min(20 * t.scale, height / 3));
                          }
                          ..onLongPressMoveUpdate = (d) {
                            onDrag(d.globalPosition);
                          }
                          ..onLongPressEnd = (_) {
                            onDrop();
                          }
                          ..onLongPressCancel = onCancel,
                      ),
                    },
                    child: _EventBlock(occurrence: p.value, ctx: ctx, height: height, width: width, ghost: lifted == p.value.key),
                  ),
                );
              }),
            if (isToday) Positioned.fill(child: NowLine(hourH: hourH)),
          ],
        ),
      );
    });
  }
}

class _EventBlock extends ConsumerWidget {
  const _EventBlock({required this.occurrence, required this.ctx, required this.height, this.width, this.ghost = false, this.lifted = false, this.timeLabel});
  final Occurrence occurrence;
  final EventContext ctx;
  final double height;

  /// The slot's width, when known: whether the forecast fits beside the time
  /// (a LayoutBuilder per block would defer every block's build to layout).
  final double? width;

  /// The spot a lifted event left (faded).
  final bool ghost;

  /// Drawn under the finger while moving: raised, with a resize grip.
  final bool lifted;

  /// Replaces the time line while dragging (the time it will land on).
  final String? timeLabel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final o = occurrence;
    final p = eventPalette(t, o, ctx.people, ctx.sources);
    final time = ref.watch(householdTimeProvider);
    final h24 = ref.watch(clock24Provider);
    // As many title lines as fit above the time line: narrow lanes wrap
    // titles, and a block never overflows its slot.
    final titleStyle = t.text.label.copyWith(color: p.ink, fontWeight: FontWeight.w800);
    final timeStyle = t.text.caption.copyWith(fontSize: 13 * t.scale, color: p.ink.withValues(alpha: 0.85), fontWeight: lifted ? FontWeight.w800 : null);
    final titleLine = titleStyle.fontSize! * (titleStyle.height ?? 1.25);
    final timeLine = timeStyle.fontSize! * (timeStyle.height ?? 1.25);
    final border = lifted ? 2.0 : 1.0;
    final inner = height - 6 * t.scale - 2 * border; // padding and the border's inset
    final twoRows = inner >= titleLine + timeLine;
    final lines = twoRows ? ((inner - timeLine) / titleLine).floor().clamp(1, 3) : 1;
    final title = Text(o.event.title, style: titleStyle, maxLines: lines, overflow: TextOverflow.ellipsis);
    final times = Text(timeLabel ?? formatTimeRange(time.wall(o.startMs), time.wall(o.endMs), h24: h24), style: timeStyle, maxLines: 1, overflow: TextOverflow.ellipsis);
    final emoji = eventEmoji(o.event, learned: ctx.learned);
    final block = Container(
      decoration: BoxDecoration(
        color: ghost ? p.tint.withValues(alpha: 0.4) : p.tint,
        borderRadius: BorderRadius.circular(10 * t.scale),
        border: Border.all(color: lifted ? p.solid : t.colors.surfaceRaised, width: border),
        boxShadow: lifted ? t.elevation.e2 : null,
      ),
      // The stripe stays inside the rounded corners. A rounded-rect clip
      // inside the border, not Container's clipBehavior: that one clips to
      // the decoration's path, built and tessellated for every block.
      child: ClipRRect(
        borderRadius: BorderRadius.circular(10 * t.scale - border),
        child: Stack(
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StripedEdge(colors: p.stripes, width: 5 * t.scale, radius: 0),
              Expanded(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6 * t.scale, vertical: 3 * t.scale),
                  child: twoRows
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: lines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                              children: [DEmoji(emoji, size: 22 * t.scale), SizedBox(width: 4 * t.scale), Expanded(child: title)],
                            ),
                            // The forecast joins the time where the lane has room
                            // (the width inside the border, stripe and padding).
                            if (timeLabel != null || width == null || width! - 2 * border - 17 * t.scale < 150 * t.scale)
                              times
                            else
                              Row(
                                children: [
                                  Flexible(child: times),
                                  SizedBox(width: 4 * t.scale),
                                  EventWeather(occurrence: o, size: 14 * t.scale, color: p.ink),
                                ],
                              ),
                          ],
                        )
                      // Short and lifted: the time it will land on matters most.
                      : Row(children: [DEmoji(emoji, size: 18 * t.scale), SizedBox(width: 4 * t.scale), Expanded(child: timeLabel != null ? times : title)]),
                ),
              ),
            ],
          ),
          if (lifted)
            Positioned(
              left: 0,
              right: 0,
              bottom: 3 * t.scale,
              child: Center(
                child: Container(width: 28 * t.scale, height: 4 * t.scale, decoration: BoxDecoration(color: p.ink.withValues(alpha: 0.45), borderRadius: t.radius.pill)),
              ),
            ),
        ],
      ),
      ),
    );
    if (lifted) return block;
    return DPressable(
      id: 'event.block.${o.event.id}',
      onTap: () => showEventSheet(context, ref, o),
      semanticLabel: '${o.event.title}, ${formatTime(time.wall(o.startMs), h24: h24)}',
      borderRadius: BorderRadius.circular(10 * t.scale),
      child: block,
    );
  }
}

/// The event under the finger: raised, slightly larger, showing the time it
/// will land on (FR-CAL-14 visual feedback).
class LiftedBlock extends ConsumerWidget {
  const LiftedBlock({super.key, required this.drag, required this.columns, required this.gutter, required this.hourH, required this.ctx});
  final GridDrag drag;
  final List<GridColumn> columns;
  final double gutter;
  final double hourH;
  final EventContext ctx;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final time = ref.watch(householdTimeProvider);
    final h24 = ref.watch(clock24Provider);
    final label = dragLabel(time, drag, columns, h24: h24);
    return IgnorePointer(
      child: LayoutBuilder(builder: (context, box) {
        final colW = (box.maxWidth - gutter) / columns.length;
        final top = math.max(drag.newStart, 0) / 60 * hourH;
        final bottom = math.min(drag.newEnd, 24 * 60) / 60 * hourH;
        return Stack(
          children: [
            Positioned(
              left: gutter + drag.targetColumn * colW,
              width: colW,
              top: top,
              height: math.max(bottom - top, 28 * t.scale),
              child: Transform.scale(
                scale: 1.03,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: 2 * t.scale),
                  child: tid('cal.drag', _EventBlock(occurrence: drag.occurrence, ctx: ctx, height: math.max(bottom - top, 28 * t.scale), lifted: true, timeLabel: label)),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}
