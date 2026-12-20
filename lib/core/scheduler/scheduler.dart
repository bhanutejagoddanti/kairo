/// Deterministic scheduling engine (pure Dart, no Flutter / DB imports).
///
/// Gemini may *suggest* ordering and priorities, but every placement is
/// computed and validated here. The algorithm:
///   1. Expand weekly availability windows into concrete free intervals over
///      the planning horizon, starting at `now`.
///   2. Subtract busy time (locked blocks and blocks of tasks that are not
///      being rescheduled), padded by the break length.
///   3. Topologically sort the tasks by dependencies (cycles are reported),
///      breaking ties by deadline, then priority, then shorter-first.
///   4. Earliest-fit each task, splitting long tasks into chunks between
///      [ScheduleRequest.minChunk] and [ScheduleRequest.maxChunk] minutes with
///      a break after each chunk. Dependents start after their prerequisites.
///   5. Report issues (missed deadline, no room in horizon, cycles). Issues
///      on important tasks set [ScheduleResult.needsConfirmation].
library;

class SchedTask {
  final String id;
  final String title;
  final int minutes;
  final DateTime? deadline;
  final int priority; // 0..3
  final List<String> dependsOn;

  /// Optional ordering hint (e.g. Gemini's recommended order). Lower first.
  /// Applied after deadlines, before priority.
  final int rank;
  const SchedTask({
    required this.id,
    this.title = '',
    required this.minutes,
    this.deadline,
    this.priority = 1,
    this.dependsOn = const [],
    this.rank = 1 << 20,
  });
}

class Interval {
  final DateTime start;
  final DateTime end;
  const Interval(this.start, this.end);
  int get minutes => end.difference(start).inMinutes;
  bool overlaps(Interval o) => start.isBefore(o.end) && o.start.isBefore(end);
  @override
  String toString() => 'Interval($start → $end)';
}

class Busy extends Interval {
  final String? taskId;
  final bool locked;
  const Busy(super.start, super.end, {this.taskId, this.locked = false});
}

/// A weekly window: weekday 1..7 (Mon..Sun), minutes since local midnight.
class WeeklyWindow {
  final int weekday;
  final int startMinute;
  final int endMinute;
  const WeeklyWindow(this.weekday, this.startMinute, this.endMinute);
}

class Placement {
  final String taskId;
  final DateTime start;
  final DateTime end;
  const Placement(this.taskId, this.start, this.end);
  int get minutes => end.difference(start).inMinutes;
  @override
  String toString() => 'Placement($taskId $start → $end)';
}

enum IssueKind { deadlineMiss, noSlot, cycle, dependencyOpen }

class ScheduleIssue {
  final String taskId;
  final IssueKind kind;
  final String message;
  final bool important;
  final List<String> conflictsWith;
  const ScheduleIssue(this.taskId, this.kind, this.message, {this.important = false, this.conflictsWith = const []});
  @override
  String toString() => 'Issue($kind $taskId: $message)';
}

class ScheduleRequest {
  final List<SchedTask> tasks;
  final List<Busy> busy;
  final List<WeeklyWindow> windows;
  final DateTime now;
  final int horizonDays;
  final int breakMinutes;
  final int minChunk;
  final int maxChunk;

  /// Earliest start for tasks whose prerequisites are outside this request.
  final Map<String, DateTime> readyAt;

  const ScheduleRequest({
    required this.tasks,
    required this.windows,
    required this.now,
    this.busy = const [],
    this.horizonDays = 14,
    this.breakMinutes = 10,
    this.minChunk = 25,
    this.maxChunk = 120,
    this.readyAt = const {},
  });
}

class ScheduleResult {
  final List<Placement> placements;
  final List<ScheduleIssue> issues;
  const ScheduleResult(this.placements, this.issues);
  bool get needsConfirmation => issues.any((i) => i.important);
  List<Placement> forTask(String id) => placements.where((p) => p.taskId == id).toList();
}

class Scheduler {
  const Scheduler();

  /// Rounds up to the next 5-minute boundary so blocks look tidy.
  static DateTime roundUp(DateTime t) {
    final extra = (5 - t.minute % 5) % 5;
    final base = DateTime(t.year, t.month, t.day, t.hour, t.minute);
    final r = base.add(Duration(minutes: extra));
    return (extra == 0 && (t.second > 0 || t.millisecond > 0)) ? r.add(const Duration(minutes: 5)) : r;
  }

  /// Free intervals in [now, now + horizon) after subtracting busy time.
  List<Interval> freeIntervals(ScheduleRequest r) {
    final start = roundUp(r.now);
    final raw = <Interval>[];
    final day0 = DateTime(start.year, start.month, start.day);
    for (var i = 0; i < r.horizonDays; i++) {
      final d = DateTime(day0.year, day0.month, day0.day + i);
      for (final w in r.windows.where((w) => w.weekday == d.weekday)) {
        var a = DateTime(d.year, d.month, d.day).add(Duration(minutes: w.startMinute));
        final b = DateTime(d.year, d.month, d.day).add(Duration(minutes: w.endMinute));
        if (!b.isAfter(start)) continue;
        if (a.isBefore(start)) a = start;
        if (b.difference(a).inMinutes > 0) raw.add(Interval(a, b));
      }
    }
    raw.sort((x, y) => x.start.compareTo(y.start));
    final pad = Duration(minutes: r.breakMinutes);
    final busy = r.busy.map((b) => Interval(b.start.subtract(pad), b.end.add(pad))).toList()
      ..sort((x, y) => x.start.compareTo(y.start));
    var free = raw;
    for (final b in busy) {
      free = _subtract(free, b);
    }
    return free.where((i) => i.minutes >= 5).toList();
  }

  static List<Interval> _subtract(List<Interval> list, Interval cut) {
    final out = <Interval>[];
    for (final i in list) {
      if (!i.overlaps(cut)) {
        out.add(i);
        continue;
      }
      if (i.start.isBefore(cut.start)) out.add(Interval(i.start, cut.start));
      if (cut.end.isBefore(i.end)) out.add(Interval(cut.end, i.end));
    }
    return out;
  }

  /// Dependency-aware ordering. Returns (ordered tasks, ids in a cycle).
  (List<SchedTask>, Set<String>) order(List<SchedTask> tasks) {
    final byId = {for (final t in tasks) t.id: t};
    final indeg = {for (final t in tasks) t.id: 0};
    final children = <String, List<String>>{};
    for (final t in tasks) {
      for (final d in t.dependsOn) {
        if (!byId.containsKey(d)) continue; // external dependency: handled by readyAt
        indeg[t.id] = indeg[t.id]! + 1;
        (children[d] ??= []).add(t.id);
      }
    }
    int cmp(SchedTask a, SchedTask b) {
      final ad = a.deadline, bd = b.deadline;
      if (ad != null && bd != null && ad != bd) return ad.compareTo(bd);
      if (ad != null && bd == null) return -1;
      if (ad == null && bd != null) return 1;
      if (a.rank != b.rank) return a.rank.compareTo(b.rank);
      if (a.priority != b.priority) return b.priority.compareTo(a.priority);
      return a.minutes.compareTo(b.minutes);
    }

    final ready = tasks.where((t) => indeg[t.id] == 0).toList()..sort(cmp);
    final out = <SchedTask>[];
    while (ready.isNotEmpty) {
      final t = ready.removeAt(0);
      out.add(t);
      for (final c in children[t.id] ?? const <String>[]) {
        indeg[c] = indeg[c]! - 1;
        if (indeg[c] == 0) {
          ready.add(byId[c]!);
          ready.sort(cmp);
        }
      }
    }
    final cyc = tasks.where((t) => !out.contains(t)).map((t) => t.id).toSet();
    return (out, cyc);
  }

  ScheduleResult plan(ScheduleRequest r) {
    var free = freeIntervals(r);
    final (ordered, cycle) = order(r.tasks);
    final issues = <ScheduleIssue>[
      for (final id in cycle)
        ScheduleIssue(id, IssueKind.cycle, 'Circular dependency – cannot order this task.', important: true),
    ];
    final placements = <Placement>[];
    final finishAt = <String, DateTime>{};
    final brk = Duration(minutes: r.breakMinutes);
    final horizonEnd = r.now.add(Duration(days: r.horizonDays));

    for (final t in ordered) {
      var earliest = r.readyAt[t.id] ?? r.now;
      for (final d in t.dependsOn) {
        final f = finishAt[d];
        if (f != null && f.isAfter(earliest)) earliest = f;
      }
      final snapshot = List<Interval>.of(free);
      final mine = <Placement>[];
      var remaining = t.minutes;
      var i = 0;
      while (remaining > 0 && i < free.length) {
        final iv = free[i];
        final s = iv.start.isBefore(earliest) ? earliest : iv.start;
        final avail = iv.end.difference(s).inMinutes;
        final need = remaining < r.minChunk ? remaining : r.minChunk;
        if (avail < need) {
          i++;
          continue;
        }
        var chunk = remaining;
        if (chunk > r.maxChunk) chunk = r.maxChunk;
        if (chunk > avail) chunk = avail;
        // Don't leave a sliver smaller than minChunk for later.
        final left = remaining - chunk;
        if (left > 0 && left < r.minChunk && chunk - (r.minChunk - left) >= r.minChunk) {
          chunk -= (r.minChunk - left);
        }
        final e = s.add(Duration(minutes: chunk));
        mine.add(Placement(t.id, s, e));
        remaining -= chunk;
        // Consume [s, e + break) from this interval.
        final repl = <Interval>[];
        if (s.difference(iv.start).inMinutes >= 5) repl.add(Interval(iv.start, s));
        final after = e.add(brk);
        if (iv.end.difference(after).inMinutes >= 5) repl.add(Interval(after, iv.end));
        free.replaceRange(i, i + 1, repl);
        earliest = after; // later chunks of the same task come after this one
        i = 0;
        while (i < free.length && !free[i].end.isAfter(earliest)) {
          i++;
        }
      }

      if (remaining > 0) {
        free = snapshot; // roll back partial placement
        issues.add(ScheduleIssue(
          t.id,
          IssueKind.noSlot,
          'Not enough free time in the next ${r.horizonDays} days (needs ${t.minutes} min).',
          important: t.priority >= 2 || t.deadline != null,
        ));
        continue;
      }
      placements.addAll(mine);
      finishAt[t.id] = mine.last.end;
      final dl = t.deadline;
      if (dl != null && mine.last.end.isAfter(dl)) {
        final competitors = placements
            .where((p) => p.taskId != t.id && p.start.isBefore(dl))
            .map((p) => p.taskId)
            .toSet()
            .toList();
        issues.add(ScheduleIssue(
          t.id,
          IssueKind.deadlineMiss,
          dl.isBefore(r.now)
              ? 'Deadline already passed.'
              : 'Cannot finish before the deadline with the current plan.',
          important: true,
          conflictsWith: competitors,
        ));
      }
      if (mine.last.end.isAfter(horizonEnd)) {
        // Should not happen (intervals are bounded) – defensive.
        issues.add(ScheduleIssue(t.id, IssueKind.noSlot, 'Beyond planning horizon.'));
      }
    }
    return ScheduleResult(placements, issues);
  }

  /// Validates a full proposed schedule. Returns human-readable violations;
  /// an empty list means the schedule is valid.
  List<String> validate({
    required List<Placement> placements,
    required List<Busy> busy,
    required List<WeeklyWindow> windows,
    Map<String, List<String>> dependsOn = const {},
  }) {
    final errs = <String>[];
    for (final p in placements) {
      if (!p.end.isAfter(p.start)) errs.add('${p.taskId}: non-positive duration');
      final inWindow = windows.any((w) {
        if (w.weekday != p.start.weekday) return false;
        final d0 = DateTime(p.start.year, p.start.month, p.start.day);
        final a = d0.add(Duration(minutes: w.startMinute));
        final b = d0.add(Duration(minutes: w.endMinute));
        return !p.start.isBefore(a) && !p.end.isAfter(b);
      });
      if (!inWindow) errs.add('${p.taskId}: outside availability');
    }
    final all = [
      ...placements.map((p) => Interval(p.start, p.end)),
      ...busy,
    ]..sort((a, b) => a.start.compareTo(b.start));
    for (var i = 1; i < all.length; i++) {
      if (all[i].start.isBefore(all[i - 1].end)) errs.add('Overlap at ${all[i].start}');
    }
    DateTime? endOf(String id) {
      final ps = placements.where((p) => p.taskId == id);
      return ps.isEmpty ? null : ps.map((p) => p.end).reduce((a, b) => a.isAfter(b) ? a : b);
    }

    DateTime? startOf(String id) {
      final ps = placements.where((p) => p.taskId == id);
      return ps.isEmpty ? null : ps.map((p) => p.start).reduce((a, b) => a.isBefore(b) ? a : b);
    }

    dependsOn.forEach((task, deps) {
      final s = startOf(task);
      if (s == null) return;
      for (final d in deps) {
        final e = endOf(d);
        if (e != null && s.isBefore(e)) errs.add('$task starts before prerequisite $d ends');
      }
    });
    return errs;
  }
}
