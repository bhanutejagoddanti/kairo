import '../database/task_repository.dart';

/// Offline natural-language quick-add.
///
/// This is a deterministic parser – not an AI – used when there is no network
/// or API key so task capture never stops working. It understands phrases like:
///   "Call mom tomorrow at 5pm 30m !high"
///   "Submit report by friday 10am urgent"
///   "Gym today 7:30pm for 1h"
///   "Pay rent on 2027-01-01"
/// Several tasks can be separated by ";" or new lines.
class QuickParser {
  QuickParser({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;

  static const _weekdays = {
    'monday': 1, 'mon': 1, 'tuesday': 2, 'tue': 2, 'tues': 2, 'wednesday': 3, 'wed': 3,
    'thursday': 4, 'thu': 4, 'thurs': 4, 'friday': 5, 'fri': 5, 'saturday': 6, 'sat': 6, 'sunday': 7, 'sun': 7,
  };

  List<TaskDraft> parseMany(String input, {String source = 'quick'}) => input
      .split(RegExp(r'[;\n]+'))
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .map((s) => parse(s, source: source))
      .whereType<TaskDraft>()
      .toList();

  TaskDraft? parse(String input, {String source = 'quick'}) {
    var s = ' ${input.trim()} ';
    final now = _clock();
    int priority = 1;
    int? minutes;
    DateTime? day;
    int? hour, minute;

    String take(RegExp re, void Function(RegExpMatch m) f) {
      final m = re.firstMatch(s);
      if (m != null) {
        f(m);
        s = s.replaceRange(m.start, m.end, ' ');
      }
      return s;
    }

    // Priority
    take(RegExp(r'\s(!{1,3}|!?(urgent|asap|critical)|!?high(\s+priority)?|!?low(\s+priority)?|!?medium(\s+priority)?)(?=\s)', caseSensitive: false), (m) {
      final t = m.group(1)!.toLowerCase().replaceAll('!', '');
      if (t.isEmpty) {
        priority = (m.group(1)!.length).clamp(1, 3);
      } else if (t.startsWith('urgent') || t.startsWith('asap') || t.startsWith('critical')) {
        priority = 3;
      } else if (t.startsWith('high')) {
        priority = 2;
      } else if (t.startsWith('low')) {
        priority = 0;
      } else {
        priority = 1;
      }
    });

    // Duration: "for 1h", "30m", "1.5 hours", "45 min"
    take(RegExp(r'\s(?:for\s+)?(\d+(?:\.\d+)?)\s*(h|hr|hrs|hour|hours|m|min|mins|minute|minutes)(?=\s)', caseSensitive: false), (m) {
      final v = double.parse(m.group(1)!);
      minutes = m.group(2)!.toLowerCase().startsWith('h') ? (v * 60).round() : v.round();
    });

    // Explicit ISO date
    take(RegExp(r'\s(?:on\s+|by\s+)?(\d{4}-\d{2}-\d{2})(?=\s)'), (m) {
      day = DateTime.tryParse(m.group(1)!);
    });

    // Relative day
    take(RegExp(r'\s(?:by\s+|on\s+|due\s+)?(today|tonight|tomorrow|tmrw|day after tomorrow|next week)(?=\s)', caseSensitive: false), (m) {
      final t = m.group(1)!.toLowerCase();
      final base = DateTime(now.year, now.month, now.day);
      if (t == 'today') day = base;
      if (t == 'tonight') {
        day = base;
        hour ??= 20;
        minute ??= 0;
      }
      if (t == 'tomorrow' || t == 'tmrw') day = base.add(const Duration(days: 1));
      if (t == 'day after tomorrow') day = base.add(const Duration(days: 2));
      if (t == 'next week') day = base.add(Duration(days: 8 - now.weekday));
    });

    // Weekday ("by friday", "next monday", "on tue")
    if (day == null) {
      take(RegExp(r'\s(?:by\s+|on\s+|this\s+|next\s+)?(monday|tuesday|wednesday|thursday|friday|saturday|sunday|mon|tues|tue|wed|thurs|thu|fri|sat|sun)(?=\s)', caseSensitive: false), (m) {
        final wd = _weekdays[m.group(1)!.toLowerCase()]!;
        var delta = (wd - now.weekday) % 7;
        if (delta == 0) delta = 7;
        final base = DateTime(now.year, now.month, now.day);
        day = base.add(Duration(days: delta));
      });
    }

    // Time "at 5pm", "5:30 pm", "17:00", "noon"
    take(RegExp(r'\s(?:at\s+|@\s*)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)(?=\s)', caseSensitive: false), (m) {
      var h = int.parse(m.group(1)!);
      final mm = int.tryParse(m.group(2) ?? '0') ?? 0;
      final pm = m.group(3)!.toLowerCase() == 'pm';
      if (h == 12) h = 0;
      hour = h + (pm ? 12 : 0);
      minute = mm;
    });
    if (hour == null) {
      take(RegExp(r'\s(?:at\s+|@\s*)?([01]?\d|2[0-3]):([0-5]\d)(?=\s)'), (m) {
        hour = int.parse(m.group(1)!);
        minute = int.parse(m.group(2)!);
      });
    }
    if (hour == null) {
      take(RegExp(r'\s(?:at\s+)?(noon|midnight|morning|evening)(?=\s)', caseSensitive: false), (m) {
        final t = m.group(1)!.toLowerCase();
        hour = switch (t) { 'noon' => 12, 'midnight' => 23, 'morning' => 9, _ => 18 };
        minute = t == 'midnight' ? 59 : 0;
      });
    }

    DateTime? due;
    if (day != null || hour != null) {
      final d = day ?? DateTime(now.year, now.month, now.day);
      due = DateTime(d.year, d.month, d.day, hour ?? 23, minute ?? (hour == null ? 59 : 0));
      if (day == null && due.isBefore(now)) due = due.add(const Duration(days: 1));
    }

    final title = s
        .replaceAll(RegExp(r'\s+(by|on|at|due|for)\s*$', caseSensitive: false), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (title.isEmpty) return null;
    final clean = title[0].toUpperCase() + title.substring(1);
    return TaskDraft(
      title: clean.length > 200 ? clean.substring(0, 200) : clean,
      priority: priority,
      dueAt: due,
      estimatedMinutes: minutes,
      source: source,
    );
  }
}
