import '../../shared/models/models.dart';
import '../database/task_repository.dart';
import 'scheduler.dart';

/// A computed schedule that has not been written yet.
class ScheduleProposal {
  final ScheduleResult result;
  final Set<String> taskIds;
  final Map<String, String> titles;
  final String reason;

  /// Existing active blocks that would be replaced (for the diff view).
  final List<ScheduleBlock> replaced;

  /// True when the user must approve (important conflicts or a major change).
  final bool requiresConfirmation;
  final String? confirmationReason;

  const ScheduleProposal({
    required this.result,
    required this.taskIds,
    required this.titles,
    required this.reason,
    this.replaced = const [],
    this.requiresConfirmation = false,
    this.confirmationReason,
  });

  bool get isEmpty => result.placements.isEmpty;
}

class MissedReport {
  final List<String> rescheduledTaskIds;
  final List<String> lockedMissedTaskIds;
  final ScheduleProposal? pendingProposal;
  const MissedReport(this.rescheduledTaskIds, this.lockedMissedTaskIds, this.pendingProposal);
}

/// Glue between SQLite and the pure [Scheduler].
class ScheduleService {
  ScheduleService(this.repo, {this.scheduler = const Scheduler()});
  final TaskRepository repo;
  final Scheduler scheduler;

  static const defaultEstimate = 30;

  Future<({List<WeeklyWindow> windows, int breakMin})> _settings() async {
    final windows = (await repo.availability()).map((w) => WeeklyWindow(w.weekday, w.startMinute, w.endMinute)).toList();
    final prefs = await repo.preferences();
    return (windows: windows, breakMin: int.tryParse(prefs['break_minutes'] ?? '') ?? 10);
  }

  /// Minutes still to schedule for [t], net of time already logged and
  /// future locked blocks (which stay put).
  int _remaining(Task t, List<ScheduleBlock> lockedFuture) {
    final est = t.estimatedMinutes ?? defaultEstimate;
    final locked = lockedFuture.where((b) => b.taskId == t.id).fold<int>(0, (a, b) => a + b.minutes);
    final r = est - t.actualMinutes - locked;
    return r < 0 ? 0 : (r < 15 && r > 0 ? 15 : r);
  }

  /// Plans [tasks] against existing commitments.
  ///
  /// [replaceExisting]: if true, these tasks' current unlocked blocks are
  /// discarded and re-planned (a "major change" that needs confirmation when
  /// they had future blocks); otherwise only unscheduled tasks are planned.
  Future<ScheduleProposal> propose(
    List<Task> tasks, {
    required String reason,
    bool replaceExisting = false,
    List<String> orderHint = const [],
    DateTime? now,
  }) async {
    final n = now ?? DateTime.now();
    final s = await _settings();
    final active = await repo.activeBlocks(from: n);
    final ids = tasks.map((t) => t.id).toSet();

    // Busy: everything except blocks we're allowed to replace.
    final busy = <Busy>[];
    final replaced = <ScheduleBlock>[];
    for (final b in active) {
      final replaceable = replaceExisting && ids.contains(b.taskId) && !b.locked;
      if (replaceable) {
        replaced.add(b);
      } else {
        busy.add(Busy(b.start, b.end, taskId: b.taskId, locked: b.locked));
      }
    }
    final lockedFuture = active.where((b) => b.locked).toList();

    final candidates = <SchedTask>[];
    final readyAt = <String, DateTime>{};
    final issues = <ScheduleIssue>[];
    for (final t in tasks) {
      if (!t.status.isOpen) continue;
      final hasFuture = active.any((b) => b.taskId == t.id && !b.locked);
      if (!replaceExisting && hasFuture) continue;
      final minutes = _remaining(t, lockedFuture);
      if (minutes == 0) continue;
      // Prerequisites outside this batch: start after their last block.
      for (final dep in t.dependsOn) {
        if (ids.contains(dep)) continue;
        final depTask = await repo.getTask(dep);
        if (depTask == null || !depTask.status.isOpen) continue;
        final depBlocks = active.where((b) => b.taskId == dep).toList();
        if (depBlocks.isEmpty) {
          issues.add(ScheduleIssue(t.id, IssueKind.dependencyOpen,
              'Waits on "${depTask.title}", which is not scheduled yet.'));
          continue;
        }
        final end = depBlocks.map((b) => b.end).reduce((a, b) => a.isAfter(b) ? a : b);
        final cur = readyAt[t.id];
        if (cur == null || end.isAfter(cur)) readyAt[t.id] = end;
      }
      final rank = orderHint.indexOf(t.id);
      candidates.add(SchedTask(
        id: t.id,
        title: t.title,
        minutes: minutes,
        deadline: t.dueAt,
        priority: t.priority,
        dependsOn: t.dependsOn,
        rank: rank < 0 ? 1 << 20 : rank,
      ));
    }

    final result = scheduler.plan(ScheduleRequest(
      tasks: candidates,
      busy: busy,
      windows: s.windows,
      now: n,
      breakMinutes: s.breakMin,
      readyAt: readyAt,
    ));

    // Safety net: never write a schedule the validator rejects.
    final errors = scheduler.validate(
      placements: result.placements,
      busy: busy,
      windows: s.windows,
      dependsOn: {for (final c in candidates) c.id: c.dependsOn},
    );
    if (errors.isNotEmpty) {
      throw StateError('Scheduler produced an invalid plan: ${errors.first}');
    }

    final merged = ScheduleResult(result.placements, [...issues, ...result.issues]);
    final major = replaced.isNotEmpty;
    final needs = merged.needsConfirmation || major;
    return ScheduleProposal(
      result: merged,
      taskIds: candidates.map((c) => c.id).toSet(),
      titles: {for (final t in tasks) t.id: t.title},
      reason: reason,
      replaced: replaced,
      requiresConfirmation: needs,
      confirmationReason: merged.needsConfirmation
          ? merged.issues.firstWhere((i) => i.important).message
          : (major ? 'This moves ${replaced.length} existing block(s).' : null),
    );
  }

  Future<List<ScheduleBlock>> apply(ScheduleProposal p) => repo.applySchedule(
        p.taskIds,
        [for (final pl in p.result.placements) (taskId: pl.taskId, start: pl.start, end: pl.end)],
        p.reason,
      );

  /// Auto-schedules one newly created/edited task if it fits cleanly.
  /// Returns the proposal; it was applied iff `!requiresConfirmation`.
  Future<ScheduleProposal> autoSchedule(Task t) async {
    final p = await propose([t], reason: 'auto');
    if (!p.requiresConfirmation && !p.isEmpty) await apply(p);
    return p;
  }

  /// Re-plans every open task (except locked blocks). Always a major change.
  Future<ScheduleProposal> planAll({List<String> orderHint = const []}) async {
    final open = await repo.listTasks(open: true);
    return propose(open, reason: 'plan_all', replaceExisting: true, orderHint: orderHint);
  }

  /// Missed-task recovery:
  ///  1. find active blocks that ended in the past for still-open tasks,
  ///  2. mark them missed (history kept),
  ///  3. compute new slots for the remaining work,
  ///  4. apply automatically when conflict-free, else return for approval.
  /// Locked blocks are reported, never moved silently.
  Future<MissedReport> recoverMissed({DateTime? now}) async {
    final n = now ?? DateTime.now();
    final all = await repo.activeBlocks();
    final past = all.where((b) => !b.end.isAfter(n)).toList();
    if (past.isEmpty) return const MissedReport([], [], null);

    final openIds = <String>{};
    final tasks = <Task>[];
    for (final id in past.map((b) => b.taskId).toSet()) {
      final t = await repo.getTask(id);
      if (t != null && t.status.isOpen) {
        openIds.add(id);
        tasks.add(t);
      }
    }
    // Past blocks of closed tasks: mark done; open ones: missed.
    final missed = past.where((b) => openIds.contains(b.taskId)).toList();
    await repo.markBlocksMissed(missed.map((b) => b.id).toList());

    final lockedMissed = missed.where((b) => b.locked).map((b) => b.taskId).toSet().toList();
    final movable = tasks.where((t) => !lockedMissed.contains(t.id)).toList();
    if (movable.isEmpty) return MissedReport(const [], lockedMissed, null);

    final p = await propose(movable, reason: 'missed', replaceExisting: true, now: n);
    // Replacing only *future* unlocked blocks of a missed task is part of
    // recovery, not a user-visible major change, so only issues gate it.
    final gated = p.result.needsConfirmation;
    if (!gated && !p.isEmpty) {
      await apply(p);
      return MissedReport(p.taskIds.toList(), lockedMissed, null);
    }
    return MissedReport(const [], lockedMissed, p.isEmpty ? null : p);
  }

  /// Free time summary for the AI (`get_availability`).
  Future<List<Interval>> freeTime({int days = 3, DateTime? now}) async {
    final n = now ?? DateTime.now();
    final s = await _settings();
    final active = await repo.activeBlocks(from: n);
    return scheduler.freeIntervals(ScheduleRequest(
      tasks: const [],
      windows: s.windows,
      now: n,
      horizonDays: days,
      breakMinutes: s.breakMin,
      busy: [for (final b in active) Busy(b.start, b.end, taskId: b.taskId, locked: b.locked)],
    ));
  }
}
