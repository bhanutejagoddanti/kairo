import 'package:flutter/material.dart';

import '../../core/scheduler/schedule_service.dart';
import '../../core/scheduler/scheduler.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/common.dart';

/// Review sheet for a computed schedule. Major changes and conflicts are only
/// written after the user taps Apply.
Future<void> showProposalSheet(BuildContext context, ScheduleProposal p, {String title = 'Proposed schedule'}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => _ProposalSheet(p: p, title: title),
  );
}

class _ProposalSheet extends StatelessWidget {
  const _ProposalSheet({required this.p, required this.title});
  final ScheduleProposal p;
  final String title;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final byDay = <DateTime, List<Placement>>{};
    for (final pl in p.result.placements) {
      (byDay[dayStart(pl.start)] ??= []).add(pl);
    }
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: .7,
      maxChildSize: .92,
      builder: (ctx, scroll) => Column(children: [
        Expanded(
          child: ListView(controller: scroll, padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, KSpace.lg), children: [
            Text(title, style: t.titleLarge),
            const SizedBox(height: 4),
            Text(
              p.isEmpty
                  ? 'Nothing to place. Tasks need an estimate and free time within working hours.'
                  : '${p.result.placements.length} block(s) for ${p.taskIds.length} task(s). Locked blocks stay where they are.',
              style: t.bodySmall,
            ),
            if (p.result.issues.isNotEmpty) ...[
              const SizedBox(height: KSpace.lg),
              for (final i in p.result.issues)
                Container(
                  margin: const EdgeInsets.only(bottom: KSpace.sm),
                  padding: const EdgeInsets.all(KSpace.md),
                  decoration: BoxDecoration(
                    color: (i.important ? KColors.rose : KColors.amber).withValues(alpha: .1),
                    borderRadius: BorderRadius.circular(KRadius.sm),
                  ),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Icon(i.important ? Icons.warning_amber_rounded : Icons.info_outline_rounded,
                        size: 18, color: i.important ? KColors.rose : KColors.amber),
                    const SizedBox(width: KSpace.sm),
                    Expanded(child: Text('${p.titles[i.taskId] ?? 'Task'}: ${i.message}', style: t.bodySmall?.copyWith(color: cs.onSurface))),
                  ]),
                ),
            ],
            for (final e in byDay.entries) ...[
              SectionHeader(fmtRelativeDay(e.key), padding: const EdgeInsets.only(top: KSpace.lg, bottom: KSpace.sm)),
              for (final pl in e.value)
                Padding(
                  padding: const EdgeInsets.only(bottom: KSpace.sm),
                  child: Row(children: [
                    SizedBox(width: 92, child: Text(fmtTimeRange(pl.start, pl.end), style: t.labelMedium)),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: KSpace.md, vertical: 10),
                        decoration: BoxDecoration(color: cs.primaryContainer, borderRadius: BorderRadius.circular(KRadius.sm)),
                        child: Text(p.titles[pl.taskId] ?? 'Task', style: t.bodyMedium?.copyWith(color: cs.onPrimaryContainer, fontWeight: FontWeight.w600)),
                      ),
                    ),
                  ]),
                ),
            ],
          ]),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, KSpace.lg),
            child: Row(children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    final s = AppScope.read(context);
                    if (identical(s.pendingProposal, p)) s.dismissProposal();
                    Navigator.pop(context);
                  },
                  child: const Text('Not now'),
                ),
              ),
              const SizedBox(width: KSpace.md),
              Expanded(
                child: FilledButton(
                  onPressed: p.isEmpty
                      ? null
                      : () async {
                          await AppScope.read(context).applyProposal(p);
                          if (context.mounted) {
                            Navigator.pop(context);
                            toast(context, 'Schedule applied');
                          }
                        },
                  child: const Text('Apply'),
                ),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
