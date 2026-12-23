import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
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

/// One [column] of the grid: a picture of its event blocks, and what a finger
/// and a screen reader find there. A tap opens an event or adds one to an empty
/// slot; a long press lifts an event.
class DayColumn extends ConsumerStatefulWidget {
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
  ConsumerState<DayColumn> createState() => _DayColumnState();
}

class _DayColumnState extends ConsumerState<DayColumn> {
  /// The last build's blocks, in the order of [DayColumn.placed].
  List<BlockFace> _blocks = const [];

  /// The event under the finger, and its highlight (kept to fade out).
  Occurrence? _down;
  final _highlight = ValueNotifier<({Rect box, bool on})?>(null);

  @override
  void dispose() {
    _highlight.dispose();
    super.dispose();
  }

  int? _blockAt(Offset p) {
    final i = _blocks.lastIndexWhere((b) => b.box.contains(p));
    return i < 0 ? null : i;
  }

  void _press(Offset p) {
    final i = _blockAt(p);
    _down = i == null ? null : widget.placed[i].value;
    if (i != null) _highlight.value = (box: _blocks[i].box, on: true);
  }

  void _release() {
    if (_highlight.value case final h?) _highlight.value = (box: h.box, on: false);
  }

  void _tap(Offset p) {
    _release();
    if (_down case final o?) {
      showEventSheet(context, ref, o);
      return;
    }
    // An empty slot: add an event there (snapped to 30 min).
    showEventEditor(context, ref, draft: EventDraft(
      title: '',
      date: widget.column.day,
      startMinute: ((p.dy / widget.hourH * 60) ~/ 30 * 30).clamp(0, 23 * 60 + 30),
      profileIds: [?widget.column.person?.id],
      sourceId: ref.read(defaultCalendarProvider)?.id ?? Ids.familyCalendar,
    ));
  }

  void _lift(LongPressStartDetails d) {
    final i = _blockAt(d.localPosition);
    if (i == null) return;
    final box = _blocks[i].box;
    // Near the bottom edge resizes; anywhere else moves.
    widget.onLift(widget.placed[i], d, resize: box.bottom - d.localPosition.dy < math.min(20 * DTheme.of(context).scale, box.height / 3));
  }

  /// An event for screen readers, tests and the mouse's cursor. The gestures
  /// are the column's: a detector, its recognizers and press feedback for every
  /// event cost about what drawing them all does.
  Widget _spoken(Occurrence o, String label, String? forecast, double scale) {
    // Near where the painter put it, which only the painter knows.
    final sky = forecast == null
        ? null
        : Align(
            alignment: Alignment.bottomRight,
            child: tid('event.weather.${o.event.id}', Semantics(label: forecast, child: SizedBox(width: 48 * scale, height: 20 * scale))),
          );
    return Semantics(
      container: true,
      button: true,
      identifier: 'event.block.${o.event.id}',
      label: label,
      onTap: () => showEventSheet(context, ref, o),
      child: kHasMouse ? MouseRegion(cursor: SystemMouseCursors.click, child: sky) : sky,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final isToday = ref.watch(todayProvider) == widget.column.day;
    final time = ref.watch(householdTimeProvider);
    final h24 = ref.watch(clock24Provider);
    final imperial = ref.watch(imperialProvider);
    final forecast = watchEventForecasts(ref);
    final look = _lookOf(context);
    final radius = BorderRadius.circular(10 * t.scale);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final blocks = <BlockFace>[];
      final said = <String?>[]; // each block's forecast, in words
      for (final p in widget.placed) {
        final o = p.value;
        final width = p.widthFraction * w - 4 * t.scale;
        // The forecast joins the time where the lane has room for both.
        final f = width - 2 - 17 * t.scale < 150 * t.scale ? null : forecast(o);
        final palette = eventPalette(t, o, widget.ctx.people, widget.ctx.sources);
        said.add(f == null ? null : 'Forecast: ${describeEventForecast(f, imperial: imperial, separator: ', ')}');
        blocks.add(BlockFace(
          box: Rect.fromLTWH(
            p.leftFraction * w + 2 * t.scale,
            p.startMin / 60 * widget.hourH + 1,
            width,
            math.max((p.endMin - p.startMin) / 60 * widget.hourH - 2, 22 * t.scale),
          ),
          emoji: eventEmoji(o.event, learned: widget.ctx.learned),
          title: o.event.title,
          times: formatTimeRange(time.wall(o.startMs), time.wall(o.endMs), h24: h24),
          forecast: f == null ? null : (emoji: f.emoji, temp: formatTemp(f.tempC ?? f.highC, imperial: imperial)),
          tint: palette.tint,
          ink: palette.ink,
          stripes: palette.stripes,
          ghost: widget.lifted == o.key,
        ));
      }
      _blocks = blocks;
      // Only the hours that have blocks: an image of all 24 is memory for nothing.
      final top = blocks.fold(double.infinity, (y, b) => math.min(y, b.box.top));
      final bottom = blocks.fold(0.0, (y, b) => math.max(y, b.box.bottom));
      final face = BlocksFace(blocks: blocks, top: top, look: look);
      return RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          TapGestureRecognizer: GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            TapGestureRecognizer.new,
            (r) => r
              ..onTapDown = ((d) => _press(d.localPosition))
              ..onTapUp = ((d) => _tap(d.localPosition))
              ..onTapCancel = _release,
          ),
          _BlockLongPress: GestureRecognizerFactoryWithHandlers<_BlockLongPress>(
            _BlockLongPress.new,
            (r) => r
              ..onBlock = ((p) => _blockAt(p) != null)
              ..onLongPressStart = _lift
              ..onLongPressMoveUpdate = ((d) => widget.onDrag(d.globalPosition))
              ..onLongPressEnd = ((_) => widget.onDrop())
              ..onLongPressCancel = widget.onCancel,
          ),
        },
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            if (isToday) Positioned.fill(child: ColoredBox(color: t.colors.accent.withValues(alpha: t.colors.isDark ? 0.06 : 0.035))),
            if (blocks.isNotEmpty)
              Positioned(
                left: 0,
                right: 0,
                top: top,
                height: bottom - top,
                // Its own layer: the web paints it live (see MonthFace). Shared
                // by what it shows, so coming back to a week finds its picture.
                child: RepaintBoundary(child: DStillPaint(crisp: true, shareKey: face, painter: face)),
              ),
            for (final (i, b) in blocks.indexed)
              Positioned.fromRect(rect: b.box, child: _spoken(widget.placed[i].value, '${b.title}, ${b.times}', said[i], t.scale)),
            Positioned.fill(
              child: IgnorePointer(
                child: ValueListenableBuilder(
                  valueListenable: _highlight,
                  builder: (context, h, _) => h == null
                      ? const SizedBox.shrink()
                      : Stack(
                          clipBehavior: Clip.none,
                          children: [
                            Positioned.fromRect(
                              rect: h.box,
                              child: DAnimatedBox(
                                decoration: BoxDecoration(color: t.colors.inkPrimary.withValues(alpha: !h.on ? 0 : (t.colors.isDark ? 0.10 : 0.06)), borderRadius: radius),
                              ),
                            ),
                          ],
                        ),
                ),
              ),
            ),
            if (isToday) Positioned.fill(child: NowLine(hourH: widget.hourH)),
          ],
        ),
      );
    });
  }
}

/// A long press (600 ms) that only an event answers: on an empty slot the tap
/// keeps its time, however long the finger stays.
class _BlockLongPress extends LongPressGestureRecognizer {
  _BlockLongPress() : super(duration: const Duration(milliseconds: 600));
  late bool Function(Offset local) onBlock;

  @override
  bool isPointerAllowed(PointerDownEvent event) => onBlock(event.localPosition) && super.isPointerAllowed(event);
}

/// An event's block as [BlocksFace] draws it, [box] in its column. Equal by
/// value: rebuilding a column doesn't paint it again, a new hour's forecast does.
@immutable
class BlockFace {
  const BlockFace({
    required this.box,
    required this.emoji,
    required this.title,
    required this.times,
    required this.forecast,
    required this.tint,
    required this.ink,
    required this.stripes,
    required this.ghost,
  });
  final Rect box;
  final String emoji;
  final String title;
  final String times;
  final ({String emoji, String temp})? forecast;
  final Color tint;
  final Color ink;
  final List<Color> stripes;

  /// The spot a lifted event left (faded).
  final bool ghost;

  Object get _look => (box, emoji, title, times, forecast, tint, ink, ghost);

  @override
  bool operator ==(Object other) => other is BlockFace && other._look == _look && listEquals(other.stripes, stripes);

  @override
  int get hashCode => _look.hashCode;
}

/// What a grid's blocks share.
typedef BlockLook = ({double scale, Color border, TextStyle title, TextStyle times, TextStyle temp, TextScaler textScaler, double ratio});

BlockLook _lookOf(BuildContext context) {
  final t = DTheme.of(context);
  final base = DefaultTextStyle.of(context).style;
  final caption = base.merge(t.text.caption);
  return (
    scale: t.scale,
    border: t.colors.surfaceRaised,
    title: base.merge(t.text.label).copyWith(fontWeight: FontWeight.w800),
    times: caption.copyWith(fontSize: 13 * t.scale),
    temp: caption.copyWith(fontSize: 14 * 0.72 * t.scale, fontWeight: FontWeight.w800),
    textScaler: MediaQuery.textScalerOf(context),
    ratio: MediaQuery.devicePixelRatioOf(context),
  );
}

/// How many lines of an event's title fit over its time in [room] pixels of
/// height; 0 when there is only room for one row.
int _titleLines(double room, TextStyle title, TextStyle times) {
  double line(TextStyle s) => s.fontSize! * (s.height ?? 1.25);
  return room < line(title) + line(times) ? 0 : ((room - line(times)) / line(title)).floor().clamp(1, 3);
}

/// A column's event blocks in one painter: tint, border, a stripe per person,
/// emoji, title, time and forecast. As widgets they were 36 an event, three
/// quarters of what opening or paging a week built in one frame (SPEC §12.1).
/// The taps and the words for screen readers are the [_BlockTarget]s over it.
class BlocksFace extends CustomPainter {
  BlocksFace({required this.blocks, required this.top, required this.look}) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late

  final List<BlockFace> blocks;

  /// Where the picture starts in the column.
  final double top;
  final BlockLook look;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.translate(0, -top);
    final s = look.scale;
    final radius = Radius.circular(10 * s);
    final fill = Paint();
    for (final b in blocks) {
      final outer = RRect.fromRectAndRadius(b.box, radius);
      final inner = outer.deflate(1);
      canvas
        ..drawRRect(outer.deflate(0.5), fill..color = b.ghost ? b.tint.withValues(alpha: 0.4) : b.tint)
        ..drawDRRect(outer, inner, fill..color = look.border)
        ..save()
        ..clipRRect(inner);
      final stripe = inner.height / b.stripes.length;
      for (final (i, color) in b.stripes.indexed) {
        canvas.drawRect(Rect.fromLTWH(inner.left, inner.top + i * stripe, 5 * s, stripe), fill..color = color);
      }
      _words(canvas, b, Rect.fromLTRB(inner.left + 11 * s, inner.top + 3 * s, inner.right - 6 * s, inner.bottom - 3 * s));
      canvas.restore();
    }
  }

  void _words(Canvas canvas, BlockFace b, Rect room) {
    final s = look.scale, gap = 4 * s;
    final lines = _titleLines(room.height, look.title, look.times);
    final icon = (lines == 0 ? 18 : 22) * s;
    final title = _text(b.title, look.title.copyWith(color: b.ink), room.width - icon - gap, lines: math.max(lines, 1));
    // Beside a title that may wrap, the emoji stays with its first line.
    final row = lines == 0 ? room.height : math.max(icon, title.height);
    final middle = room.top + row / 2;
    EmojiImages.paint(canvas, b.emoji, Rect.fromLTWH(room.left, lines > 1 ? room.top : middle - icon / 2, icon, icon), look.ratio);
    title
      ..paint(canvas, Offset(room.left + icon + gap, lines > 1 ? room.top : middle - title.height / 2))
      ..dispose();
    if (lines == 0) return;

    final f = b.forecast;
    final sky = 14 * s, skyGap = sky * 0.12;
    final temp = f == null ? null : _text(f.temp, look.temp.copyWith(color: b.ink), room.width);
    final times = _text(b.times, look.times.copyWith(color: b.ink.withValues(alpha: 0.85)), room.width - (temp == null ? 0 : gap + sky + skyGap + temp.width));
    final below = room.top + row + math.max(times.height, math.max(temp?.height ?? 0, temp == null ? 0 : sky)) / 2;
    times.paint(canvas, Offset(room.left, below - times.height / 2));
    if (temp != null) {
      final x = room.left + times.width + gap;
      EmojiImages.paint(canvas, f!.emoji, Rect.fromLTWH(x, below - sky / 2, sky, sky), look.ratio);
      temp
        ..paint(canvas, Offset(x + sky + skyGap, below - temp.height / 2))
        ..dispose();
    }
    times.dispose();
  }

  TextPainter _text(String text, TextStyle style, double width, {int lines = 1}) => TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        maxLines: lines,
        ellipsis: '…',
        textScaler: look.textScaler,
      )..layout(maxWidth: math.max(0, width));

  @override
  bool shouldRepaint(BlocksFace old) => old != this;

  @override
  bool operator ==(Object other) => other is BlocksFace && other.top == top && other.look == look && listEquals(other.blocks, blocks);

  @override
  late final int hashCode = Object.hash(top, look, Object.hashAll(blocks));
}

/// An event under the finger, as [BlocksFace] draws it but raised, with the
/// time it will land on and a resize grip.
class _EventBlock extends StatelessWidget {
  const _EventBlock({required this.occurrence, required this.ctx, required this.height, required this.timeLabel});
  final Occurrence occurrence;
  final EventContext ctx;
  final double height;
  final String timeLabel;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final p = eventPalette(t, occurrence, ctx.people, ctx.sources);
    final titleStyle = t.text.label.copyWith(color: p.ink, fontWeight: FontWeight.w800);
    final timeStyle = t.text.caption.copyWith(fontSize: 13 * t.scale, color: p.ink.withValues(alpha: 0.85), fontWeight: FontWeight.w800);
    const border = 2.0;
    final lines = _titleLines(height - 6 * t.scale - 2 * border, titleStyle, timeStyle);
    final times = Text(timeLabel, style: timeStyle, maxLines: 1, overflow: TextOverflow.ellipsis);
    final emoji = eventEmoji(occurrence.event, learned: ctx.learned);
    return Container(
      decoration: BoxDecoration(
        color: p.tint,
        borderRadius: BorderRadius.circular(10 * t.scale),
        border: Border.all(color: p.solid, width: border),
        boxShadow: t.elevation.e2,
      ),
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
                    child: lines > 0
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                crossAxisAlignment: lines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                                children: [
                                  DEmoji(emoji, size: 22 * t.scale),
                                  SizedBox(width: 4 * t.scale),
                                  Expanded(child: Text(occurrence.event.title, style: titleStyle, maxLines: lines, overflow: TextOverflow.ellipsis)),
                                ],
                              ),
                              times,
                            ],
                          )
                        // Short: the time it will land on matters most.
                        : Row(children: [DEmoji(emoji, size: 18 * t.scale), SizedBox(width: 4 * t.scale), Expanded(child: times)]),
                  ),
                ),
              ],
            ),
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
                  child: tid('cal.drag', _EventBlock(occurrence: drag.occurrence, ctx: ctx, height: math.max(bottom - top, 28 * t.scale), timeLabel: label)),
                ),
              ),
            ),
          ],
        );
      }),
    );
  }
}
