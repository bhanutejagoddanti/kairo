/// Lightweight date helpers (replaces the `intl` package for our needs).
///
/// Storage rule: every timestamp in SQLite is UTC epoch milliseconds.
/// Conversion to local time happens only at the UI / AI-prompt boundary.
library;

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _wdLong = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];

int toDb(DateTime d) => d.toUtc().millisecondsSinceEpoch;
DateTime fromDb(int ms) => DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
DateTime? fromDbN(Object? ms) => ms == null ? null : fromDb(ms as int);

DateTime dayStart(DateTime d) => DateTime(d.year, d.month, d.day);
DateTime dayEnd(DateTime d) => DateTime(d.year, d.month, d.day + 1);
bool sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

/// Monday-based week start.
DateTime weekStart(DateTime d) => dayStart(d).subtract(Duration(days: d.weekday - 1));

String two(int n) => n.toString().padLeft(2, '0');

String fmtTime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final m = d.minute == 0 ? '' : ':${two(d.minute)}';
  return '$h$m ${d.hour < 12 ? 'am' : 'pm'}';
}

String fmtTimeRange(DateTime a, DateTime b) => '${fmtTime(a)} – ${fmtTime(b)}';
String fmtShortDate(DateTime d) => '${_wd[d.weekday - 1]}, ${d.day} ${_months[d.month - 1]}';
String fmtMonthYear(DateTime d) => '${_monthsLong[d.month - 1]} ${d.year}';
String weekdayShort(int weekday) => _wd[weekday - 1];
String weekdayLong(int weekday) => _wdLong[weekday - 1];
String monthShort(int m) => _months[m - 1];

const _monthsLong = [
  'January', 'February', 'March', 'April', 'May', 'June',
  'July', 'August', 'September', 'October', 'November', 'December'
];

/// "Today", "Tomorrow", "Yesterday" or a short date.
String fmtRelativeDay(DateTime d, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final diff = dayStart(d).difference(dayStart(n)).inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Tomorrow';
  if (diff == -1) return 'Yesterday';
  if (diff > 1 && diff < 7) return _wdLong[d.weekday - 1];
  return fmtShortDate(d);
}

String fmtDue(DateTime d, {DateTime? now}) => '${fmtRelativeDay(d, now: now)} · ${fmtTime(d)}';

String fmtMinutes(int m) {
  if (m < 60) return '${m}m';
  final h = m ~/ 60, r = m % 60;
  return r == 0 ? '${h}h' : '${h}h ${r}m';
}

String greeting(DateTime now) {
  final h = now.hour;
  if (h < 5) return 'Working late';
  if (h < 12) return 'Good morning';
  if (h < 17) return 'Good afternoon';
  return 'Good evening';
}

/// Local ISO-8601 without offset, e.g. 2026-12-21T18:00 (what the model sees).
String isoLocal(DateTime d) {
  final l = d.toLocal();
  return '${l.year}-${two(l.month)}-${two(l.day)}T${two(l.hour)}:${two(l.minute)}';
}

/// Timezone offset string like +05:30.
String tzOffset(DateTime d) {
  final o = d.timeZoneOffset;
  final sign = o.isNegative ? '-' : '+';
  final a = o.abs();
  return '$sign${two(a.inHours)}:${two(a.inMinutes % 60)}';
}
