import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../../shared/models/models.dart';
import '../utils/dates.dart';
import '../utils/uuid.dart';
import 'app_database.dart';

/// Validated input for creating a task. Built only by [TaskValidator]
/// (AI path) or by the UI forms, never from raw model output.
class TaskDraft {
  final String title;
  final String description;
  final int priority;
  final DateTime? dueAt;
  final int? estimatedMinutes;
  final List<String> subtasks;
  final List<String> dependsOnIds;
  final String? category;
  final String source;

  const TaskDraft({
    required this.title,
    this.description = '',
    this.priority = 1,
    this.dueAt,
    this.estimatedMinutes,
    this.subtasks = const [],
    this.dependsOnIds = const [],
    this.category,
    this.source = 'manual',
  });
}

class DayStat {
  final DateTime day;
  final int completed;
  final int due; // tasks due that day (open or done)
  const DayStat(this.day, this.completed, this.due);
}

/// All SQL lives here. Every multi-row write is wrapped in a transaction.
class TaskRepository {
  TaskRepository(this._adb);
  final AppDatabase _adb;
  Database get _db => _adb.db;

  // ---------------------------------------------------------------- tasks

  Future<Task> createTask(TaskDraft d) async {
    final now = DateTime.now();
    final task = Task(
      id: uuidV4(),
      title: d.title,
      description: d.description,
      priority: d.priority,
      dueAt: d.dueAt,
      estimatedMinutes: d.estimatedMinutes,
      category: d.category,
      source: d.source,
      createdAt: now,
      updatedAt: now,
    );
    await _db.transaction((tx) async {
      await tx.insert('tasks', task.toRow());
      for (var i = 0; i < d.subtasks.length; i++) {
        await tx.insert('subtasks', {
          'id': uuidV4(),
          'task_id': task.id,
          'title': d.subtasks[i],
          'done': 0,
          'position': i,
          'created_at': toDb(now),
        });
      }
      for (final dep in d.dependsOnIds) {
        await tx.insert('task_dependencies', {'task_id': task.id, 'depends_on_id': dep},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await _log(tx, 'created', task.id, {'source': d.source});
    });
    return (await getTask(task.id))!;
  }

  Future<void> updateTask(Task t) async {
    await _db.transaction((tx) async {
      await tx.update('tasks', t.copyWith(updatedAt: DateTime.now()).toRow(), where: 'id = ?', whereArgs: [t.id]);
      await _log(tx, 'updated', t.id, null);
    });
  }

  /// Marks complete, stops any running timer, closes active schedule blocks.
  Future<Task?> completeTask(String id, {int? actualMinutes}) async {
    final t = await getTask(id);
    if (t == null) return null;
    final now = DateTime.now();
    var actual = actualMinutes ?? t.actualMinutes;
    if (actualMinutes == null && t.startedAt != null) {
      actual += now.difference(t.startedAt!).inMinutes.clamp(0, 24 * 60);
    }
    await _db.transaction((tx) async {
      await tx.update(
          'tasks',
          {
            'status': TaskStatus.done.db,
            'completed_at': toDb(now),
            'updated_at': toDb(now),
            'started_at': null,
            'actual_minutes': actual,
          },
          where: 'id = ?',
          whereArgs: [id]);
      await tx.update('schedules', {'status': BlockStatus.done.db},
          where: "task_id = ? AND status = 'active'", whereArgs: [id]);
      await _log(tx, 'completed', id, {'actual': actual});
    });
    return getTask(id);
  }

  Future<void> reopenTask(String id) async {
    await _db.transaction((tx) async {
      await tx.update('tasks', {'status': TaskStatus.pending.db, 'completed_at': null, 'updated_at': toDb(DateTime.now())},
          where: 'id = ?', whereArgs: [id]);
      await _log(tx, 'reopened', id, null);
    });
  }

  Future<void> deleteTask(String id) async {
    await _db.transaction((tx) async {
      await tx.delete('tasks', where: 'id = ?', whereArgs: [id]); // cascades
      await _log(tx, 'deleted', id, null);
    });
  }

  Future<Task?> getTask(String id) async {
    final rows = await _db.query('tasks', where: 'id = ?', whereArgs: [id], limit: 1);
    if (rows.isEmpty) return null;
    return (await _hydrate([Task.fromRow(rows.first)])).first;
  }

  /// Lists tasks. [open] filters to pending/in-progress.
  Future<List<Task>> listTasks({bool? open, int limit = 500}) async {
    final rows = await _db.query(
      'tasks',
      where: open == null ? null : (open ? "status IN ('pending','in_progress')" : "status IN ('done','cancelled')"),
      orderBy: open == false
          ? 'completed_at DESC'
          : 'CASE WHEN due_at IS NULL THEN 1 ELSE 0 END, due_at ASC, priority DESC, created_at DESC',
      limit: limit,
    );
    return _hydrate(rows.map(Task.fromRow).toList());
  }

  /// Keyword relevance search used to build compact AI context.
  Future<List<Task>> searchTasks(String query, {int limit = 8}) async {
    final words = query
        .toLowerCase()
        .split(RegExp(r'[^a-z0-9]+'))
        .where((w) => w.length > 3)
        .toSet()
        .take(6)
        .toList();
    if (words.isEmpty) return [];
    final where = words.map((_) => '(lower(title) LIKE ? OR lower(description) LIKE ?)').join(' OR ');
    final args = [for (final w in words) ...['%$w%', '%$w%']];
    final rows = await _db.query('tasks', where: where, whereArgs: args, orderBy: 'updated_at DESC', limit: limit);
    return _hydrate(rows.map(Task.fromRow).toList());
  }

  Future<List<Task>> _hydrate(List<Task> tasks) async {
    if (tasks.isEmpty) return tasks;
    final ids = tasks.map((t) => t.id).toList();
    final ph = List.filled(ids.length, '?').join(',');
    final subs = await _db.query('subtasks', where: 'task_id IN ($ph)', whereArgs: ids, orderBy: 'position');
    final deps = await _db.query('task_dependencies', where: 'task_id IN ($ph)', whereArgs: ids);
    final subMap = <String, List<Subtask>>{};
    for (final r in subs) {
      final s = Subtask.fromRow(r);
      (subMap[s.taskId] ??= []).add(s);
    }
    final depMap = <String, List<String>>{};
    for (final r in deps) {
      (depMap[r['task_id'] as String] ??= []).add(r['depends_on_id'] as String);
    }
    return [for (final t in tasks) t.copyWith(subtasks: subMap[t.id] ?? const [], dependsOn: depMap[t.id] ?? const [], updatedAt: t.updatedAt)];
  }

  Future<void> startTimer(String id) async {
    final now = DateTime.now();
    await _db.update('tasks', {'started_at': toDb(now), 'status': TaskStatus.inProgress.db, 'updated_at': toDb(now)},
        where: 'id = ?', whereArgs: [id]);
    await _log(_db, 'started', id, null);
  }

  Future<void> stopTimer(String id) async {
    final t = await getTask(id);
    if (t?.startedAt == null) return;
    final add = DateTime.now().difference(t!.startedAt!).inMinutes.clamp(0, 24 * 60);
    await _db.update('tasks', {'started_at': null, 'actual_minutes': t.actualMinutes + add, 'updated_at': toDb(DateTime.now())},
        where: 'id = ?', whereArgs: [id]);
  }

  // ------------------------------------------------------------- subtasks

  Future<void> addSubtask(String taskId, String title) async {
    final r = await _db.rawQuery('SELECT COALESCE(MAX(position), -1) + 1 AS p FROM subtasks WHERE task_id = ?', [taskId]);
    await _db.insert('subtasks', {
      'id': uuidV4(),
      'task_id': taskId,
      'title': title,
      'done': 0,
      'position': r.first['p'] as int,
      'created_at': toDb(DateTime.now()),
    });
  }

  Future<void> addSubtasks(String taskId, List<String> titles) async {
    await _db.transaction((tx) async {
      final r = await tx.rawQuery('SELECT COALESCE(MAX(position), -1) + 1 AS p FROM subtasks WHERE task_id = ?', [taskId]);
      var p = r.first['p'] as int;
      for (final t in titles) {
        await tx.insert('subtasks',
            {'id': uuidV4(), 'task_id': taskId, 'title': t, 'done': 0, 'position': p++, 'created_at': toDb(DateTime.now())});
      }
      await _log(tx, 'subtasks_added', taskId, {'count': titles.length});
    });
  }

  Future<void> toggleSubtask(String id, bool done) =>
      _db.update('subtasks', {'done': done ? 1 : 0}, where: 'id = ?', whereArgs: [id]);

  Future<void> deleteSubtask(String id) => _db.delete('subtasks', where: 'id = ?', whereArgs: [id]);

  // --------------------------------------------------------- dependencies

  /// Adds `taskId depends on dependsOn`; refuses if it would create a cycle.
  Future<bool> addDependency(String taskId, String dependsOn) async {
    if (taskId == dependsOn) return false;
    // Would dependsOn (transitively) depend on taskId?
    final rows = await _db.rawQuery('''
      WITH RECURSIVE chain(id) AS (
        SELECT depends_on_id FROM task_dependencies WHERE task_id = ?
        UNION SELECT d.depends_on_id FROM task_dependencies d JOIN chain c ON d.task_id = c.id
      ) SELECT 1 FROM chain WHERE id = ? LIMIT 1''', [dependsOn, taskId]);
    if (rows.isNotEmpty) return false;
    await _db.insert('task_dependencies', {'task_id': taskId, 'depends_on_id': dependsOn},
        conflictAlgorithm: ConflictAlgorithm.ignore);
    return true;
  }

  Future<void> removeDependency(String taskId, String dependsOn) =>
      _db.delete('task_dependencies', where: 'task_id = ? AND depends_on_id = ?', whereArgs: [taskId, dependsOn]);

  // ------------------------------------------------------------ schedules

  Future<List<ScheduleBlock>> activeBlocks({DateTime? from, DateTime? to}) async {
    final where = StringBuffer("status = 'active'");
    final args = <Object>[];
    if (from != null) {
      where.write(' AND end_at > ?');
      args.add(toDb(from));
    }
    if (to != null) {
      where.write(' AND start_at < ?');
      args.add(toDb(to));
    }
    final rows = await _db.query('schedules', where: where.toString(), whereArgs: args, orderBy: 'start_at');
    return rows.map(ScheduleBlock.fromRow).toList();
  }

  /// Blocks shown on the calendar: active plus done (history excluded).
  Future<List<ScheduleBlock>> calendarBlocks(DateTime from, DateTime to) async {
    final rows = await _db.query('schedules',
        where: "status IN ('active','done','missed') AND end_at > ? AND start_at < ?",
        whereArgs: [toDb(from), toDb(to)],
        orderBy: 'start_at');
    return rows.map(ScheduleBlock.fromRow).toList();
  }

  Future<List<ScheduleBlock>> blocksForTask(String taskId, {bool history = false}) async {
    final rows = await _db.query('schedules',
        where: history ? 'task_id = ?' : "task_id = ? AND status = 'active'",
        whereArgs: [taskId],
        orderBy: history ? 'created_at DESC' : 'start_at');
    return rows.map(ScheduleBlock.fromRow).toList();
  }

  /// Applies new blocks for [taskIds]: their unlocked active blocks become
  /// 'superseded' (history kept), then the new blocks are inserted.
  /// Locked blocks are never touched here.
  Future<List<ScheduleBlock>> applySchedule(
      Set<String> taskIds, List<({String taskId, DateTime start, DateTime end})> blocks, String reason) async {
    final now = DateTime.now();
    final inserted = <ScheduleBlock>[];
    await _db.transaction((tx) async {
      for (final id in taskIds) {
        await tx.update('schedules', {'status': BlockStatus.superseded.db},
            where: "task_id = ? AND status = 'active' AND locked = 0", whereArgs: [id]);
      }
      for (final b in blocks) {
        final blk = ScheduleBlock(id: uuidV4(), taskId: b.taskId, start: b.start, end: b.end, reason: reason, createdAt: now);
        await tx.insert('schedules', {
          'id': blk.id,
          'task_id': blk.taskId,
          'start_at': toDb(blk.start),
          'end_at': toDb(blk.end),
          'locked': 0,
          'status': 'active',
          'reason': reason,
          'created_at': toDb(now),
        });
        inserted.add(blk);
      }
      await _log(tx, 'scheduled', null, {'tasks': taskIds.length, 'blocks': blocks.length, 'reason': reason});
    });
    return inserted;
  }

  /// Manually placed block (user drag/edit). Locked by default.
  Future<void> placeBlock(String taskId, DateTime start, DateTime end, {bool locked = true, String? replaceId}) async {
    await _db.transaction((tx) async {
      if (replaceId != null) {
        await tx.update('schedules', {'status': BlockStatus.superseded.db}, where: 'id = ?', whereArgs: [replaceId]);
      }
      await tx.insert('schedules', {
        'id': uuidV4(),
        'task_id': taskId,
        'start_at': toDb(start),
        'end_at': toDb(end),
        'locked': locked ? 1 : 0,
        'status': 'active',
        'reason': 'manual',
        'created_at': toDb(DateTime.now()),
      });
      await _log(tx, 'manual_schedule', taskId, null);
    });
  }

  Future<void> setBlockLocked(String blockId, bool locked) =>
      _db.update('schedules', {'locked': locked ? 1 : 0}, where: 'id = ?', whereArgs: [blockId]);

  Future<void> removeBlock(String blockId) =>
      _db.update('schedules', {'status': BlockStatus.superseded.db}, where: 'id = ?', whereArgs: [blockId]);

  Future<void> markBlocksMissed(List<String> blockIds) async {
    if (blockIds.isEmpty) return;
    await _db.transaction((tx) async {
      for (final id in blockIds) {
        await tx.update('schedules', {'status': BlockStatus.missed.db}, where: 'id = ?', whereArgs: [id]);
      }
      await _log(tx, 'missed', null, {'blocks': blockIds.length});
    });
  }

  // --------------------------------------------------------- availability

  Future<List<AvailabilityWindow>> availability() async {
    final rows = await _db.query('availability', orderBy: 'weekday, start_minute');
    return rows.map(AvailabilityWindow.fromRow).toList();
  }

  Future<void> replaceAvailability(List<AvailabilityWindow> windows) async {
    await _db.transaction((tx) async {
      await tx.delete('availability');
      for (final w in windows) {
        await tx.insert('availability',
            {'id': w.id, 'weekday': w.weekday, 'start_minute': w.startMinute, 'end_minute': w.endMinute});
      }
    });
  }

  // ---------------------------------------------------------- preferences

  Future<Map<String, String>> preferences() async {
    final rows = await _db.query('preferences');
    return {for (final r in rows) r['key'] as String: r['value'] as String};
  }

  Future<void> setPreference(String key, String value) =>
      _db.insert('preferences', {'key': key, 'value': value}, conflictAlgorithm: ConflictAlgorithm.replace);

  // -------------------------------------------------------- conversations

  Future<ChatMessage> addMessage(String role, String content, {Map<String, Object?>? meta}) async {
    final m = ChatMessage(id: uuidV4(), role: role, content: content, createdAt: DateTime.now(), meta: meta ?? const {});
    await _db.insert('conversations', {
      'id': m.id,
      'role': role,
      'content': content,
      'meta': meta == null ? null : jsonEncode(meta),
      'created_at': toDb(m.createdAt),
    });
    return m;
  }

  Future<void> updateMessageMeta(String id, Map<String, Object?> meta) =>
      _db.update('conversations', {'meta': jsonEncode(meta)}, where: 'id = ?', whereArgs: [id]);

  Future<List<ChatMessage>> recentMessages({int limit = 60}) async {
    final rows = await _db.query('conversations', orderBy: 'created_at DESC', limit: limit);
    return rows.map(ChatMessage.fromRow).toList().reversed.toList();
  }

  Future<void> clearConversation() => _db.delete('conversations');

  // ------------------------------------------------------------ reminders

  Future<void> insertReminder(
      {required String taskId, String? scheduleId, required String kind, required DateTime fireAt, required int notificationId}) {
    return _db.insert('reminders', {
      'id': uuidV4(),
      'task_id': taskId,
      'schedule_id': scheduleId,
      'kind': kind,
      'fire_at': toDb(fireAt),
      'notification_id': notificationId,
      'created_at': toDb(DateTime.now()),
    });
  }

  Future<List<int>> deleteRemindersForTask(String taskId) async {
    final rows = await _db.query('reminders', columns: ['notification_id'], where: 'task_id = ?', whereArgs: [taskId]);
    await _db.delete('reminders', where: 'task_id = ?', whereArgs: [taskId]);
    return rows.map((r) => r['notification_id'] as int).toList();
  }

  Future<int> reminderCount() async =>
      Sqflite.firstIntValue(await _db.rawQuery('SELECT COUNT(*) FROM reminders WHERE fire_at > ?', [toDb(DateTime.now())])) ?? 0;

  // ------------------------------------------------------------- activity

  Future<void> log(String action, String? taskId, [Map<String, Object?>? detail]) => _log(_db, action, taskId, detail);

  Future<void> _log(DatabaseExecutor ex, String action, String? taskId, Map<String, Object?>? detail) => ex.insert('activity_logs', {
        'id': uuidV4(),
        'task_id': taskId,
        'action': action,
        'detail': detail == null ? null : jsonEncode(detail),
        'created_at': toDb(DateTime.now()),
      });

  Future<List<ActivityEntry>> recentActivity({int limit = 30}) async {
    final rows = await _db.query('activity_logs',
        where: "action NOT IN ('db_created','updated')", orderBy: 'created_at DESC', limit: limit);
    return [for (final r in rows) ActivityEntry(r['action'] as String, r['task_id'] as String?, fromDb(r['created_at'] as int))];
  }

  // ------------------------------------------------------------ analytics

  /// Per-day completed count and due count for the last [days] days.
  Future<List<DayStat>> dailyStats(int days, {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final start = dayStart(n).subtract(Duration(days: days - 1));
    final done = await _db.query('tasks',
        columns: ['completed_at'], where: "status = 'done' AND completed_at >= ?", whereArgs: [toDb(start)]);
    final due = await _db.query('tasks',
        columns: ['due_at', 'status'], where: "status <> 'cancelled' AND due_at >= ? AND due_at < ?",
        whereArgs: [toDb(start), toDb(dayEnd(n))]);
    final out = <DayStat>[];
    for (var i = 0; i < days; i++) {
      final d = start.add(Duration(days: i));
      final c = done.where((r) => sameDay(fromDb(r['completed_at'] as int), d)).length;
      final u = due.where((r) => sameDay(fromDb(r['due_at'] as int), d)).length;
      out.add(DayStat(d, c, u));
    }
    return out;
  }

  /// (estimated, actual) minutes for tasks completed since [since].
  Future<List<({String title, int est, int act})>> estimateVsActual(DateTime since) async {
    final rows = await _db.query('tasks',
        columns: ['title', 'estimated_minutes', 'actual_minutes'],
        where: "status = 'done' AND completed_at >= ? AND estimated_minutes IS NOT NULL AND actual_minutes > 0",
        whereArgs: [toDb(since)],
        orderBy: 'completed_at DESC',
        limit: 20);
    return [
      for (final r in rows)
        (title: r['title'] as String, est: r['estimated_minutes'] as int, act: r['actual_minutes'] as int)
    ];
  }
}
