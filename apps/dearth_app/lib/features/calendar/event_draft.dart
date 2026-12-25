import 'package:dearth_core/dearth_core.dart';
import 'package:flutter/foundation.dart';

/// Editable fields of an event, in household-local terms.
@immutable
class EventDraft {
  const EventDraft({
    required this.title,
    required this.date,
    required this.sourceId,
    this.icon,
    this.allDay = false,
    this.endDate,
    this.startMinute = 9 * 60,
    this.durationMinutes = 60,
    this.rrule,
    this.profileIds = const [],
    this.location,
    this.notes,
    this.countdown = false,
    this.reminders = const [],
    this.followsCalendar = false,
  });

  factory EventDraft.fromOccurrence(Occurrence o, HouseholdTime time, {Event? master}) {
    final e = o.event;
    final start = o.allDay ? o.startDate! : time.dateOfMs(o.startMs);
    final series = master ?? e;
    return EventDraft(
      title: e.title,
      icon: e.icon,
      date: start,
      sourceId: e.sourceId,
      allDay: o.allDay,
      endDate: o.allDay ? o.endDate : null,
      startMinute: o.allDay ? 9 * 60 : time.minuteOfDay(o.startMs),
      durationMinutes: o.allDay ? 60 : ((o.endMs - o.startMs) / 60000).round().clamp(5, 24 * 60 * 14),
      rrule: rruleAt(series, e.originalStartMs ?? o.startMs, zoneOfEvent(series, time), time),
      profileIds: o.profileIds,
      location: e.location,
      notes: e.notes,
      countdown: e.countdown,
      reminders: decodeReminders(e.reminders),
      followsCalendar: followsCalendarReminders(e.reminders),
    );
  }

  final String title;
  final String? icon;
  final LocalDate date;
  final String sourceId;
  final bool allDay;

  /// All-day only: exclusive end date (null = one day).
  final LocalDate? endDate;
  final int startMinute;
  final int durationMinutes;

  /// Names the days as the household has them, whatever the series' time zone.
  final String? rrule;
  final List<String> profileIds;
  final String? location;
  final String? notes;
  final bool countdown;

  /// Minutes before the start (FR-CAL-20); empty = no reminder.
  final List<int> reminders;

  /// The event reminds with its calendar's default instead of [reminders]
  /// (a Google event on "use default"), until the reminders are changed.
  final bool followsCalendar;

  EventDraft copyWith({
    String? title,
    String? icon,
    bool clearIcon = false,
    LocalDate? date,
    String? sourceId,
    bool? allDay,
    LocalDate? endDate,
    bool clearEndDate = false,
    int? startMinute,
    int? durationMinutes,
    String? rrule,
    bool clearRrule = false,
    List<String>? profileIds,
    String? location,
    String? notes,
    bool? countdown,
    List<int>? reminders,
    bool? followsCalendar,
  }) =>
      EventDraft(
        title: title ?? this.title,
        icon: clearIcon ? null : (icon ?? this.icon),
        date: date ?? this.date,
        sourceId: sourceId ?? this.sourceId,
        allDay: allDay ?? this.allDay,
        endDate: clearEndDate ? null : (endDate ?? this.endDate),
        startMinute: startMinute ?? this.startMinute,
        durationMinutes: durationMinutes ?? this.durationMinutes,
        rrule: clearRrule ? null : (rrule ?? this.rrule),
        profileIds: profileIds ?? this.profileIds,
        location: location ?? this.location,
        notes: notes ?? this.notes,
        countdown: countdown ?? this.countdown,
        reminders: reminders ?? this.reminders,
        // Picking reminders makes them the event's own.
        followsCalendar: followsCalendar ?? (reminders == null && this.followsCalendar),
      );

  /// The same event on another day.
  EventDraft startingOn(LocalDate day) => copyWith(date: day, endDate: endDate == null ? null : day.addDays(date.daysUntil(endDate!)));

  int get _days => endDate == null ? 1 : date.daysUntil(endDate!);

  /// [series] with what is different here from [before], the same day as it was.
  /// The day and time are one thing: the series goes where the day was put. A
  /// new length alone leaves them. [apart] takes a day without a new time from
  /// here, and a time without a new day.
  EventDraft changesOn(EventDraft series, {required EventDraft before, bool apart = false}) {
    T pick<T>(T now, T was, T theirs) => now == was ? theirs : now;
    String text(String? s) => s?.trim() ?? ''; // an empty field in the editor is null here
    final redated = date != before.date;
    final retimed = allDay != before.allDay || startMinute != before.startMinute;
    final resized = allDay != before.allDay || (allDay ? _days != before._days : durationMinutes != before.durationMinutes);
    final day = redated || (retimed && !apart) ? date : series.date;
    final when = retimed || (redated && !apart) ? this : series;
    final length = (allDay == series.allDay ? resized : when == this) ? this : series;
    final remind = followsCalendar == before.followsCalendar && listEquals(reminders, before.reminders) ? series : this;
    return EventDraft(
      title: pick(text(title), text(before.title), series.title),
      icon: pick(icon, before.icon, series.icon),
      date: day,
      sourceId: pick(sourceId, before.sourceId, series.sourceId),
      allDay: when.allDay,
      endDate: when.allDay ? day.addDays(length._days) : null,
      startMinute: when.startMinute,
      durationMinutes: length.durationMinutes,
      rrule: pick(rrule, before.rrule, series.rrule),
      profileIds: listEquals(profileIds, before.profileIds) ? series.profileIds : profileIds,
      location: pick(text(location), text(before.location), series.location),
      notes: pick(text(notes), text(before.notes), series.notes),
      countdown: pick(countdown, before.countdown, series.countdown),
      reminders: remind.reminders,
      followsCalendar: remind.followsCalendar,
    );
  }

  /// When it starts on [day], to the millisecond: an `exdates` entry only
  /// counts when it is the exact start.
  int startMsOn(LocalDate day, HouseholdTime time) => allDay ? time.startOfDayMs(day) : time.msAt(day, startMinute ~/ 60, startMinute % 60);

  int startsMs(HouseholdTime time) => startMsOn(date, time);

  /// Column values for `events` (SPEC §8.2), computed in household time, or that
  /// of a series which keeps its own zone ([_Zones]).
  Map<String, Object?> fields(HouseholdTime time, {bool includeRrule = true}) {
    final end = allDay ? (endDate != null && endDate!.isAfter(date) ? endDate! : date.addDays(1)) : null;
    final startMs = startsMs(time);
    return {
      'title': title.trim(),
      'icon': icon,
      'all_day': allDay,
      'start_date': allDay ? date.iso : null,
      'end_date': allDay ? end!.iso : null,
      'start_ms': startMs,
      'end_ms': allDay ? time.startOfDayMs(end!) : startMs + durationMinutes * 60000,
      'tz': time.zoneName,
      if (includeRrule) 'rrule': rrule,
      'profile_ids': profileIds,
      'location': (location?.trim().isEmpty ?? true) ? null : location!.trim(),
      'notes': (notes?.trim().isEmpty ?? true) ? null : notes!.trim(),
      'countdown': countdown,
      'reminders': followsCalendar ? kCalendarReminders : ([...reminders]..sort()),
      'source_id': sourceId,
    };
  }
}

/// The default reminders of [d]'s calendar that fit it (timed or all-day),
/// for new events from any path: editor, quick add (FR-CAL-20).
List<int> defaultReminders(Map<String, List<int>> byCalendar, EventDraft d) {
  final choices = d.allDay ? kAllDayReminderChoices : kTimedReminderChoices;
  return [for (final m in byCalendar[d.sourceId] ?? const <int>[]) if (choices.contains(m)) m];
}

/// The time zone whose days [e]'s rule names. All-day events have the household's.
HouseholdTime zoneOfEvent(Event e, HouseholdTime time) => e.allDay || e.tz == null || e.tz == time.zoneName ? time : HouseholdTime.named(e.tz);

/// [e]'s rule with the days as [time] has them, by the one at [startMs].
String? rruleAt(Event e, int startMs, HouseholdTime zone, HouseholdTime time) => rruleInZone(e.rrule, from: zone.dateOfMs(startMs), to: time.dateOfMs(startMs));
