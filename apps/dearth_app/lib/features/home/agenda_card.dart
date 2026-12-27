import 'package:dearth_core/dearth_core.dart';
import 'package:dearth_ui/dearth_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/data/calendar.dart';
import '../../core/data/household.dart';
import '../../core/format.dart';
import '../../core/providers.dart';
import '../calendar/agenda_row.dart';
import '../calendar/calendar_state.dart';
import '../calendar/event_editor.dart';
import '../calendar/event_sheet.dart';
import '../calendar/event_visuals.dart';
import 'home_card.dart';

/// Today's agenda with a now-line, then tomorrow (SPEC §10.1).
class AgendaCard extends ConsumerWidget {
  const AgendaCard({super.key, this.days = const [0, 1], this.expand = true, this.title});

  /// Offsets from today to show (0 = today).
  final List<int> days;
  final bool expand;
  final String? title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final today = ref.watch(todayProvider);
    final async = ref.watch(soonOccurrencesProvider);
    final filter = ref.watch(calendarFilterProvider).value ?? const <String>{};
    final time = ref.watch(householdTimeProvider);
    final ctx = EventContext.watch(ref);
    if (!async.hasValue) {
      final body = async.hasError
          ? DEmptyState(
              emoji: '📅',
              title: 'Couldn’t load the calendar',
              message: 'Check this device’s storage and try again.',
              compact: true,
              action: DButton(label: 'Try again', id: 'home.agenda.retry', size: DButtonSize.sm, onPressed: () => ref.invalidate(soonOccurrencesProvider)),
            )
          : Padding(
              padding: EdgeInsets.symmetric(vertical: t.space.sm),
              child: Column(children: [DSkeleton(height: 48 * t.scale), SizedBox(height: t.space.sm), DSkeleton(height: 48 * t.scale)]),
            );
      return HomeCard(id: days.first == 0 ? 'home.agenda' : 'home.agenda.later', title: title ?? 'Today', expand: expand, child: body);
    }
    final all = async.requireValue.where((o) => passesFilter(o, filter)).toList();
    final byDay = groupByDay(all, DayRange(today, 3), time);
    // Only invite a family with no calendar of its own to connect one: an
    // empty day on a connected calendar is not a setup problem.
    final hasCalendar = ref.watch(calendarSourcesProvider).value?.any((s) => s.enabled) ?? true;

    final children = <Widget>[];
    for (final offset in days) {
      final day = today.addDays(offset);
      final items = byDay[day] ?? const <Occurrence>[];
      // The card title already names the first day.
      if (offset != days.first) {
        children.add(Padding(
          padding: EdgeInsets.only(top: children.isEmpty ? 0 : t.space.md, bottom: t.space.xxs),
          child: Row(
            children: [
              Text(relativeDayName(day, today).toUpperCase(), style: t.text.overline),
              SizedBox(width: t.space.xs),
              Text(monthDay(day), style: t.text.caption),
            ],
          ),
        ));
      }
      if (items.isEmpty) {
        children.add(Padding(
          padding: EdgeInsets.symmetric(vertical: t.space.sm),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(offset == 0 ? 'Nothing on the calendar today' : 'Nothing planned', style: t.text.body.copyWith(color: t.colors.inkTertiary)),
              if (offset == 0 && days.first == 0 && !hasCalendar)
                Padding(
                  padding: EdgeInsets.only(top: t.space.xs),
                  child: DButton(
                    label: 'Connect a calendar',
                    id: 'home.agenda.connect',
                    size: DButtonSize.sm,
                    tone: DButtonTone.tonal,
                    onPressed: () => context.go('/settings/calendars'),
                  ),
                ),
            ],
          ),
        ));
        continue;
      }
      if (offset != 0) {
        children.addAll([for (final o in items) AgendaRow(occurrence: o, ctx: ctx, dense: t.isPhone)]);
        continue;
      }
      // The card watches where the line goes, not the time: a minute redraws
      // the line, and the rows are built again only when it passes one.
      final next = ref.watch(nowMinuteMsProvider.select((now) => items.indexWhere((o) => !o.allDay && o.startMs > now)));
      for (final (i, o) in items.indexed) {
        if (i == next) children.add(const _NowLine());
        children.add(_TodayRow(occurrence: o, ctx: ctx, dense: t.isPhone));
      }
      if (next < 0) children.add(const _NowLine());
    }

    final list = expand
        ? ListView(padding: EdgeInsets.zero, children: children)
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: children);
    return HomeCard(
      id: days.first == 0 ? 'home.agenda' : 'home.agenda.later',
      title: title ?? 'Today',
      expand: expand,
      onTitleTap: () {
        ref.read(calNavProvider.notifier).show(today, view: CalView.day);
        context.go('/calendar');
      },
      trailing: DIconButton(
        icon: Icons.add_rounded,
        label: 'Add event',
        id: 'home.agenda.add',
        tone: DButtonTone.tonal,
        size: t.isWall ? t.space.touch : t.space.touchDense,
        onPressed: () => showEventEditor(context, ref),
      ),
      child: list,
    );
  }
}

/// The now-line, the one part of the agenda that changes every minute.
class _NowLine extends ConsumerWidget {
  const _NowLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final now = ref.watch(householdTimeProvider).wall(ref.watch(nowMinuteMsProvider));
    return NowDivider(label: formatTime(now, h24: ref.watch(clock24Provider)));
  }
}

/// One of today's events, which fades when it's over.
class _TodayRow extends ConsumerWidget {
  const _TodayRow({required this.occurrence, required this.ctx, required this.dense});
  final Occurrence occurrence;
  final EventContext ctx;
  final bool dense;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final past = ref.watch(nowMinuteMsProvider.select((now) => !occurrence.allDay && occurrence.endMs <= now));
    return AgendaRow(occurrence: occurrence, ctx: ctx, past: past, dense: dense);
  }
}

/// The next event with a live countdown and conflict warning (FR-CAL-16).
class UpNextCard extends ConsumerWidget {
  const UpNextCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = DTheme.of(context);
    final c = t.colors;
    final soon = ref.watch(soonOccurrencesProvider);
    final next = ref.watch(upNextProvider);
    final now = ref.watch(nowMinuteMsProvider);
    final time = ref.watch(householdTimeProvider);
    final h24 = ref.watch(clock24Provider);
    final ctx = EventContext.watch(ref);
    final today = ref.watch(todayProvider);

    if (!soon.hasValue) {
      return HomeCard(
        id: 'home.upnext',
        title: 'Up next',
        child: soon.hasError
            ? DEmptyState(
                emoji: '📅',
                title: 'Couldn’t load what’s next',
                compact: true,
                action: DButton(label: 'Try again', id: 'home.upnext.retry', size: DButtonSize.sm, onPressed: () => ref.invalidate(soonOccurrencesProvider)),
              )
            : const DSkeleton(height: 96),
      );
    }
    if (next == null) {
      return const HomeCard(
        id: 'home.upnext',
        title: 'Up next',
        child: DEmptyState(emoji: '🌤️', title: 'Nothing else coming up', message: 'Enjoy the free time!', compact: true),
      );
    }
    final o = next.occurrence;
    final palette = eventPalette(t, o, ctx.people, ctx.sources);
    final people = [for (final id in o.profileIds) ?ctx.people[id]];
    final day = time.dateOfMs(o.startMs);
    final happening = o.startMs <= now;
    final countdown = happening ? 'Happening now' : formatIn(now, o.startMs);
    final dayPrefix = day == today ? '' : '${relativeDayName(day, today)} · ';

    return HomeCard(
      id: 'home.upnext',
      title: 'Up next',
      color: palette.tint,
      onTap: () => showEventSheet(context, ref, o),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              DEmoji(eventEmoji(o.event, learned: ctx.learned), size: 64 * t.scale),
              SizedBox(width: t.space.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    tid('home.upnext.title', Text(o.event.title, style: t.text.h2, maxLines: 2, overflow: TextOverflow.ellipsis)),
                    tid(
                      'home.upnext.countdown',
                      Text(countdown, style: t.text.title.copyWith(color: happening ? c.success : palette.ink, fontWeight: FontWeight.w800)),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: t.space.sm),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$dayPrefix${formatTimeRange(time.wall(o.startMs), time.wall(o.endMs), h24: h24)}${o.event.location == null ? '' : ' · ${o.event.location}'}',
                  style: t.text.body.copyWith(color: c.inkSecondary),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (people.isNotEmpty) AvatarStack(people: people, size: 36 * t.scale),
            ],
          ),
          if (next.conflicts.isNotEmpty) ...[
            SizedBox(height: t.space.sm),
            DBanner(
              id: 'home.upnext.conflict',
              tone: DBannerTone.warning,
              emoji: '⚠️',
              title: 'Double-booked',
              message: 'Overlaps ${next.conflicts.map((x) => x.event.title).join(', ')}',
            ),
          ],
        ],
      ),
    );
  }
}

