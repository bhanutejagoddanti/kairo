import '../../shared/models/models.dart';
import '../analytics/analytics_service.dart';
import '../database/task_repository.dart';
import '../scheduler/schedule_service.dart';
import '../scheduler/scheduler.dart';
import '../utils/dates.dart';
import '../utils/uuid.dart';
import 'validation.dart';

/// An action Gemini requested that needs the user's approval
/// (deletes and major schedule changes). Shown as a card in the chat.
class PendingAction {
  final String id;
  final String title;
  final String detail;
  final String confirmLabel;
  final bool destructive;
  final Future<String> Function() run;
  PendingAction({
    required this.title,
    required this.detail,
    required this.run,
    this.confirmLabel = 'Confirm',
    this.destructive = false,
  }) : id = uuidV4();
}

/// Executes Gemini function calls. Flutter, not the model, owns every write:
/// arguments are validated, ids are checked against SQLite, and destructive or
/// disruptive operations are deferred to [PendingAction]s.
class ToolExecutor {
  ToolExecutor({
    required this.repo,
    required this.schedules,
    required this.analytics,
    required this.onChanged,
    TaskValidator? validator,
    this.autoSchedule = true,
    this.source = 'ai',
  }) : v = validator ?? TaskValidator();

  final TaskRepository repo;
  final ScheduleService schedules;
  final AnalyticsService analytics;
  final TaskValidator v;

  /// Called with affected task ids after any write (reminder sync + UI refresh).
  final Future<void> Function(Set<String> taskIds) onChanged;
  bool autoSchedule;
  String source;

  /// Pending confirmations raised during the current turn.
  final List<PendingAction> raised = [];

  /// Tasks created during the current turn.
  final List<String> createdIds = [];

  /// Function calls executed during the current turn.
  int calls = 0;

  void resetTurn() {
    raised.clear();
    createdIds.clear();
    calls = 0;
  }

  Future<Map<String, Object?>> execute(String name, Map<String, Object?> args) async {
    calls++;
    try {
      return switch (name) {
        'create_task' => await _create(args),
        'update_task' => await _update(args),
        'delete_task' => await _delete(args),
        'complete_task' => await _complete(args),
        'get_tasks' => await _get(args),
        'get_availability' => await _availability(args),
        'generate_schedule' => await _generate(args),
        'reschedule_tasks' => await _reschedule(args),
        'get_productivity_summary' => await _summary(args),
        _ => {'error': 'Unknown function "$name".'},
      };
    } on ValidationError catch (e) {
      return {'error': 'Invalid arguments: ${e.message}. Nothing was changed.'};
    } catch (e) {
      return {'error': 'Failed: $e'};
    }
  }

  Future<Task> _requireTask(Object? id) async {
    final tid = v.taskId(id);
    final t = await repo.getTask(tid);
    if (t == null) throw ValidationError('no task with id $tid');
    return t;
  }

  List<Map<String, String>> _blocksJson(Iterable<({DateTime start, DateTime end})> b) =>
      [for (final x in b) {'start': isoLocal(x.start), 'end': isoLocal(x.end)}];

  // ------------------------------------------------------------ create_task

  Future<Map<String, Object?>> _create(Map<String, Object?> args) async {
    final raw = args['tasks'];
    final items = raw is List ? raw.whereType<Map>().map((m) => m.cast<String, Object?>()).toList() : <Map<String, Object?>>[];
    // Tolerate a single task passed flat.
    if (items.isEmpty && args['title'] != null) items.add(args);
    if (items.isEmpty) throw ValidationError('tasks must be a non-empty array');
    if (items.length > 15) throw ValidationError('at most 15 tasks per call');

    // Validate everything first: all-or-nothing.
    final drafts = [for (final m in items) v.draft(m, source: source)];
    final titleToIndex = {for (var i = 0; i < drafts.length; i++) drafts[i].title.toLowerCase(): i};
    final depSpecs = <int, List<String>>{};
    for (var i = 0; i < items.length; i++) {
      final d = items[i]['depends_on'];
      if (d is List) depSpecs[i] = d.whereType<String>().toList();
    }

    final created = <Task>[];
    for (final d in drafts) {
      created.add(await repo.createTask(d));
    }
    // Resolve dependencies by in-batch title or existing id.
    final depWarnings = <String>[];
    for (final e in depSpecs.entries) {
      final t = created[e.key];
      for (final ref in e.value) {
        String? depId;
        final idx = titleToIndex[ref.trim().toLowerCase()];
        if (idx != null) {
          depId = created[idx].id;
        } else {
          try {
            depId = (await _requireTask(ref)).id;
          } catch (_) {
            depWarnings.add('Unknown dependency "$ref" for "${t.title}" ignored.');
          }
        }
        if (depId != null && !await repo.addDependency(t.id, depId)) {
          depWarnings.add('Dependency "${t.title}" → "$ref" would create a cycle; ignored.');
        }
      }
    }
    createdIds.addAll(created.map((t) => t.id));

    // Auto-schedule as one batch so dependencies are ordered correctly.
    final result = <String, Object?>{};
    final scheduled = <String, List<Map<String, String>>>{};
    final attention = <String>[];
    if (autoSchedule) {
      final fresh = [for (final t in created) (await repo.getTask(t.id))!];
      final schedulable = fresh.where((t) => t.estimatedMinutes != null).toList();
      if (schedulable.isNotEmpty) {
        final p = await schedules.propose(schedulable, reason: 'auto');
        if (!p.requiresConfirmation && !p.isEmpty) {
          await schedules.apply(p);
          for (final pl in p.result.placements) {
            (scheduled[pl.taskId] ??= []).add({'start': isoLocal(pl.start), 'end': isoLocal(pl.end)});
          }
        } else if (!p.isEmpty) {
          attention.add(p.confirmationReason ?? 'Schedule has conflicts.');
          _raiseSchedule(p, 'Schedule new tasks despite conflicts?');
        } else {
          attention.addAll(p.result.issues.map((i) => i.message));
        }
      }
    }
    await onChanged(created.map((t) => t.id).toSet());
    result['created'] = [
      for (final t in created)
        {
          'id': t.id,
          'title': t.title,
          if (t.dueAt != null) 'due_at': isoLocal(t.dueAt!),
          'priority': priorityNames[t.priority],
          if (scheduled[t.id] != null) 'scheduled': scheduled[t.id],
        }
    ];
    if (depWarnings.isNotEmpty) result['warnings'] = depWarnings;
    if (attention.isNotEmpty) {
      result['needs_user_attention'] = attention;
      result['note'] = 'A confirmation card is shown to the user for the conflicting schedule.';
    }
    return result;
  }

  // ------------------------------------------------------------ update_task

  Future<Map<String, Object?>> _update(Map<String, Object?> a) async {
    var t = await _requireTask(a['task_id']);
    final before = t;
    if (a.containsKey('title')) t = t.copyWith(title: v.title(a['title']));
    if (a.containsKey('description')) t = t.copyWith(description: v.description(a['description']));
    if (a.containsKey('priority')) t = t.copyWith(priority: v.priority(a['priority']));
    if (a.containsKey('estimated_minutes')) {
      final e = v.estimate(a['estimated_minutes']);
      t = e == null ? t.copyWith(clearEstimate: true) : t.copyWith(estimatedMinutes: e);
    }
    if (a.containsKey('due_at')) {
      final d = v.dateTime(a['due_at']);
      t = d == null ? t.copyWith(clearDue: true) : t.copyWith(dueAt: d);
    }
    if (a['status'] is String) {
      final s = TaskStatus.parse(a['status'] as String);
      if (s == TaskStatus.done) throw ValidationError('use complete_task to finish a task');
      t = t.copyWith(status: s, clearCompleted: true);
    }
    await repo.updateTask(t);
    final subs = v.subtasks(a['add_subtasks']);
    if (subs.isNotEmpty) await repo.addSubtasks(t.id, subs);
    final deps = a['add_dependencies'];
    final depNotes = <String>[];
    if (deps is List) {
      for (final d in deps.whereType<String>()) {
        final dep = await _requireTask(d);
        if (!await repo.addDependency(t.id, dep.id)) depNotes.add('Cycle with "${dep.title}" – skipped.');
      }
    }

    // Timing changed and the task had future unlocked blocks → re-plan it.
    final timingChanged = before.dueAt != t.dueAt || before.estimatedMinutes != t.estimatedMinutes;
    Map<String, Object?>? sched;
    if (timingChanged) {
      final blocks = await repo.blocksForTask(t.id);
      if (blocks.any((b) => !b.locked)) {
        final p = await schedules.propose([(await repo.getTask(t.id))!], reason: 'updated', replaceExisting: true);
        if (!p.result.needsConfirmation && !p.isEmpty) {
          await schedules.apply(p);
          sched = {'rescheduled': _blocksJson(p.result.placements.map((x) => (start: x.start, end: x.end)))};
        } else if (!p.isEmpty) {
          _raiseSchedule(p, 'Reschedule "${t.title}"?');
          sched = {'needs_user_attention': p.confirmationReason};
        }
      } else if (blocks.any((b) => b.locked)) {
        sched = {'note': 'Task has a locked time block which was not moved.'};
      }
    }
    await onChanged({t.id});
    return {
      'updated': (await repo.getTask(t.id))!.toAiJson(),
      ...?sched,
      if (depNotes.isNotEmpty) 'warnings': depNotes,
    };
  }

  // ------------------------------------------------------------ delete_task

  Future<Map<String, Object?>> _delete(Map<String, Object?> a) async {
    final t = await _requireTask(a['task_id']);
    raised.add(PendingAction(
      title: 'Delete "${t.title}"?',
      detail: 'This removes the task, its subtasks, schedule and reminders. It cannot be undone.',
      confirmLabel: 'Delete',
      destructive: true,
      run: () async {
        if (await repo.getTask(t.id) == null) return 'Already deleted.';
        await repo.deleteTask(t.id);
        await onChanged({t.id});
        return 'Deleted "${t.title}".';
      },
    ));
    return {'status': 'awaiting_user_confirmation', 'message': 'The user must confirm the deletion in the app.'};
  }

  // ---------------------------------------------------------- complete_task

  Future<Map<String, Object?>> _complete(Map<String, Object?> a) async {
    final t = await _requireTask(a['task_id']);
    if (t.isDone) return {'status': 'already_done', 'title': t.title};
    final act = a['actual_minutes'] == null ? null : v.estimate(a['actual_minutes']);
    await repo.completeTask(t.id, actualMinutes: act);
    await onChanged({t.id});
    final openDependents = (await repo.listTasks(open: true)).where((x) => x.dependsOn.contains(t.id)).map((x) => x.title);
    return {
      'completed': t.title,
      if (openDependents.isNotEmpty) 'now_unblocked': openDependents.toList(),
    };
  }

  // --------------------------------------------------------------- get_tasks

  Future<Map<String, Object?>> _get(Map<String, Object?> a) async {
    final filter = (a['filter'] as String?) ?? 'open';
    final limit = ((a['limit'] as num?)?.toInt() ?? 10).clamp(1, 25);
    final q = (a['query'] as String?)?.trim() ?? '';
    final now = DateTime.now();
    List<Task> list;
    if (q.isNotEmpty) {
      list = await repo.searchTasks(q, limit: 25);
    } else {
      list = await repo.listTasks(open: filter == 'done' ? false : (filter == 'all' ? null : true), limit: 200);
    }
    list = list.where((t) {
      switch (filter) {
        case 'today':
          return t.status.isOpen && t.dueAt != null && sameDay(t.dueAt!, now);
        case 'overdue':
          return t.isOverdue(now);
        case 'upcoming':
          return t.status.isOpen && t.dueAt != null && t.dueAt!.isAfter(now);
        case 'done':
          return t.isDone;
        case 'open':
          return t.status.isOpen;
        default:
          return true;
      }
    }).take(limit).toList();
    final out = <Map<String, Object?>>[];
    for (final t in list) {
      final blocks = await repo.blocksForTask(t.id);
      out.add({
        ...t.toAiJson(),
        if (blocks.isNotEmpty)
          'scheduled': [
            for (final b in blocks.take(4)) {'start': isoLocal(b.start), 'end': isoLocal(b.end), if (b.locked) 'locked': true}
          ],
      });
    }
    return {'count': out.length, 'tasks': out};
  }

  // -------------------------------------------------------- get_availability

  Future<Map<String, Object?>> _availability(Map<String, Object?> a) async {
    final days = ((a['days'] as num?)?.toInt() ?? 2).clamp(1, 7);
    final free = await schedules.freeTime(days: days);
    final windows = await repo.availability();
    return {
      'working_hours': [
        for (final w in windows)
          '${weekdayShort(w.weekday)} ${two(w.startMinute ~/ 60)}:${two(w.startMinute % 60)}-${two(w.endMinute ~/ 60)}:${two(w.endMinute % 60)}'
      ],
      'free_slots': [
        for (final f in free.take(30)) {'start': isoLocal(f.start), 'end': isoLocal(f.end), 'minutes': f.minutes}
      ],
      'total_free_minutes': free.fold<int>(0, (s, f) => s + f.minutes),
    };
  }

  // ------------------------------------------------------- generate_schedule

  Future<List<Task>> _tasksFrom(Object? ids) async {
    if (ids is List && ids.isNotEmpty) {
      return [for (final id in ids) await _requireTask(id)];
    }
    return repo.listTasks(open: true);
  }

  List<String> _order(Object? o) => o is List ? o.whereType<String>().map((s) => s.trim().toLowerCase()).toList() : const [];

  Map<String, Object?> _proposalJson(ScheduleProposal p) => {
        'placements': [
          for (final pl in p.result.placements)
            {'task': p.titles[pl.taskId] ?? pl.taskId, 'start': isoLocal(pl.start), 'end': isoLocal(pl.end)}
        ],
        if (p.result.issues.isNotEmpty)
          'issues': [
            for (final i in p.result.issues) {'task': p.titles[i.taskId] ?? i.taskId, 'issue': i.message}
          ],
      };

  Future<Map<String, Object?>> _generate(Map<String, Object?> a) async {
    final tasks = await _tasksFrom(a['task_ids']);
    final p = await schedules.propose(tasks, reason: 'ai_plan', orderHint: _order(a['order']));
    if (p.isEmpty) {
      return {
        'status': 'nothing_to_schedule',
        if (p.result.issues.isNotEmpty) ..._proposalJson(p),
        'hint': 'Tasks may already be scheduled; use reschedule_tasks to move them.',
      };
    }
    if (!p.requiresConfirmation) {
      await schedules.apply(p);
      await onChanged(p.taskIds);
      return {'status': 'applied', ..._proposalJson(p)};
    }
    _raiseSchedule(p, 'Apply this schedule?', explanation: a['explanation'] as String?);
    return {'status': 'awaiting_user_confirmation', 'reason': p.confirmationReason, ..._proposalJson(p)};
  }

  // ------------------------------------------------------- reschedule_tasks

  Future<Map<String, Object?>> _reschedule(Map<String, Object?> a) async {
    final scope = (a['scope'] as String?) ?? 'missed';
    if (scope == 'missed') {
      final r = await schedules.recoverMissed();
      final changed = {...r.rescheduledTaskIds, ...r.lockedMissedTaskIds};
      if (changed.isNotEmpty) await onChanged(changed);
      if (r.pendingProposal != null) {
        _raiseSchedule(r.pendingProposal!, 'Reschedule missed tasks?');
      }
      return {
        'rescheduled_count': r.rescheduledTaskIds.length,
        if (r.lockedMissedTaskIds.isNotEmpty)
          'locked_missed': 'Some missed blocks are locked by the user and were not moved.',
        if (r.pendingProposal != null) 'status': 'awaiting_user_confirmation',
      };
    }
    final tasks = scope == 'all' ? await repo.listTasks(open: true) : await _tasksFrom(a['task_ids']);
    final p = await schedules.propose(tasks, reason: 'ai_reschedule', replaceExisting: true, orderHint: _order(a['order']));
    if (p.isEmpty) return {'status': 'nothing_to_schedule', ..._proposalJson(p)};
    if (!p.requiresConfirmation) {
      await schedules.apply(p);
      await onChanged(p.taskIds);
      return {'status': 'applied', ..._proposalJson(p)};
    }
    _raiseSchedule(p, 'Apply the new schedule?', explanation: a['explanation'] as String?);
    return {'status': 'awaiting_user_confirmation', 'reason': p.confirmationReason, ..._proposalJson(p)};
  }

  void _raiseSchedule(ScheduleProposal p, String title, {String? explanation}) {
    final lines = <String>[
      if (explanation != null && explanation.trim().isNotEmpty) explanation.trim(),
      for (final pl in p.result.placements.take(6))
        '• ${p.titles[pl.taskId] ?? 'Task'} — ${fmtRelativeDay(pl.start)} ${fmtTimeRange(pl.start, pl.end)}',
      if (p.result.placements.length > 6) '• …and ${p.result.placements.length - 6} more',
      for (final i in p.result.issues.where((i) => i.kind != IssueKind.dependencyOpen))
        '⚠ ${p.titles[i.taskId] ?? 'Task'}: ${i.message}',
      if (p.replaced.isNotEmpty) 'Moves ${p.replaced.length} existing block(s). Locked blocks stay put.',
    ];
    raised.add(PendingAction(
      title: title,
      detail: lines.join('\n'),
      confirmLabel: 'Apply',
      run: () async {
        await schedules.apply(p);
        await onChanged(p.taskIds);
        return 'Schedule applied (${p.result.placements.length} block(s)).';
      },
    ));
  }

  // ------------------------------------------------ get_productivity_summary

  Future<Map<String, Object?>> _summary(Map<String, Object?> a) async {
    final s = await analytics.summary((a['period'] as String?) ?? 'week');
    return s.toJson();
  }
}
