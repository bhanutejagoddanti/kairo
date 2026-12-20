import 'dart:convert';

import '../../core/utils/dates.dart';

enum TaskStatus {
  pending('pending'),
  inProgress('in_progress'),
  done('done'),
  cancelled('cancelled');

  const TaskStatus(this.db);
  final String db;
  static TaskStatus parse(String s) => values.firstWhere((v) => v.db == s, orElse: () => pending);
  bool get isOpen => this == pending || this == inProgress;
}

const priorityNames = ['low', 'medium', 'high', 'urgent'];
String priorityLabel(int p) => const ['Low', 'Medium', 'High', 'Urgent'][p.clamp(0, 3)];

class Task {
  final String id;
  final String title;
  final String description;
  final TaskStatus status;
  final int priority; // 0..3
  final DateTime? dueAt;
  final int? estimatedMinutes;
  final int actualMinutes;
  final DateTime? startedAt; // running timer
  final String? category;
  final String source; // manual | ai | voice | quick
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? completedAt;

  // Hydrated on demand (not columns)
  final List<Subtask> subtasks;
  final List<String> dependsOn;

  const Task({
    required this.id,
    required this.title,
    this.description = '',
    this.status = TaskStatus.pending,
    this.priority = 1,
    this.dueAt,
    this.estimatedMinutes,
    this.actualMinutes = 0,
    this.startedAt,
    this.category,
    this.source = 'manual',
    required this.createdAt,
    required this.updatedAt,
    this.completedAt,
    this.subtasks = const [],
    this.dependsOn = const [],
  });

  bool get isDone => status == TaskStatus.done;
  bool isOverdue(DateTime now) => status.isOpen && dueAt != null && dueAt!.isBefore(now);
  int get subtasksDone => subtasks.where((s) => s.done).length;

  Task copyWith({
    String? title,
    String? description,
    TaskStatus? status,
    int? priority,
    DateTime? dueAt,
    bool clearDue = false,
    int? estimatedMinutes,
    bool clearEstimate = false,
    int? actualMinutes,
    DateTime? startedAt,
    bool clearStarted = false,
    String? category,
    DateTime? updatedAt,
    DateTime? completedAt,
    bool clearCompleted = false,
    List<Subtask>? subtasks,
    List<String>? dependsOn,
  }) =>
      Task(
        id: id,
        title: title ?? this.title,
        description: description ?? this.description,
        status: status ?? this.status,
        priority: priority ?? this.priority,
        dueAt: clearDue ? null : (dueAt ?? this.dueAt),
        estimatedMinutes: clearEstimate ? null : (estimatedMinutes ?? this.estimatedMinutes),
        actualMinutes: actualMinutes ?? this.actualMinutes,
        startedAt: clearStarted ? null : (startedAt ?? this.startedAt),
        category: category ?? this.category,
        source: source,
        createdAt: createdAt,
        updatedAt: updatedAt ?? DateTime.now(),
        completedAt: clearCompleted ? null : (completedAt ?? this.completedAt),
        subtasks: subtasks ?? this.subtasks,
        dependsOn: dependsOn ?? this.dependsOn,
      );

  Map<String, Object?> toRow() => {
        'id': id,
        'title': title,
        'description': description,
        'status': status.db,
        'priority': priority,
        'due_at': dueAt == null ? null : toDb(dueAt!),
        'estimated_minutes': estimatedMinutes,
        'actual_minutes': actualMinutes,
        'started_at': startedAt == null ? null : toDb(startedAt!),
        'category': category,
        'source': source,
        'created_at': toDb(createdAt),
        'updated_at': toDb(updatedAt),
        'completed_at': completedAt == null ? null : toDb(completedAt!),
      };

  factory Task.fromRow(Map<String, Object?> r) => Task(
        id: r['id'] as String,
        title: r['title'] as String,
        description: (r['description'] as String?) ?? '',
        status: TaskStatus.parse(r['status'] as String),
        priority: r['priority'] as int,
        dueAt: fromDbN(r['due_at']),
        estimatedMinutes: r['estimated_minutes'] as int?,
        actualMinutes: (r['actual_minutes'] as int?) ?? 0,
        startedAt: fromDbN(r['started_at']),
        category: r['category'] as String?,
        source: (r['source'] as String?) ?? 'manual',
        createdAt: fromDb(r['created_at'] as int),
        updatedAt: fromDb(r['updated_at'] as int),
        completedAt: fromDbN(r['completed_at']),
      );

  /// Compact representation sent to Gemini (local times, no internals).
  Map<String, Object?> toAiJson() => {
        'id': id,
        'title': title,
        if (description.isNotEmpty) 'description': description,
        'status': status.db,
        'priority': priorityNames[priority],
        if (dueAt != null) 'due_at': isoLocal(dueAt!),
        if (estimatedMinutes != null) 'estimated_minutes': estimatedMinutes,
        if (subtasks.isNotEmpty) 'subtasks': [for (final s in subtasks) {'title': s.title, 'done': s.done}],
        if (dependsOn.isNotEmpty) 'depends_on': dependsOn,
      };
}

class Subtask {
  final String id;
  final String taskId;
  final String title;
  final bool done;
  final int position;
  const Subtask({required this.id, required this.taskId, required this.title, this.done = false, this.position = 0});

  Subtask copyWith({String? title, bool? done, int? position}) =>
      Subtask(id: id, taskId: taskId, title: title ?? this.title, done: done ?? this.done, position: position ?? this.position);

  factory Subtask.fromRow(Map<String, Object?> r) => Subtask(
        id: r['id'] as String,
        taskId: r['task_id'] as String,
        title: r['title'] as String,
        done: (r['done'] as int) == 1,
        position: r['position'] as int,
      );
}

enum BlockStatus {
  active('active'),
  superseded('superseded'),
  missed('missed'),
  done('done');

  const BlockStatus(this.db);
  final String db;
  static BlockStatus parse(String s) => values.firstWhere((v) => v.db == s, orElse: () => active);
}

class ScheduleBlock {
  final String id;
  final String taskId;
  final DateTime start;
  final DateTime end;
  final bool locked;
  final BlockStatus status;
  final String? reason;
  final DateTime createdAt;

  const ScheduleBlock({
    required this.id,
    required this.taskId,
    required this.start,
    required this.end,
    this.locked = false,
    this.status = BlockStatus.active,
    this.reason,
    required this.createdAt,
  });

  int get minutes => end.difference(start).inMinutes;

  factory ScheduleBlock.fromRow(Map<String, Object?> r) => ScheduleBlock(
        id: r['id'] as String,
        taskId: r['task_id'] as String,
        start: fromDb(r['start_at'] as int),
        end: fromDb(r['end_at'] as int),
        locked: (r['locked'] as int) == 1,
        status: BlockStatus.parse(r['status'] as String),
        reason: r['reason'] as String?,
        createdAt: fromDb(r['created_at'] as int),
      );
}

/// A weekly recurring free window, minutes from local midnight.
class AvailabilityWindow {
  final String id;
  final int weekday; // 1 = Monday .. 7 = Sunday
  final int startMinute;
  final int endMinute;
  const AvailabilityWindow({required this.id, required this.weekday, required this.startMinute, required this.endMinute});

  factory AvailabilityWindow.fromRow(Map<String, Object?> r) => AvailabilityWindow(
        id: r['id'] as String,
        weekday: r['weekday'] as int,
        startMinute: r['start_minute'] as int,
        endMinute: r['end_minute'] as int,
      );
}

class ChatMessage {
  final String id;
  final String role; // user | assistant | action | error
  final String content;
  final DateTime createdAt;
  final Map<String, Object?> meta;
  const ChatMessage({required this.id, required this.role, required this.content, required this.createdAt, this.meta = const {}});

  factory ChatMessage.fromRow(Map<String, Object?> r) => ChatMessage(
        id: r['id'] as String,
        role: r['role'] as String,
        content: r['content'] as String,
        createdAt: fromDb(r['created_at'] as int),
        meta: r['meta'] == null ? const {} : (jsonDecode(r['meta'] as String) as Map).cast<String, Object?>(),
      );
}

class ActivityEntry {
  final String action;
  final String? taskId;
  final DateTime at;
  const ActivityEntry(this.action, this.taskId, this.at);
}
