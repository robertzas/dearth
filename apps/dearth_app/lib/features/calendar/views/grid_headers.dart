import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/household.dart';
import '../../../core/format.dart';
import '../../../shared/face_photo.dart';
import '../calendar_state.dart';
import 'grid_model.dart';

/// The days over the grid, each with its forecast; a tap opens the day.
class DayHeaders extends ConsumerWidget {
  const DayHeaders({super.key, required this.days, required this.gutter});
  final List<LocalDate> days;
  final double gutter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final c = t.colors;
    final today = ref.watch(todayProvider);
    final report = ref.watch(weatherProvider).value;
    final imperial = ref.watch(imperialProvider);
    return Row(
      children: [
        SizedBox(width: gutter),
        for (final d in days)
          Expanded(
            child: DPressable(
              id: 'cal.dayhead.${d.iso}',
              onTap: () => ref.read(calNavProvider.notifier).show(d, view: CalView.day),
              borderRadius: t.radius.card,
              child: Builder(builder: (context) {
                final wx = report?.dayFor(d.iso);
                final isToday = d == today;
                return Padding(
                  padding: EdgeInsets.symmetric(vertical: t.space.xs),
                  child: Column(
                    children: [
                      Text(weekdayShort(d).toUpperCase(), style: t.text.overline.copyWith(color: isToday ? c.accent : null)),
                      SizedBox(height: 2 * t.scale),
                      Container(
                        width: 44 * t.scale,
                        height: 44 * t.scale,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: isToday ? c.accent : null, shape: BoxShape.circle),
                        child: Text('${d.day}', style: t.text.title.copyWith(color: isToday ? c.onAccent : null, fontWeight: FontWeight.w800)),
                      ),
                      if (wx != null)
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            DEmoji(conditionEmoji(wx.condition), size: 22 * t.scale),
                            SizedBox(width: 2 * t.scale),
                            Text(
                              '${formatTemp(wx.highC, imperial: imperial)}/${formatTemp(wx.lowC, imperial: imperial)}',
                              style: t.text.caption.copyWith(fontSize: 14 * t.scale, fontWeight: FontWeight.w700),
                            ),
                          ],
                        ),
                    ],
                  ),
                );
              }),
            ),
          ),
      ],
    );
  }
}

/// Avatar headers for the People lanes, under a day row when it spans days.
class PeopleHeaders extends ConsumerWidget {
  const PeopleHeaders({super.key, required this.columns, required this.gutter, required this.days});
  final List<GridColumn> columns;
  final double gutter;
  final List<LocalDate> days;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final today = ref.watch(todayProvider);
    final lanes = columns.length ~/ days.length;
    final avatar = (t.isPhone ? 34 : 44) * t.scale;
    return Column(
      children: [
        if (days.length > 1)
          Row(
            children: [
              SizedBox(width: gutter),
              for (final d in days)
                Expanded(
                  flex: lanes,
                  child: DPressable(
                    id: 'cal.dayhead.${d.iso}',
                    onTap: () => ref.read(calNavProvider.notifier).show(d, view: CalView.people),
                    borderRadius: t.radius.card,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: t.space.xxs),
                      child: Text(
                        '${weekdayShort(d)} ${d.day}',
                        textAlign: TextAlign.center,
                        style: t.text.label.copyWith(fontWeight: FontWeight.w800, color: d == today ? t.colors.accent : null),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        Row(
          children: [
            SizedBox(width: gutter),
            for (final c in columns)
              Expanded(
                child: tid(
                  'cal.lane.${c.id}',
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: t.space.xs, horizontal: 2 * t.scale),
                    child: Column(
                      children: [
                        if (c.person != null)
                          ProfileAvatar(c.person!, size: avatar)
                        else
                          Container(
                            width: avatar,
                            height: avatar,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(color: t.colors.surfaceSunken, shape: BoxShape.circle),
                            child: DEmoji('👪', size: avatar * 0.6),
                          ),
                        SizedBox(height: 2 * t.scale),
                        Text(
                          c.person?.name ?? 'Family',
                          style: t.text.caption.copyWith(fontWeight: FontWeight.w800, color: t.colors.inkPrimary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }
}
