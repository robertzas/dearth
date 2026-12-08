import 'package:dearth_core/dearth_core.dart';
import 'package:intl/intl.dart';

/// Shared display formatting. Everything takes household wall-clock values
/// (from [HouseholdTime.wall]) so the whole app agrees on one family zone.

final _formats = <String, DateFormat>{};

/// One [DateFormat] per pattern and locale: building one parses its pattern,
/// and the calendar formats hundreds of times per frame (week paging spent
/// ~5 % of its build there on the frame's CPU, SPEC §12.1).
DateFormat _df(String pattern) => _formats['${Intl.getCurrentLocale()}|$pattern'] ??= DateFormat(pattern);

/// "7:42" (12 h, meridiem shown separately) or "19:42".
String formatClock(DateTime wall, {required bool h24}) => _df(h24 ? 'H:mm' : 'h:mm').format(wall);

/// "AM" / "PM".
String formatMeridiem(DateTime wall) => _df('a').format(wall);

/// "9:30 AM" / "17:30"; compact: "9:30a", "5p".
String formatTime(DateTime wall, {required bool h24, bool compact = false}) {
  if (h24) return _df('H:mm').format(wall);
  if (compact) {
    final s = wall.minute == 0 ? _df('h').format(wall) : _df('h:mm').format(wall);
    return '$s${wall.hour < 12 ? 'a' : 'p'}';
  }
  return _df('h:mm a').format(wall);
}

/// "9:00–9:45 AM", "11:30 AM–1 PM", "17:00–18:15".
String formatTimeRange(DateTime start, DateTime end, {required bool h24}) {
  if (h24) return '${_df('H:mm').format(start)}–${_df('H:mm').format(end)}';
  String hm(DateTime d) => d.minute == 0 ? _df('h').format(d) : _df('h:mm').format(d);
  final sameHalf = (start.hour < 12) == (end.hour < 12) && end.difference(start).inHours < 12;
  return sameHalf ? '${hm(start)}–${hm(end)} ${_df('a').format(end)}' : '${hm(start)} ${_df('a').format(start)}–${hm(end)} ${_df('a').format(end)}';
}

/// Countdown text: "now", "in 5 min", "in 1 h 20 min", "in 3 h".
String formatIn(int fromMs, int toMs) {
  final minutes = ((toMs - fromMs) / 60000).ceil();
  if (minutes <= 0) return 'now';
  if (minutes < 60) return 'in $minutes min';
  final h = minutes ~/ 60, m = minutes % 60;
  if (h >= 6 || m == 0) return 'in $h h';
  return 'in $h h $m min';
}

/// Duration: "45 min", "1 h 30 min", "2 h".
String formatDuration(int minutes) {
  if (minutes < 60) return '$minutes min';
  final h = minutes ~/ 60, m = minutes % 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

/// "Today", "Tomorrow", "Yesterday", else "Saturday".
String relativeDayName(LocalDate day, LocalDate today) {
  final d = today.daysUntil(day);
  if (d == 0) return 'Today';
  if (d == 1) return 'Tomorrow';
  if (d == -1) return 'Yesterday';
  return _df('EEEE').format(day.utcMidnight);
}

String weekdayShort(LocalDate d) => _df('EEE').format(d.utcMidnight);
String weekdayLong(LocalDate d) => _df('EEEE').format(d.utcMidnight);
String monthDay(LocalDate d) => _df('MMM d').format(d.utcMidnight);
String longDate(LocalDate d) => _df('EEEE, MMMM d').format(d.utcMidnight);
String monthYear(LocalDate d) => _df('MMMM y').format(d.utcMidnight);

/// "March 14, 1985": a date whose year matters (a birthday).
String dateWithYear(LocalDate d) => _df('MMMM d, y').format(d.utcMidnight);

/// "Sep 28 – Oct 4, 2026" or "Oct 5 – 11, 2026".
String formatDateSpan(LocalDate start, LocalDate endInclusive) {
  if (start == endInclusive) return _df('EEEE, MMM d, y').format(start.utcMidnight);
  if (start.year != endInclusive.year) {
    return '${_df('MMM d, y').format(start.utcMidnight)} – ${_df('MMM d, y').format(endInclusive.utcMidnight)}';
  }
  if (start.month == endInclusive.month) return '${_df('MMM d').format(start.utcMidnight)} – ${endInclusive.day}, ${start.year}';
  return '${_df('MMM d').format(start.utcMidnight)} – ${_df('MMM d').format(endInclusive.utcMidnight)}, ${start.year}';
}

/// "63°" in household units (no unit letter, the household knows).
String formatTemp(double? celsius, {required bool imperial}) =>
    celsius == null ? '–°' : '${displayTemp(celsius, imperial: imperial).round()}°';

/// Rain amount: "0.3 in", "<0.1 in", "4 mm".
String formatPrecip(double? mm, {required bool imperial}) {
  if (mm == null) return '–';
  if (imperial) {
    final inches = mm / 25.4;
    if (inches > 0 && inches < 0.05) return '<0.1 in';
    return '${inches.toStringAsFixed(inches < 1 ? 2 : 1).replaceFirst(RegExp(r'0$'), '')} in';
  }
  if (mm > 0 && mm < 0.5) return '<1 mm';
  return '${mm.round()} mm';
}

String formatWind(double? kph, {required bool imperial}) =>
    kph == null ? '–' : '${displayWind(kph, imperial: imperial).round()} ${imperial ? 'mph' : 'km/h'}';

/// "as of 7:42" for stale data (FR-WX-09).
String formatAsOf(DateTime wall, {required bool h24}) => 'as of ${formatTime(wall, h24: h24)}';

/// Friendly greeting by hour.
String greeting(int hour) => switch (hour) {
      < 5 => 'Good night',
      < 12 => 'Good morning',
      < 17 => 'Good afternoon',
      < 21 => 'Good evening',
      _ => 'Good night',
    };
