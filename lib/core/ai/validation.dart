import '../database/task_repository.dart';

/// Thrown when model-provided arguments fail validation. The message is sent
/// back to Gemini as the function result so it can correct itself.
class ValidationError implements Exception {
  final String message;
  ValidationError(this.message);
  @override
  String toString() => message;
}

/// Strict validation of untrusted (model or user) input before it can reach
/// SQLite. Nothing from Gemini is written without passing through here.
class TaskValidator {
  TaskValidator({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final DateTime Function() _clock;

  static const maxTitle = 200;
  static const maxDescription = 2000;
  static const maxSubtasks = 25;
  static const maxEstimate = 100 * 60; // 100 hours: big goals are chunked by the scheduler

  String title(Object? v, {String field = 'title'}) {
    if (v is! String) throw ValidationError('$field must be a string');
    final t = v.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (t.isEmpty) throw ValidationError('$field must not be empty');
    if (t.length > maxTitle) throw ValidationError('$field longer than $maxTitle characters');
    return t;
  }

  String description(Object? v) {
    if (v == null) return '';
    if (v is! String) throw ValidationError('description must be a string');
    final t = v.trim();
    if (t.length > maxDescription) return t.substring(0, maxDescription);
    return t;
  }

  /// Accepts "low|medium|high|urgent" or 0..3.
  int priority(Object? v, {int fallback = 1}) {
    if (v == null) return fallback;
    if (v is int && v >= 0 && v <= 3) return v;
    if (v is num && v >= 0 && v <= 3) return v.round();
    if (v is String) {
      switch (v.trim().toLowerCase()) {
        case 'low':
          return 0;
        case 'medium':
        case 'normal':
          return 1;
        case 'high':
          return 2;
        case 'urgent':
        case 'critical':
          return 3;
      }
    }
    throw ValidationError('priority must be one of low, medium, high, urgent');
  }

  int? estimate(Object? v) {
    if (v == null) return null;
    final n = v is num ? v.round() : (v is String ? int.tryParse(v.trim()) : null);
    if (n == null) throw ValidationError('estimated_minutes must be an integer');
    if (n < 1 || n > maxEstimate) throw ValidationError('estimated_minutes must be between 1 and $maxEstimate');
    return n;
  }

  /// Parses an ISO-8601 date/time. Without an offset it is local time.
  /// A date without time means end of that day (23:59 local).
  DateTime? dateTime(Object? v, {String field = 'due_at'}) {
    if (v == null) return null;
    if (v is! String) throw ValidationError('$field must be an ISO-8601 string');
    final s = v.trim();
    if (s.isEmpty) return null;
    DateTime? d;
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
      final p = DateTime.tryParse(s);
      if (p != null) d = DateTime(p.year, p.month, p.day, 23, 59);
    } else {
      d = DateTime.tryParse(s);
      if (d != null && d.isUtc) d = d.toLocal();
    }
    if (d == null) throw ValidationError('$field "$s" is not a valid ISO-8601 date/time');
    final now = _clock();
    if (d.isBefore(DateTime(now.year - 1)) || d.isAfter(DateTime(now.year + 5))) {
      throw ValidationError('$field "$s" is out of the allowed range');
    }
    return d;
  }

  List<String> subtasks(Object? v) {
    if (v == null) return const [];
    if (v is! List) throw ValidationError('subtasks must be an array of strings');
    final out = <String>[];
    for (final s in v) {
      final str = s is Map ? s['title'] : s;
      if (str is! String || str.trim().isEmpty) continue;
      out.add(title(str, field: 'subtask'));
      if (out.length == maxSubtasks) break;
    }
    return out;
  }

  String? category(Object? v) {
    if (v is! String) return null;
    final t = v.trim();
    if (t.isEmpty) return null;
    return t.length > 40 ? t.substring(0, 40) : t;
  }

  /// Validates one task object from `create_task`.
  TaskDraft draft(Map<String, Object?> m, {required String source, List<String> dependsOnIds = const []}) {
    return TaskDraft(
      title: title(m['title']),
      description: description(m['description']),
      priority: priority(m['priority']),
      dueAt: dateTime(m['due_at']),
      estimatedMinutes: estimate(m['estimated_minutes']),
      subtasks: subtasks(m['subtasks']),
      dependsOnIds: dependsOnIds,
      category: category(m['category']),
      source: source,
    );
  }

  static final _uuid = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
  String taskId(Object? v) {
    if (v is! String || !_uuid.hasMatch(v.trim().toLowerCase())) {
      throw ValidationError('task_id must be an existing task id (UUID) from get_tasks or the context');
    }
    return v.trim().toLowerCase();
  }
}
