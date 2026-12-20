import '../../shared/models/models.dart';
import '../database/task_repository.dart';
import '../utils/dates.dart';

class ProductivitySummary {
  final String period;
  final int completed;
  final int dueInPeriod;
  final int completedOfDue;
  final int pending;
  final int overdue;
  final double? completionRate; // completedOfDue / dueInPeriod
  final int estimatedMinutes;
  final int actualMinutes;
  final List<DayStat> days;
  final int streak; // consecutive days (ending today/yesterday) with >= 1 completion

  const ProductivitySummary({
    required this.period,
    required this.completed,
    required this.dueInPeriod,
    required this.completedOfDue,
    required this.pending,
    required this.overdue,
    required this.completionRate,
    required this.estimatedMinutes,
    required this.actualMinutes,
    required this.days,
    required this.streak,
  });

  /// actual / estimated (1.0 = perfect, >1 = underestimated).
  double? get estimateRatio => estimatedMinutes == 0 ? null : actualMinutes / estimatedMinutes;

  Map<String, Object?> toJson() => {
        'period': period,
        'completed': completed,
        'due_in_period': dueInPeriod,
        'completed_of_due': completedOfDue,
        'completion_rate_percent': completionRate == null ? null : (completionRate! * 100).round(),
        'pending': pending,
        'overdue': overdue,
        'estimated_minutes_done': estimatedMinutes,
        'actual_minutes_done': actualMinutes,
        'streak_days': streak,
        'per_day': [for (final d in days) {'date': isoLocal(d.day).substring(0, 10), 'completed': d.completed}],
      };
}

class AnalyticsService {
  AnalyticsService(this.repo);
  final TaskRepository repo;

  Future<ProductivitySummary> summary(String period, {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final days = switch (period) { 'today' => 1, 'month' => 30, _ => 7 };
    final start = dayStart(n).subtract(Duration(days: days - 1));
    final end = dayEnd(n);
    final all = await repo.listTasks(limit: 5000);

    var completed = 0, due = 0, doneOfDue = 0, est = 0, act = 0, pending = 0, overdue = 0;
    for (final t in all) {
      if (t.status == TaskStatus.cancelled) continue;
      final c = t.completedAt;
      if (t.isDone && c != null && !c.isBefore(start) && c.isBefore(end)) {
        completed++;
        if (t.estimatedMinutes != null && t.actualMinutes > 0) {
          est += t.estimatedMinutes!;
          act += t.actualMinutes;
        }
      }
      final d = t.dueAt;
      if (d != null && !d.isBefore(start) && d.isBefore(end)) {
        due++;
        if (t.isDone) doneOfDue++;
      }
      if (t.status.isOpen) {
        pending++;
        if (t.isOverdue(n)) overdue++;
      }
    }
    final stats = await repo.dailyStats(days < 7 ? 7 : days, now: n);
    final streakStats = await repo.dailyStats(60, now: n);
    var streak = 0;
    for (var i = streakStats.length - 1; i >= 0; i--) {
      if (streakStats[i].completed > 0) {
        streak++;
      } else if (i == streakStats.length - 1) {
        continue; // today not done yet doesn't break the streak
      } else {
        break;
      }
    }
    return ProductivitySummary(
      period: period,
      completed: completed,
      dueInPeriod: due,
      completedOfDue: doneOfDue,
      pending: pending,
      overdue: overdue,
      completionRate: due == 0 ? null : doneOfDue / due,
      estimatedMinutes: est,
      actualMinutes: act,
      days: stats,
      streak: streak,
    );
  }
}
