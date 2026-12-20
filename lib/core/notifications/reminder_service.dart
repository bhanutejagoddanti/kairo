import 'dart:math';

import '../analytics/analytics_service.dart';
import '../database/task_repository.dart';
import '../platform/native_bridge.dart';
import '../utils/dates.dart';

/// Keeps OS alarms in sync with SQLite. Reminder rows are the record of what
/// is scheduled with AlarmManager, so a task change can cancel exactly its
/// own alarms and re-create them (rescheduled tasks get updated reminders).
class ReminderService {
  ReminderService(this.repo, this.native);
  final TaskRepository repo;
  final NativeBridge native;
  final _rng = Random();

  static const dailySummaryId = 1;
  static const maxStartReminders = 4;

  int _newId() => 1000 + _rng.nextInt(0x7FFFFFFF - 1000);

  Future<int> _lead() async => int.tryParse((await repo.preferences())['reminder_lead_minutes'] ?? '') ?? 15;

  /// Cancels and recreates the reminders of one task.
  Future<void> syncTask(String taskId) async {
    for (final id in await repo.deleteRemindersForTask(taskId)) {
      await native.cancelNotification(id);
    }
    final t = await repo.getTask(taskId);
    if (t == null || !t.status.isOpen) return;
    final now = DateTime.now();
    final lead = Duration(minutes: await _lead());

    Future<void> add(String kind, DateTime at, String title, String body, {String? scheduleId}) async {
      if (!at.isAfter(now)) return;
      final id = _newId();
      await native.scheduleNotification(id: id, at: at, title: title, body: body, taskId: t.id);
      await repo.insertReminder(taskId: t.id, scheduleId: scheduleId, kind: kind, fireAt: at, notificationId: id);
    }

    final due = t.dueAt;
    if (due != null) {
      await add('deadline', due.subtract(lead), 'Due ${fmtTime(due)}: ${t.title}',
          'Deadline in ${lead.inMinutes} minutes${t.estimatedMinutes != null ? ' · ${fmtMinutes(t.estimatedMinutes!)} of work' : ''}.');
      await add('overdue', due.add(const Duration(minutes: 1)), 'Overdue: ${t.title}',
          'This task passed its deadline. Open Kairo to reschedule or complete it.');
    }
    final blocks = await repo.blocksForTask(t.id);
    for (final b in blocks.where((b) => b.start.isAfter(now)).take(maxStartReminders)) {
      final at = b.start.subtract(const Duration(minutes: 5));
      await add('start', at, 'Starting soon: ${t.title}', '${fmtTimeRange(b.start, b.end)} · ${fmtMinutes(b.minutes)} focus block.',
          scheduleId: b.id);
    }
  }

  Future<void> syncTasks(Iterable<String> ids) async {
    for (final id in ids) {
      await syncTask(id);
    }
  }

  /// Full resync (app start). Cheap: only open tasks with future times.
  Future<void> syncAll() async {
    final open = await repo.listTasks(open: true);
    for (final t in open) {
      await syncTask(t.id);
    }
  }

  /// One daily summary notification at the user's chosen hour. Its text is
  /// refreshed whenever data changes, so it is accurate when it fires.
  Future<void> scheduleDailySummary(AnalyticsService analytics) async {
    final prefs = await repo.preferences();
    final hour = int.tryParse(prefs['daily_summary_hour'] ?? '') ?? -1;
    await native.cancelNotification(dailySummaryId);
    if (hour < 0) return;
    final now = DateTime.now();
    var at = DateTime(now.year, now.month, now.day, hour);
    if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
    final s = await analytics.summary('today', now: at);
    final tomorrow = (await repo.listTasks(open: true))
        .where((t) => t.dueAt != null && sameDay(t.dueAt!, at.add(const Duration(days: 1))))
        .length;
    final body = sameDay(at, now)
        ? '${s.completed} done today · ${s.pending} open${s.overdue > 0 ? ' · ${s.overdue} overdue' : ''}. $tomorrow due tomorrow.'
        : '${s.pending} open tasks${s.overdue > 0 ? ', ${s.overdue} overdue' : ''}. Tap to review your day.';
    await native.scheduleNotification(id: dailySummaryId, at: at, title: 'Your daily summary', body: body);
  }
}

