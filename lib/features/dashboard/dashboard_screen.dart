import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';
import '../calendar/proposal_sheet.dart';
import '../home/home_shell.dart';
import '../settings/settings_screen.dart';
import '../tasks/task_detail_screen.dart';
import '../tasks/task_editor_sheet.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final now = DateTime.now();

    final overdue = s.overdue;
    final dueToday = s.dueToday;
    final doneToday = s.completedToday;
    final todayTotal = doneToday + dueToday.length + overdue.length;
    final progress = todayTotal == 0 ? 0.0 : doneToday / todayTotal;

    final upcomingBlocks = s.todayBlocks.where((b) => b.status == BlockStatus.active && b.end.isAfter(now)).toList();
    final next = upcomingBlocks.isEmpty ? null : upcomingBlocks.first;
    final nextTask = next == null ? null : s.taskById(next.taskId);
    final unscheduled = s.openTasks.where((x) => x.estimatedMinutes != null).length;
    final upcoming = s.openTasks.where((x) => x.dueAt != null && x.dueAt!.isAfter(dayEnd(now))).take(4).toList();
    final noDate = s.openTasks.where((x) => x.dueAt == null).take(4).toList();

    void open(Task task) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(taskId: task.id)));
    ScheduleBlock? blockFor(Task x) {
      for (final b in s.todayBlocks) {
        if (b.taskId == x.id && b.status == BlockStatus.active) return b;
      }
      return null;
    }

    Widget tile(Task x) => Padding(
          padding: const EdgeInsets.fromLTRB(KSpace.lg, 0, KSpace.lg, KSpace.sm),
          child: TaskTile(task: x, scheduled: blockFor(x), onToggle: () => s.toggleDone(x), onTap: () => open(x)),
        );

    return Scaffold(
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: () => s.recoverMissed(),
          child: ListView(padding: const EdgeInsets.only(bottom: 96), children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpace.xl, KSpace.lg, KSpace.sm, 0),
              child: Row(children: [
                const KairoLogo(size: 34),
                const SizedBox(width: KSpace.md),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(greeting(now), style: t.titleLarge),
                    Text(fmtShortDate(now), style: t.bodySmall),
                  ]),
                ),
                IconButton(
                  tooltip: 'Settings',
                  icon: const Icon(Icons.tune_rounded),
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
                ),
              ]),
            ),

            // Today summary card
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.lg, KSpace.lg, 0),
              child: Container(
                padding: const EdgeInsets.all(KSpace.lg),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(KRadius.lg),
                  gradient: const LinearGradient(colors: [Color(0xFF5B5BD6), Color(0xFF3B37B5)], begin: Alignment.topLeft, end: Alignment.bottomRight),
                ),
                child: Row(children: [
                  ProgressRing(value: progress, size: 72, stroke: 8, color: Colors.white, label: '$doneToday/$todayTotal'),
                  const SizedBox(width: KSpace.lg),
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(
                        todayTotal == 0 ? 'A clear day' : (progress >= 1 ? 'All done for today' : '${todayTotal - doneToday} left today'),
                        style: t.titleMedium?.copyWith(color: Colors.white),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        overdue.isNotEmpty
                            ? '${overdue.length} overdue · ${s.openTasks.length} open in total'
                            : '${s.openTasks.length} open task${s.openTasks.length == 1 ? '' : 's'}',
                        style: t.bodySmall?.copyWith(color: Colors.white.withValues(alpha: .8)),
                      ),
                      const SizedBox(height: KSpace.md),
                      SizedBox(
                        height: 36,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(backgroundColor: Colors.white, foregroundColor: const Color(0xFF3B37B5), minimumSize: const Size(0, 36)),
                          onPressed: unscheduled == 0
                              ? () => toast(context, 'Add an estimate to tasks so they can be scheduled.')
                              : () async {
                                  final p = await s.proposePlan();
                                  if (context.mounted) await showProposalSheet(context, p, title: 'Plan my day');
                                },
                          icon: const SparkIcon(size: 14),
                          label: const Text('Plan my day'),
                        ),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),

            // Attention banners
            if (s.pendingProposal != null || s.attention.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.md, KSpace.lg, 0),
                child: KCard(
                  color: KColors.amber.withValues(alpha: .12),
                  child: Row(children: [
                    const Icon(Icons.notifications_active_outlined, color: KColors.amber),
                    const SizedBox(width: KSpace.md),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        if (s.pendingProposal != null)
                          Text(s.pendingProposal!.confirmationReason ?? 'A schedule change needs your review.', style: t.bodyMedium),
                        for (final a in s.attention) Text(a, style: t.bodySmall?.copyWith(color: cs.onSurface)),
                      ]),
                    ),
                    if (s.pendingProposal != null)
                      TextButton(onPressed: () => showProposalSheet(context, s.pendingProposal!, title: 'Review schedule'), child: const Text('Review'))
                    else
                      IconButton(onPressed: s.clearAttention, icon: const Icon(Icons.close_rounded, size: 18)),
                  ]),
                ),
              ),

            // Quick capture
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.md, KSpace.lg, 0),
              child: KCard(
                padding: const EdgeInsets.symmetric(horizontal: KSpace.lg, vertical: 14),
                onTap: () => HomeShell.goTo(context, 2),
                child: Row(children: [
                  const SparkIcon(size: 18),
                  const SizedBox(width: KSpace.md),
                  Expanded(child: Text('Tell Kairo what you need to do…', style: t.bodyMedium?.copyWith(color: cs.onSurfaceVariant))),
                  Icon(Icons.mic_none_rounded, color: cs.primary),
                ]),
              ),
            ),

            // Next up
            if (next != null && nextTask != null) ...[
              const SectionHeader('Next up'),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: KSpace.lg),
                child: KCard(
                  onTap: () => open(nextTask),
                  child: Row(children: [
                    Container(width: 4, height: 44, decoration: BoxDecoration(color: KColors.priority(nextTask.priority), borderRadius: BorderRadius.circular(2))),
                    const SizedBox(width: KSpace.md),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(nextTask.title, style: t.titleSmall, maxLines: 1, overflow: TextOverflow.ellipsis),
                        const SizedBox(height: 2),
                        Text('${fmtTimeRange(next.start, next.end)} · ${fmtMinutes(next.minutes)}', style: t.bodySmall),
                      ]),
                    ),
                    if (next.locked) Icon(Icons.lock_rounded, size: 16, color: cs.onSurfaceVariant),
                    IconButton(
                      tooltip: nextTask.startedAt == null ? 'Start timer' : 'Stop timer',
                      icon: Icon(nextTask.startedAt == null ? Icons.play_arrow_rounded : Icons.stop_rounded, color: cs.primary),
                      onPressed: () => s.toggleTimer(nextTask),
                    ),
                  ]),
                ),
              ),
            ],

            if (overdue.isNotEmpty) ...[
              SectionHeader('Overdue · ${overdue.length}', action: 'Reschedule', onAction: () async {
                final p = await s.proposePlan(taskIds: overdue.map((x) => x.id).toList());
                if (context.mounted) await showProposalSheet(context, p, title: 'Reschedule overdue');
              }),
              ...overdue.take(5).map(tile),
            ],
            if (dueToday.isNotEmpty) ...[
              SectionHeader('Due today · ${dueToday.length}'),
              ...dueToday.map(tile),
            ],
            if (upcoming.isNotEmpty) ...[
              SectionHeader('Coming up', action: 'All tasks', onAction: () => HomeShell.goTo(context, 1)),
              ...upcoming.map(tile),
            ],
            if (noDate.isNotEmpty && overdue.isEmpty && dueToday.isEmpty) ...[
              const SectionHeader('Anytime'),
              ...noDate.map(tile),
            ],
            if (s.openTasks.isEmpty)
              EmptyState(
                art: doneToday > 0 ? ArtKind.done : ArtKind.tasks,
                title: doneToday > 0 ? 'Everything is done' : 'Nothing planned yet',
                message: doneToday > 0
                    ? 'You completed $doneToday task${doneToday == 1 ? '' : 's'} today. Enjoy the free time.'
                    : 'Add a task or just tell the assistant what\'s on your mind.',
                action: 'Add a task',
                onAction: () => showTaskEditor(context),
              ),
          ]),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: null,
        tooltip: 'New task',
        onPressed: () => showTaskEditor(context),
        child: const Icon(Icons.add_rounded),
      ),
    );
  }
}
