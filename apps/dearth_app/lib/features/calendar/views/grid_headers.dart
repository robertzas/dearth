import 'dart:math' as math;

import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/data/household.dart';
import '../../../core/format.dart';
import '../../../shared/face_photo.dart';
import '../calendar_state.dart';
import 'grid_model.dart';
import 'painted.dart';

/// The days over the grid, each with its forecast; a tap opens the day. One
/// picture of all of them under a tap target each: as widgets they were two
/// thirds of what paging a week built once its events were painted (SPEC §12.1).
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
    final faces = <DayFace>[];
    for (final d in days) {
      final wx = report?.dayFor(d.iso);
      faces.add((
        weekday: weekdayShort(d).toUpperCase(),
        day: d.day,
        isToday: d == today,
        sky: wx == null ? null : (emoji: conditionEmoji(wx.condition), temps: '${formatTemp(wx.highC, imperial: imperial)}/${formatTemp(wx.lowC, imperial: imperial)}'),
      ));
    }
    final base = DefaultTextStyle.of(context).style;
    final face = DaysFace(
      days: faces,
      look: (
        scale: t.scale,
        pad: t.space.xs,
        accent: c.accent,
        onAccent: c.onAccent,
        weekday: base.merge(t.text.overline),
        number: base.merge(t.text.title).copyWith(fontWeight: FontWeight.w800),
        temps: base.merge(t.text.caption).copyWith(fontSize: 14 * t.scale, fontWeight: FontWeight.w700),
        textScaler: MediaQuery.textScalerOf(context),
        ratio: MediaQuery.devicePixelRatioOf(context),
      ),
    );
    return Padding(
      padding: EdgeInsets.only(left: gutter),
      child: SizedBox(
        height: face.height,
        child: PaintedTargets(
          radius: t.radius.card.topLeft,
          targets: [
            for (final (i, d) in days.indexed)
              PaintedTarget(
                id: 'cal.dayhead.${d.iso}',
                label: [faces[i].weekday, '${d.day}', ?faces[i].sky?.temps].join('\n'),
                box: (size) => Rect.fromLTWH(i * size.width / days.length, 0, size.width / days.length, size.height),
                onTap: () => ref.read(calNavProvider.notifier).show(d, view: CalView.day),
              ),
          ],
          child: RepaintBoundary(child: DStillPaint(crisp: true, shareKey: face, painter: face)),
        ),
      ),
    );
  }
}

/// A day over the grid: SAT, 3 and its forecast.
typedef DayFace = ({String weekday, int day, bool isToday, ({String emoji, String temps})? sky});

typedef DaysLook = ({double scale, double pad, Color accent, Color onAccent, TextStyle weekday, TextStyle number, TextStyle temps, TextScaler textScaler, double ratio});

/// The [DayHeaders] in one painter. Equal by value, so it is its own
/// [DStillPaint.shareKey]: coming back to a week finds its picture.
class DaysFace extends CustomPainter {
  DaysFace({required this.days, required this.look}) : super(repaint: PaintingBinding.instance.systemFonts); // the web's fonts arrive late
  final List<DayFace> days;
  final DaysLook look;

  double _line(TextStyle s) => look.textScaler.scale(s.fontSize!) * (s.height ?? 1.25);
  double get _sky => math.max(22 * look.scale, _line(look.temps));

  /// What a day needs, with a forecast or without: the shorter ones sit in the
  /// middle of the row.
  double _heightOf(DayFace d) => 2 * look.pad + _line(look.weekday) + 46 * look.scale + (d.sky == null ? 0 : _sky);
  double get height => days.fold(0, (h, d) => math.max(h, _heightOf(d)));

  @override
  void paint(Canvas canvas, Size size) {
    final s = look.scale;
    final w = size.width / days.length;
    for (final (i, d) in days.indexed) {
      final x = (i + 0.5) * w;
      var y = (size.height - _heightOf(d)) / 2 + look.pad;
      void centered(String text, TextStyle style, double middle) {
        final words = paintedText(text, style, look.textScaler, width: w);
        words
          ..paint(canvas, Offset(x - words.width / 2, middle - words.height / 2))
          ..dispose();
      }

      final line = _line(look.weekday);
      centered(d.weekday, d.isToday ? look.weekday.copyWith(color: look.accent) : look.weekday, y + line / 2);
      y += line + 2 * s;
      if (d.isToday) canvas.drawCircle(Offset(x, y + 22 * s), 22 * s, Paint()..color = look.accent);
      centered('${d.day}', d.isToday ? look.number.copyWith(color: look.onAccent) : look.number, y + 22 * s);
      y += 44 * s;
      final sky = d.sky;
      if (sky == null) continue;
      final icon = 22 * s, gap = 2 * s;
      final temps = paintedText(sky.temps, look.temps, look.textScaler);
      final left = x - (icon + gap + temps.width) / 2;
      EmojiImages.paint(canvas, sky.emoji, Rect.fromLTWH(left, y + (_sky - icon) / 2, icon, icon), look.ratio);
      temps
        ..paint(canvas, Offset(left + icon + gap, y + (_sky - temps.height) / 2))
        ..dispose();
    }
  }

  @override
  bool shouldRepaint(DaysFace old) => old != this;

  @override
  bool operator ==(Object other) => other is DaysFace && other.look == look && listEquals(other.days, days);

  @override
  late final int hashCode = Object.hash(look, Object.hashAll(days));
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
