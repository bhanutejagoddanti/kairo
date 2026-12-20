import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/analytics/analytics_service.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';

class AnalyticsScreen extends StatefulWidget {
  const AnalyticsScreen({super.key});

  @override
  State<AnalyticsScreen> createState() => _AnalyticsScreenState();
}

class _AnalyticsScreenState extends State<AnalyticsScreen> {
  String _period = 'week';

  Future<(ProductivitySummary, ProductivitySummary, List<({String title, int est, int act})>, List<ActivityEntry>)> _load(AppState s) async {
    final sum = await s.analytics.summary(_period);
    final today = await s.analytics.summary('today');
    final since = dayStart(DateTime.now()).subtract(Duration(days: _period == 'month' ? 29 : 6));
    final eva = await s.repo.estimateVsActual(since);
    final act = await s.repo.recentActivity(limit: 12);
    return (sum, today, eva, act);
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Insights')),
      body: FutureBuilder(
        key: ValueKey('${s.revision}-$_period'),
        future: _load(s),
        builder: (context, snap) {
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final (sum, today, eva, activity) = snap.data!;
          final days = _period == 'month' ? sum.days : sum.days.sublist(math.max(0, sum.days.length - 7));
          final hasAny = s.doneTasks.isNotEmpty || s.openTasks.isNotEmpty;
          return ListView(padding: const EdgeInsets.fromLTRB(KSpace.lg, 0, KSpace.lg, 96), children: [
            SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [ButtonSegment(value: 'week', label: Text('7 days')), ButtonSegment(value: 'month', label: Text('30 days'))],
              selected: {_period},
              onSelectionChanged: (v) => setState(() => _period = v.first),
            ),
            const SizedBox(height: KSpace.lg),
            if (!hasAny)
              const EmptyState(art: ArtKind.insights, title: 'No data yet', message: 'Complete a few tasks and your trends will appear here.')
            else ...[
              Row(children: [
                Expanded(
                  child: KCard(
                    child: Row(children: [
                      ProgressRing(value: today.completionRate ?? (today.completed > 0 ? 1 : 0), size: 58, stroke: 6, color: KColors.moss),
                      const SizedBox(width: KSpace.md),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('Today', style: t.labelMedium),
                          Text('${today.completedOfDue}/${today.dueInPeriod} due', style: t.titleSmall),
                          Text('${today.completed} completed', style: t.bodySmall),
                        ]),
                      ),
                    ]),
                  ),
                ),
                const SizedBox(width: KSpace.md),
                Expanded(
                  child: KCard(
                    child: Row(children: [
                      ProgressRing(value: sum.completionRate ?? 0, size: 58, stroke: 6),
                      const SizedBox(width: KSpace.md),
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text(_period == 'week' ? 'This week' : '30 days', style: t.labelMedium),
                          Text('${sum.completedOfDue}/${sum.dueInPeriod} due', style: t.titleSmall),
                          Text('on-time rate', style: t.bodySmall),
                        ]),
                      ),
                    ]),
                  ),
                ),
              ]),
              const SizedBox(height: KSpace.md),
              Row(children: [
                _Stat(label: 'Completed', value: '${sum.completed}', icon: Icons.task_alt_rounded, color: KColors.moss),
                const SizedBox(width: KSpace.sm),
                _Stat(label: 'Pending', value: '${sum.pending}', icon: Icons.pending_actions_rounded, color: cs.primary),
                const SizedBox(width: KSpace.sm),
                _Stat(label: 'Overdue', value: '${sum.overdue}', icon: Icons.error_outline_rounded, color: KColors.rose),
                const SizedBox(width: KSpace.sm),
                _Stat(label: 'Streak', value: '${sum.streak}d', icon: Icons.local_fire_department_rounded, color: KColors.ember),
              ]),
              const SectionHeader('Completed per day', padding: EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm)),
              KCard(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  BarChart(
                    values: [for (final d in days) d.completed.toDouble()],
                    secondary: [for (final d in days) d.due.toDouble()],
                    labels: [
                      for (var i = 0; i < days.length; i++)
                        _period == 'month' ? (i % 5 == 0 ? '${days[i].day}' : '') : weekdayShort(days[i].day.weekday).substring(0, 2)
                    ],
                  ),
                  const SizedBox(height: KSpace.sm),
                  Row(children: [
                    _legend(cs.primary, 'Completed'),
                    const SizedBox(width: KSpace.lg),
                    _legend(cs.primary.withValues(alpha: .2), 'Due'),
                  ]),
                ]),
              ),
              const SectionHeader('Estimated vs actual', padding: EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm)),
              KCard(
                child: eva.isEmpty
                    ? Text('Use the timer on a task (or log time when completing) to compare estimates with reality.', style: t.bodySmall)
                    : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (sum.estimateRatio != null)
                          Padding(
                            padding: const EdgeInsets.only(bottom: KSpace.md),
                            child: Text(
                              sum.estimateRatio! > 1.15
                                  ? 'Tasks take ${((sum.estimateRatio! - 1) * 100).round()}% longer than estimated. Consider padding your estimates.'
                                  : sum.estimateRatio! < .85
                                      ? 'You finish ${((1 - sum.estimateRatio!) * 100).round()}% faster than estimated.'
                                      : 'Your estimates are accurate. Nice calibration!',
                              style: t.bodyMedium,
                            ),
                          ),
                        for (final e in eva.take(6)) _EstimateRow(title: e.title, est: e.est, act: e.act),
                      ]),
              ),
              const SectionHeader('Recent activity', padding: EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm)),
              KCard(
                padding: const EdgeInsets.symmetric(vertical: KSpace.sm),
                child: Column(children: [
                  if (activity.isEmpty) Padding(padding: const EdgeInsets.all(KSpace.lg), child: Text('No activity yet.', style: t.bodySmall)),
                  for (final a in activity)
                    ListTile(
                      dense: true,
                      leading: Icon(_activityIcon(a.action), size: 20, color: cs.onSurfaceVariant),
                      title: Text(_activityText(a, s)),
                      trailing: Text(fmtRelativeDay(a.at) == 'Today' ? fmtTime(a.at) : fmtRelativeDay(a.at), style: t.bodySmall),
                    ),
                ]),
              ),
            ],
          ]);
        },
      ),
    );
  }

  Widget _legend(Color c, String l) => Row(children: [
        Container(width: 10, height: 10, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 6),
        Text(l, style: Theme.of(context).textTheme.bodySmall),
      ]);

  IconData _activityIcon(String a) => switch (a) {
        'created' => Icons.add_circle_outline_rounded,
        'completed' => Icons.check_circle_outline_rounded,
        'deleted' => Icons.delete_outline_rounded,
        'scheduled' || 'manual_schedule' => Icons.event_available_rounded,
        'missed' => Icons.event_busy_rounded,
        'started' => Icons.play_circle_outline_rounded,
        _ => Icons.history_rounded,
      };

  String _activityText(ActivityEntry a, AppState s) {
    final title = a.taskId == null ? null : s.taskById(a.taskId!)?.title;
    final q = title == null ? '' : ' "$title"';
    return switch (a.action) {
      'created' => 'Created$q',
      'completed' => 'Completed$q',
      'deleted' => 'Deleted a task',
      'reopened' => 'Reopened$q',
      'scheduled' => 'Schedule updated',
      'manual_schedule' => 'Manually scheduled$q',
      'missed' => 'Missed block(s) detected',
      'started' => 'Started timer$q',
      'subtasks_added' => 'Added steps to$q',
      _ => a.action.replaceAll('_', ' '),
    };
  }
}

class _Stat extends StatelessWidget {
  const _Stat({required this.label, required this.value, required this.icon, required this.color});
  final String label, value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Expanded(
      child: KCard(
        padding: const EdgeInsets.symmetric(horizontal: KSpace.sm, vertical: KSpace.md),
        child: Column(children: [
          Icon(icon, color: color, size: 20),
          const SizedBox(height: 4),
          Text(value, style: t.titleMedium),
          Text(label, style: t.labelSmall?.copyWith(letterSpacing: 0), maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
    );
  }
}

class _EstimateRow extends StatelessWidget {
  const _EstimateRow({required this.title, required this.est, required this.act});
  final String title;
  final int est, act;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final maxV = math.max(est, act).toDouble();
    final over = act > est;
    return Padding(
      padding: const EdgeInsets.only(bottom: KSpace.md),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(title, style: t.bodyMedium, maxLines: 1, overflow: TextOverflow.ellipsis)),
          Text('${fmtMinutes(est)} → ${fmtMinutes(act)}', style: t.labelMedium?.copyWith(color: over ? KColors.rose : KColors.moss)),
        ]),
        const SizedBox(height: 4),
        LayoutBuilder(builder: (_, c) {
          return Stack(children: [
            Container(height: 6, width: c.maxWidth * est / maxV, decoration: BoxDecoration(color: cs.primary.withValues(alpha: .25), borderRadius: BorderRadius.circular(3))),
            Container(height: 6, width: c.maxWidth * act / maxV, decoration: BoxDecoration(color: (over ? KColors.rose : KColors.moss).withValues(alpha: .8), borderRadius: BorderRadius.circular(3))),
          ]);
        }),
      ]),
    );
  }
}
