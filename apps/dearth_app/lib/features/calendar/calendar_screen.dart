import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/calendar.dart';
import '../../core/data/household.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import 'calendar_state.dart';
import 'event_draft.dart';
import 'event_editor.dart';
import 'quick_add.dart';
import 'views/agenda_view.dart';
import 'views/kid_timeline.dart';
import 'views/month_view.dart';
import 'views/time_grid.dart';

/// The calendar (SPEC §10.2): day, 3-day, week, People, kid timeline, month
/// and agenda views with person filters, quick add and the full editor.
class CalendarScreen extends ConsumerWidget {
  const CalendarScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    // The view, not the date: paging rebuilds the title and the days, not the
    // switcher, the chips or quick add.
    final chosen = ref.watch(calNavProvider.select((n) => n.view));
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    var view = chosen ?? (landscape && !t.isPhone ? CalView.week : CalView.agenda);
    if (view == CalView.people3 && t.isPhone && !landscape) view = CalView.people;
    final controller = ref.read(calNavProvider.notifier);

    final views = [
      CalView.day,
      CalView.threeDay,
      if (!t.isPhone || landscape) CalView.week,
      CalView.people,
      CalView.timeline,
      CalView.month,
      CalView.agenda,
    ];

    final nav3 = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        DIconButton(icon: Icons.chevron_left_rounded, label: 'Previous', id: 'cal.prev', onPressed: () => controller.step(view, -1)),
        SizedBox(width: t.space.xs),
        DIconButton(icon: Icons.chevron_right_rounded, label: 'Next', id: 'cal.next', onPressed: () => controller.step(view, 1)),
        SizedBox(width: t.space.sm),
        DButton(label: 'Today', tone: DButtonTone.tonal, size: DButtonSize.sm, id: 'cal.today', onPressed: controller.today),
      ],
    );
    final switcher = DSegmented<CalView>(
      idPrefix: 'cal.view',
      dense: t.isPhone,
      options: [for (final v in views) (v, v.label)],
      value: view == CalView.people3 ? CalView.people : view,
      onChanged: controller.setView,
    );
    // Who's where today, or over three days (FR-CAL-09); a phone held
    // upright only has room for one day of lanes.
    final peopleSpan = view.isPeople && (!t.isPhone || landscape)
        ? DSegmented<CalView>(
            idPrefix: 'cal.people',
            dense: true,
            options: const [(CalView.people, '1 day'), (CalView.people3, '3 days')],
            value: view,
            onChanged: controller.setView,
          )
        : null;

    return screenTid(
      'screen.calendar',
      Padding(
        padding: EdgeInsets.fromLTRB(t.pageMargin, t.pageMargin, t.pageMargin, t.isPhone ? 0 : t.pageMargin),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (t.isPhone) ...[
              Row(
                children: [
                  Expanded(child: _Title(view: view, style: t.text.title)),
                  nav3,
                ],
              ),
              SizedBox(height: t.space.sm),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(children: [switcher, if (peopleSpan != null) ...[SizedBox(width: t.space.sm), peopleSpan]]),
              ),
            ] else ...[
              Row(
                children: [
                  nav3,
                  SizedBox(width: t.space.lg),
                  Expanded(child: _Title(view: view, style: t.text.h2)),
                  if (peopleSpan != null) ...[peopleSpan, SizedBox(width: t.space.sm)],
                  switcher,
                  SizedBox(width: t.space.md),
                  DButton(label: 'Add', icon: Icons.add_rounded, id: 'cal.add', onPressed: () => showEventEditor(context, ref, draft: _draftFor(ref, ref.read(calNavProvider).anchor))),
                ],
              ),
              SizedBox(height: t.space.md),
              Row(
                children: [
                  const Expanded(child: _FilterChips()),
                  SizedBox(width: t.space.md),
                  SizedBox(width: 520 * t.scale, child: const QuickAddField()),
                ],
              ),
            ],
            if (t.isPhone) ...[SizedBox(height: t.space.sm), const _FilterChips()],
            SizedBox(height: t.space.md),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onHorizontalDragEnd: view == CalView.agenda
                    ? null
                    : (d) {
                        final v = d.primaryVelocity ?? 0;
                        if (v.abs() > 350) controller.step(view, v < 0 ? 1 : -1);
                      },
                child: _Days(view: view),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Which days are on screen, in words.
class _Title extends ConsumerWidget {
  const _Title({required this.view, required this.style});
  final CalView view;
  final TextStyle style;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final anchor = ref.watch(calNavProvider.select((n) => n.anchor));
    final range = visibleRange(view, anchor, ref.watch(weekStartProvider));
    final title = switch (view) {
      CalView.month => monthYear(anchor),
      CalView.agenda => 'From ${monthDay(range.start)}',
      CalView.day || CalView.people || CalView.timeline => longDate(range.start),
      _ => formatDateSpan(range.start, range.end.addDays(-1)),
    };
    return tid('cal.title', Text(title, style: style, maxLines: 1, overflow: TextOverflow.ellipsis));
  }
}

/// The days themselves, in the chosen [view].
class _Days extends ConsumerWidget {
  const _Days({required this.view});
  final CalView view;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final anchor = ref.watch(calNavProvider.select((n) => n.anchor));
    final range = visibleRange(view, anchor, ref.watch(weekStartProvider));
    return switch (view) {
      CalView.month => MonthView(anchor: anchor, range: range),
      CalView.agenda => AgendaView(start: range.start),
      CalView.timeline => KidTimelineView(date: range.start),
      _ => TimeGrid(range: range, people: view.isPeople, key: ValueKey('grid-${view.name}')),
    };
  }
}

EventDraft _draftFor(WidgetRef ref, LocalDate date) {
  final today = ref.read(todayProvider);
  return EventDraft(
    title: '',
    date: date.isBefore(today) ? today : date,
    sourceId: ref.read(defaultCalendarProvider)?.id ?? Ids.familyCalendar,
  );
}

/// Person filter chips, persisted per device (FR-CAL-11).
class _FilterChips extends ConsumerWidget {
  const _FilterChips();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final people = ref.watch(familyProvider);
    final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
    final db = ref.read(dbProvider);
    if (people.isEmpty) return const SizedBox.shrink();
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          DChip(id: 'cal.filter.all', label: 'Everyone', selected: filter.isEmpty, dense: t.isPhone, onTap: () => setCalendarFilter(db, const {})),
          for (final p in people) ...[
            SizedBox(width: t.space.xs),
            DChip(
              id: 'cal.filter.${p.id}',
              label: p.name,
              emoji: p.emoji,
              dense: t.isPhone,
              personColor: t.person(p.color),
              selected: filter.contains(p.id),
              onTap: () {
                final next = {...filter};
                next.contains(p.id) ? next.remove(p.id) : next.add(p.id);
                setCalendarFilter(db, next);
              },
            ),
          ],
        ],
      ),
    );
  }
}
