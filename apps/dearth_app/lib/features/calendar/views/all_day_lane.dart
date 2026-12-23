import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/format.dart';
import '../calendar_state.dart';
import '../event_sheet.dart';
import '../event_visuals.dart';
import 'grid_model.dart';

/// All-day events, and timed ones that cover the day, over the hours: at most
/// [rows] a column, then "+N more" (FR-CAL-05).
class AllDayLane extends StatelessWidget {
  const AllDayLane({super.key, required this.columns, required this.gutter, required this.items, required this.ctx, required this.rows});
  final List<GridColumn> columns;
  final double gutter;
  final List<List<Occurrence>> items;
  final EventContext ctx;
  final int rows;

  @override
  Widget build(BuildContext context) {
    final t = DTheme.of(context);
    final chipH = 32 * t.scale;
    return Padding(
      padding: EdgeInsets.only(top: t.space.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: gutter, child: Padding(padding: EdgeInsets.only(top: 6 * t.scale), child: Text('all day', style: t.text.caption.copyWith(fontSize: 13 * t.scale)))),
          for (final (c, list) in [for (final (i, c) in columns.indexed) (c, items[i])])
            Expanded(
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 2 * t.scale),
                child: SizedBox(
                  height: rows * (chipH + 4 * t.scale),
                  child: Column(
                    children: [
                      for (final (i, o) in list.take(rows).indexed)
                        if (i == rows - 1 && list.length > rows)
                          _MoreChip(day: c.day, count: list.length - rows + 1, height: chipH)
                        else
                          _AllDayChip(occurrence: o, ctx: ctx, height: chipH),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AllDayChip extends ConsumerWidget {
  const _AllDayChip({required this.occurrence, required this.ctx, required this.height});
  final Occurrence occurrence;
  final EventContext ctx;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final p = eventPalette(t, occurrence, ctx.people, ctx.sources);
    return Padding(
      padding: EdgeInsets.only(bottom: 4 * t.scale),
      child: DPressable(
        id: 'event.allday.${occurrence.event.id}',
        onTap: () => showEventSheet(context, ref, occurrence),
        semanticLabel: occurrence.event.title,
        borderRadius: BorderRadius.circular(10 * t.scale),
        child: Container(
          height: height,
          padding: EdgeInsets.symmetric(horizontal: t.space.xs),
          decoration: BoxDecoration(color: p.solid, borderRadius: BorderRadius.circular(10 * t.scale)),
          child: Row(
            children: [
              DEmoji(eventEmoji(occurrence.event, learned: ctx.learned), size: height * 0.66),
              SizedBox(width: 4 * t.scale),
              Expanded(
                child: Text(
                  occurrence.event.title,
                  style: t.text.caption.copyWith(color: _onColor(p.solid), fontWeight: FontWeight.w800),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Color _onColor(Color c) => c.computeLuminance() > 0.45 ? const Color(0xFF1E1C24) : Colors.white;

class _MoreChip extends ConsumerWidget {
  const _MoreChip({required this.day, required this.count, required this.height});
  final LocalDate day;
  final int count;
  final double height;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    return DPressable(
      onTap: () => ref.read(calNavProvider.notifier).show(day, view: CalView.day),
      semanticLabel: '$count more on ${weekdayShort(day)}',
      borderRadius: BorderRadius.circular(10 * t.scale),
      child: Container(
        height: height,
        alignment: Alignment.centerLeft,
        padding: EdgeInsets.symmetric(horizontal: t.space.xs),
        child: Text('+$count more', style: t.text.caption.copyWith(fontWeight: FontWeight.w800)),
      ),
    );
  }
}
