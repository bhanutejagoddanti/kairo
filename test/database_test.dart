import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/core/ai/tool_executor.dart';
import 'package:smart_todo/core/analytics/analytics_service.dart';
import 'package:smart_todo/core/database/app_database.dart';
import 'package:smart_todo/core/database/task_repository.dart';
import 'package:smart_todo/core/scheduler/schedule_service.dart';
import 'package:smart_todo/shared/models/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();
  late AppDatabase db;
  late TaskRepository repo;
  late ScheduleService sched;
  late ToolExecutor exec;
  final changed = <String>{};

  setUp(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath, factory: databaseFactoryFfi);
    repo = TaskRepository(db);
    sched = ScheduleService(repo);
    changed.clear();
    exec = ToolExecutor(
      repo: repo,
      schedules: sched,
      analytics: AnalyticsService(repo),
      onChanged: (ids) async => changed.addAll(ids),
    );
    // Make every day fully available so tests don't depend on the weekday.
    await repo.replaceAvailability([
      for (var d = 1; d <= 7; d++) AvailabilityWindow(id: '00000000-0000-4000-8000-00000000000$d', weekday: d, startMinute: 0, endMinute: 1440),
    ]);
  });

  tearDown(() => db.close());

  test('migrations create schema with defaults and foreign keys on', () async {
    final prefs = await repo.preferences();
    expect(prefs['ai_model'], 'gemini-flash-latest');
    final fk = await db.db.rawQuery('PRAGMA foreign_keys');
    expect(fk.first.values.first, 1);
    final v = await db.db.getVersion();
    expect(v, 2);
  });

  test('CRUD with subtasks, dependencies, cascade delete', () async {
    final a = await repo.createTask(const TaskDraft(title: 'Research', subtasks: ['Read', 'Notes'], estimatedMinutes: 60));
    final b = await repo.createTask(TaskDraft(title: 'Write', dependsOnIds: [a.id]));
    expect(a.subtasks.length, 2);
    expect(b.dependsOn, [a.id]);
    // Cycle refused
    expect(await repo.addDependency(a.id, b.id), isFalse);
    await repo.completeTask(a.id);
    expect((await repo.getTask(a.id))!.isDone, isTrue);
    await repo.deleteTask(a.id);
    final subs = await db.db.query('subtasks', where: 'task_id = ?', whereArgs: [a.id]);
    expect(subs, isEmpty);
    expect((await repo.getTask(b.id))!.dependsOn, isEmpty); // cascade
  });

  test('timestamps stored as UTC millis', () async {
    final due = DateTime(2027, 3, 1, 9, 30);
    final t = await repo.createTask(TaskDraft(title: 'x', dueAt: due));
    final row = (await db.db.query('tasks', where: 'id = ?', whereArgs: [t.id])).first;
    expect(row['due_at'], due.toUtc().millisecondsSinceEpoch);
    expect(t.dueAt, due);
  });

  test('executor: create_task batch with deps auto-schedules in order', () async {
    final r = await exec.execute('create_task', {
      'tasks': [
        {'title': 'Write report', 'estimated_minutes': 60, 'depends_on': ['Collect data'], 'priority': 'high'},
        {'title': 'Collect data', 'estimated_minutes': 45, 'subtasks': ['Export CSV', 'Clean']},
      ]
    });
    expect(r['error'], isNull, reason: '$r');
    final created = (r['created'] as List).cast<Map>();
    expect(created.length, 2);
    expect(created.every((c) => c['scheduled'] != null), isTrue, reason: '$r');
    final write = created.firstWhere((c) => c['title'] == 'Write report');
    final collect = created.firstWhere((c) => c['title'] == 'Collect data');
    final wStart = DateTime.parse(((write['scheduled'] as List).first as Map)['start'] as String);
    final cEnd = DateTime.parse(((collect['scheduled'] as List).last as Map)['end'] as String);
    expect(wStart.isBefore(cEnd), isFalse);
    expect(changed.length, 2);
  });

  test('executor: invalid input changes nothing', () async {
    final r = await exec.execute('create_task', {
      'tasks': [
        {'title': 'ok'},
        {'title': 'bad', 'due_at': 'someday'},
      ]
    });
    expect(r['error'], contains('Invalid arguments'));
    expect(await repo.listTasks(), isEmpty);
    final r2 = await exec.execute('update_task', {'task_id': 'not-a-uuid', 'title': 'x'});
    expect(r2['error'], isNotNull);
    final r3 = await exec.execute('drop_database', {});
    expect(r3['error'], contains('Unknown function'));
  });

  test('executor: delete requires confirmation', () async {
    final t = await repo.createTask(const TaskDraft(title: 'Temp'));
    final r = await exec.execute('delete_task', {'task_id': t.id});
    expect(r['status'], 'awaiting_user_confirmation');
    expect(await repo.getTask(t.id), isNotNull);
    expect(exec.raised.single.destructive, isTrue);
    await exec.raised.single.run();
    expect(await repo.getTask(t.id), isNull);
  });

  test('reschedule all is a major change that needs confirmation; locked blocks stay', () async {
    final a = await repo.createTask(const TaskDraft(title: 'A', estimatedMinutes: 30));
    final b = await repo.createTask(const TaskDraft(title: 'B', estimatedMinutes: 30));
    await sched.autoSchedule(a);
    await sched.autoSchedule(b);
    final aBlock = (await repo.blocksForTask(a.id)).single;
    await repo.setBlockLocked(aBlock.id, true);
    final r = await exec.execute('reschedule_tasks', {'scope': 'all'});
    expect(r['status'], 'awaiting_user_confirmation');
    await exec.raised.single.run();
    final aAfter = (await repo.blocksForTask(a.id)).single;
    expect(aAfter.id, aBlock.id); // locked block untouched
    final history = await repo.blocksForTask(b.id, history: true);
    expect(history.where((x) => x.status == BlockStatus.superseded).length, 1);
  });

  test('missed blocks are marked missed and rescheduled into the future', () async {
    final t = await repo.createTask(const TaskDraft(title: 'Missed one', estimatedMinutes: 30));
    final past = DateTime.now().subtract(const Duration(hours: 3));
    await repo.placeBlock(t.id, past, past.add(const Duration(minutes: 30)), locked: false);
    final r = await sched.recoverMissed();
    expect(r.rescheduledTaskIds, [t.id]);
    final blocks = await repo.blocksForTask(t.id);
    expect(blocks.single.start.isAfter(DateTime.now().subtract(const Duration(minutes: 1))), isTrue);
    final hist = await repo.blocksForTask(t.id, history: true);
    expect(hist.any((b) => b.status == BlockStatus.missed), isTrue);
  });

  test('locked missed block is reported, not moved', () async {
    final t = await repo.createTask(const TaskDraft(title: 'Locked', estimatedMinutes: 30));
    final past = DateTime.now().subtract(const Duration(hours: 3));
    await repo.placeBlock(t.id, past, past.add(const Duration(minutes: 30)), locked: true);
    final r = await sched.recoverMissed();
    expect(r.lockedMissedTaskIds, [t.id]);
    expect(r.rescheduledTaskIds, isEmpty);
  });

  test('productivity summary counts completions', () async {
    final t = await repo.createTask(TaskDraft(title: 'Done today', dueAt: DateTime.now().add(const Duration(minutes: 5)), estimatedMinutes: 30));
    await repo.createTask(TaskDraft(title: 'Late', dueAt: DateTime.now().subtract(const Duration(hours: 1))));
    await repo.completeTask(t.id, actualMinutes: 45);
    final s = await AnalyticsService(repo).summary('today');
    expect(s.completed, 1);
    expect(s.overdue, 1);
    expect(s.estimateRatio, 1.5);
    final r = await exec.execute('get_productivity_summary', {'period': 'week'});
    expect(r['completed'], 1);
  });
}
