import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/format.dart';
import '../calendar_state.dart';
import '../event_sheet.dart';
import '../event_visuals.dart';
import 'grid_model.dart';
import 'painted.dart';

/// All-day events, and timed ones that cover the day, over the hours: at most
/// [rows] a column, then "+N more" (FR-CAL-05). One picture of every chip under
/// a tap target each (SPEC §12.1).
class AllDayLane extends ConsumerWidget {
  const AllDayLane({super.key, required this.columns, required this.gutter, required this.items, required this.ctx, required this.rows});
  final List<GridColumn> columns;
  final double gutter;
  final List<List<Occurrence>> items;
  final EventContext ctx;
  final int rows;

  static double _chipH(DTheme t) => 32 * t.scale;
  static double _step(DTheme t) => _chipH(t) + 4 * t.scale;

  /// The room it takes, so the grid can leave it before the lane is built.
  static double heightOf(DTheme t, int rows) => t.space.xs + rows * _step(t);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final chipH = _chipH(t);
    final caption = DefaultTextStyle.of(context).style.merge(t.text.caption).copyWith(fontWeight: FontWeight.w800);
    final chips = <LaneChip>[];
    final targets = <PaintedTarget>[];
    void add(LaneChip chip, {String? id, required String label, required VoidCallback onTap}) {
      chips.add(chip);
      targets.add(PaintedTarget(id: id, label: label, box: (size) => LaneFace.boxOf(chip, size, columns: columns.length, chipH: chipH, scale: t.scale), onTap: onTap));
    }

    for (final (i, c) in columns.indexed) {
      final list = items[i];
      final shown = list.length > rows ? rows - 1 : list.length;
      for (final (row, o) in list.take(shown).indexed) {
        final fill = eventPalette(t, o, ctx.people, ctx.sources).solid;
        final ink = fill.computeLuminance() > 0.45 ? const Color(0xFF1E1C24) : Colors.white;
        add(
          (column: i, row: row, emoji: eventEmoji(o.event, learned: ctx.learned), text: o.event.title, fill: fill, ink: ink),
          id: 'event.allday.${o.event.id}',
          label: o.event.title,
          onTap: () => showEventSheet(context, ref, o),
        );
      }
      final more = list.length - shown;
      if (more == 0) continue;
      add(
        (column: i, row: shown, emoji: null, text: '+$more more', fill: null, ink: caption.color!),
        label: '$more more on ${weekdayShort(c.day)}',
        onTap: () => ref.read(calNavProvider.notifier).show(c.day, view: CalView.day),
      );
    }
    final face = LaneFace(
      chips: chips,
      columns: columns.length,
      look: (
        scale: t.scale,
        chipH: chipH,
        pad: t.space.xs,
        text: caption,
        textScaler: MediaQuery.textScalerOf(context),
        ratio: MediaQuery.devicePixelRatioOf(context),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(top: t.space.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: gutter, child: Padding(padding: EdgeInsets.only(top: 6 * t.scale), child: Text('all day', style: t.text.caption.copyWith(fontSize: 13 * t.scale)))),
          Expanded(
            child: SizedBox(
              height: rows * _step(t),
              child: PaintedTargets(
                radius: Radius.circular(10 * t.scale),
                targets: targets,
                child: RepaintBoundary(child: DStillPaint(crisp: true, shareKey: face, painter: face)),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// An all-day event, or "+N more" (no [fill]), in the lane's [column] and [row].
typedef LaneChip = ({int column, int row, String? emoji, String text, Color? fill, Color ink});

typedef LaneLook = ({double scale, double chipH, double pad, TextStyle text, TextScaler textScaler, double ratio});

/// The [AllDayLane]'s chips in one painter, equal by value like the day
/// headers over it.
class LaneFace extends CustomPainter {
  LaneFace({required this.chips, required this.columns, required this.look}) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late
  final List<LaneChip> chips;
  final int columns;
  final LaneLook look;

  static Rect boxOf(LaneChip chip, Size size, {required int columns, required double chipH, required double scale}) {
    final w = size.width / columns;
    return Rect.fromLTWH(chip.column * w + 2 * scale, chip.row * (chipH + 4 * scale), w - 4 * scale, chipH);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = look.scale;
    final icon = look.chipH * 0.66;
    for (final chip in chips) {
      final box = boxOf(chip, size, columns: columns, chipH: look.chipH, scale: s);
      if (chip.fill case final fill?) canvas.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(10 * s)), Paint()..color = fill);
      var x = box.left + look.pad;
      if (chip.emoji case final emoji?) {
        EmojiImages.paint(canvas, emoji, Rect.fromLTWH(x, box.center.dy - icon / 2, icon, icon), look.ratio);
        x += icon + 4 * s;
      }
      final text = paintedText(chip.text, look.text.copyWith(color: chip.ink), look.textScaler, width: box.right - look.pad - x);
      text
        ..paint(canvas, Offset(x, box.center.dy - text.height / 2))
        ..dispose();
    }
  }

  @override
  bool shouldRepaint(LaneFace old) => old != this;

  @override
  bool operator ==(Object other) => other is LaneFace && other.columns == columns && other.look == look && listEquals(other.chips, chips);

  @override
  late final int hashCode = Object.hash(columns, look, Object.hashAll(chips));
}
