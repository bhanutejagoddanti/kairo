import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';
import '../calendar/proposal_sheet.dart';
import 'task_editor_sheet.dart';

class TaskDetailScreen extends StatefulWidget {
  const TaskDetailScreen({super.key, required this.taskId});
  final String taskId;

  @override
  State<TaskDetailScreen> createState() => _TaskDetailScreenState();
}

class _TaskDetailScreenState extends State<TaskDetailScreen> {
  final _sub = TextEditingController();
  bool _aiBusy = false;
  bool _showHistory = false;

  @override
  void dispose() {
    _sub.dispose();
    super.dispose();
  }

  Future<void> _breakdown(AppState s, Task t) async {
    setState(() => _aiBusy = true);
    final msg = await s.breakdown(t);
    if (!mounted) return;
    setState(() => _aiBusy = false);
    toast(context, msg);
  }

  Future<void> _addDependency(AppState s, Task t) async {
    final candidates = s.openTasks.where((x) => x.id != t.id && !t.dependsOn.contains(x.id)).toList();
    if (candidates.isEmpty) {
      toast(context, 'No other open tasks to depend on.');
      return;
    }
    final pick = await showModalBottomSheet<Task>(
      context: context,
      builder: (ctx) => ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: KSpace.xl), children: [
        Padding(padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, KSpace.sm), child: Text('Must finish first', style: Theme.of(ctx).textTheme.titleMedium)),
        for (final c in candidates)
          ListTile(
            leading: PriorityChip(c.priority, compact: true),
            title: Text(c.title),
            subtitle: c.dueAt == null ? null : Text(fmtDue(c.dueAt!)),
            onTap: () => Navigator.pop(ctx, c),
          ),
      ]),
    );
    if (pick == null) return;
    final ok = await s.addDependency(t.id, pick.id);
    if (!ok && mounted) toast(context, 'That would create a circular dependency.');
  }

  Future<void> _placeManually(AppState s, Task t, {ScheduleBlock? replace}) async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: replace?.start ?? now, firstDate: dayStart(now), lastDate: now.add(const Duration(days: 365)));
    if (d == null || !mounted) return;
    final tm = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(replace?.start ?? now.add(const Duration(hours: 1))));
    if (tm == null) return;
    final start = DateTime(d.year, d.month, d.day, tm.hour, tm.minute);
    final mins = replace?.minutes ?? t.estimatedMinutes ?? 30;
    await s.placeBlock(t.id, start, mins, replaceId: replace?.id);
    if (mounted) toast(context, 'Placed and locked at ${fmtTime(start)}. Auto-planning won\'t move it.');
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final task = s.taskById(widget.taskId);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    if (task == null) {
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('This task no longer exists.')));
    }
    final now = DateTime.now();
    final overdue = task.isOverdue(now);
    final deps = [for (final id in task.dependsOn) s.taskById(id)].whereType<Task>().toList();
    final progress = task.subtasks.isEmpty ? (task.isDone ? 1.0 : 0.0) : task.subtasksDone / task.subtasks.length;
    final runningFor = task.startedAt == null ? 0 : now.difference(task.startedAt!).inMinutes;

    return Scaffold(
      appBar: AppBar(
        actions: [
          IconButton(tooltip: 'Edit', icon: const Icon(Icons.edit_outlined), onPressed: () => showTaskEditor(context, task: task)),
          IconButton(
            tooltip: 'Delete',
            icon: const Icon(Icons.delete_outline_rounded),
            onPressed: () async {
              final ok = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('Delete task?'),
                  content: const Text('Subtasks, schedule blocks and reminders are removed too. This cannot be undone.'),
                  actions: [
                    TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                    FilledButton(style: FilledButton.styleFrom(backgroundColor: KColors.rose), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
                  ],
                ),
              );
              if (ok == true) {
                await s.deleteTask(task.id);
                if (context.mounted) Navigator.pop(context);
              }
            },
          ),
        ],
      ),
      body: ListView(padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, 120), children: [
        Row(children: [
          PriorityChip(task.priority),
          const SizedBox(width: KSpace.sm),
          if (task.category != null) Chip(label: Text(task.category!), visualDensity: VisualDensity.compact),
          if (task.source != 'manual') ...[
            const SizedBox(width: KSpace.sm),
            const SparkIcon(size: 14),
            const SizedBox(width: 4),
            Text(task.source == 'voice' ? 'From voice' : (task.source == 'quick' ? 'Quick add' : 'Created by AI'), style: t.labelMedium),
          ],
        ]),
        const SizedBox(height: KSpace.md),
        Text(task.title,
            style: t.headlineSmall?.copyWith(decoration: task.isDone ? TextDecoration.lineThrough : null, color: task.isDone ? cs.onSurfaceVariant : null)),
        if (task.description.isNotEmpty) ...[
          const SizedBox(height: KSpace.sm),
          Text(task.description, style: t.bodyLarge?.copyWith(color: cs.onSurfaceVariant)),
        ],
        const SizedBox(height: KSpace.lg),

        // Facts grid
        KCard(
          child: Column(children: [
            _fact(context, Icons.event_rounded, 'Deadline', task.dueAt == null ? 'None' : fmtDue(task.dueAt!), color: overdue ? KColors.rose : null),
            const Divider(height: KSpace.xl),
            _fact(context, Icons.timelapse_rounded, 'Estimate', task.estimatedMinutes == null ? 'Not set' : fmtMinutes(task.estimatedMinutes!)),
            const Divider(height: KSpace.xl),
            Row(children: [
              Expanded(
                child: _fact(context, Icons.av_timer_rounded, 'Time spent',
                    '${fmtMinutes(task.actualMinutes + runningFor)}${task.startedAt != null ? ' · running' : ''}'),
              ),
              if (!task.isDone)
                FilledButton.tonalIcon(
                  onPressed: () => s.toggleTimer(task),
                  icon: Icon(task.startedAt == null ? Icons.play_arrow_rounded : Icons.stop_rounded, size: 18),
                  label: Text(task.startedAt == null ? 'Start' : 'Stop'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 36)),
                ),
            ]),
          ]),
        ),

        // Subtasks
        SectionHeader('Steps${task.subtasks.isEmpty ? '' : ' · ${task.subtasksDone}/${task.subtasks.length}'}',
            padding: const EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm),
            action: _aiBusy ? null : 'Break down with AI',
            onAction: () => _breakdown(s, task)),
        if (_aiBusy) const Padding(padding: EdgeInsets.only(bottom: KSpace.sm), child: LinearProgressIndicator()),
        if (task.subtasks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: KSpace.sm),
            child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(value: progress, minHeight: 6, backgroundColor: cs.outlineVariant)),
          ),
        for (final st in task.subtasks)
          Dismissible(
            key: ValueKey(st.id),
            direction: DismissDirection.endToStart,
            background: Container(alignment: Alignment.centerRight, padding: const EdgeInsets.only(right: KSpace.lg), child: const Icon(Icons.delete_outline_rounded, color: KColors.rose)),
            onDismissed: (_) => s.deleteSubtask(st),
            child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: st.done,
              onChanged: (_) => s.toggleSubtask(st),
              title: Text(st.title, style: TextStyle(decoration: st.done ? TextDecoration.lineThrough : null, color: st.done ? cs.onSurfaceVariant : null)),
            ),
          ),
        TextField(
          controller: _sub,
          textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(hintText: 'Add a step', prefixIcon: Icon(Icons.add_rounded)),
          onSubmitted: (v) {
            if (v.trim().isEmpty) return;
            s.addSubtask(task.id, v.trim());
            _sub.clear();
          },
        ),

        // Dependencies
        SectionHeader('Depends on', padding: const EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm), action: 'Add', onAction: () => _addDependency(s, task)),
        if (deps.isEmpty) Text('No prerequisites. Add one to make sure tasks are scheduled in order.', style: t.bodySmall),
        for (final d in deps)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(d.isDone ? Icons.check_circle_rounded : Icons.radio_button_unchecked_rounded, color: d.isDone ? KColors.moss : cs.onSurfaceVariant),
            title: Text(d.title),
            subtitle: Text(d.isDone ? 'Done' : 'Must finish first'),
            trailing: IconButton(icon: const Icon(Icons.link_off_rounded), tooltip: 'Remove dependency', onPressed: () => s.removeDependency(task.id, d.id)),
          ),

        // Schedule
        SectionHeader('Schedule', padding: const EdgeInsets.only(top: KSpace.xl, bottom: KSpace.sm), action: _showHistory ? 'Hide history' : 'History', onAction: () => setState(() => _showHistory = !_showHistory)),
        FutureBuilder<List<ScheduleBlock>>(
          key: ValueKey('${s.revision}-$_showHistory'),
          future: s.repo.blocksForTask(task.id, history: _showHistory),
          builder: (context, snap) {
            final blocks = snap.data ?? const <ScheduleBlock>[];
            if (blocks.isEmpty) {
              return Text(
                task.estimatedMinutes == null ? 'Add an estimate to let Kairo find time for this task.' : 'Not scheduled yet.',
                style: t.bodySmall,
              );
            }
            return Column(children: [
              for (final b in blocks)
                Container(
                  margin: const EdgeInsets.only(bottom: KSpace.sm),
                  padding: const EdgeInsets.symmetric(horizontal: KSpace.md, vertical: KSpace.sm),
                  decoration: BoxDecoration(
                    color: b.status == BlockStatus.active ? cs.primaryContainer : cs.surfaceContainer,
                    borderRadius: BorderRadius.circular(KRadius.sm),
                  ),
                  child: Row(children: [
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${fmtRelativeDay(b.start)} · ${fmtTimeRange(b.start, b.end)}',
                            style: t.titleSmall?.copyWith(color: b.status == BlockStatus.active ? cs.onPrimaryContainer : cs.onSurfaceVariant)),
                        Text(
                          [
                            if (b.status != BlockStatus.active) b.status.db,
                            if (b.reason != null) 'via ${b.reason!.replaceAll('_', ' ')}',
                            if (b.locked) 'locked',
                          ].join(' · '),
                          style: t.bodySmall,
                        ),
                      ]),
                    ),
                    if (b.status == BlockStatus.active) ...[
                      IconButton(
                        tooltip: b.locked ? 'Unlock' : 'Lock in place',
                        icon: Icon(b.locked ? Icons.lock_rounded : Icons.lock_open_rounded, size: 20),
                        onPressed: () => s.setBlockLocked(b, !b.locked),
                      ),
                      IconButton(tooltip: 'Move', icon: const Icon(Icons.edit_calendar_rounded, size: 20), onPressed: () => _placeManually(s, task, replace: b)),
                      IconButton(tooltip: 'Remove', icon: const Icon(Icons.close_rounded, size: 20), onPressed: () => s.removeBlock(b)),
                    ],
                  ]),
                ),
            ]);
          },
        ),
        if (!task.isDone)
          Padding(
            padding: const EdgeInsets.only(top: KSpace.sm),
            child: Wrap(spacing: KSpace.sm, children: [
              OutlinedButton.icon(
                icon: const SparkIcon(size: 14),
                label: const Text('Find a slot'),
                onPressed: () async {
                  final p = await s.proposePlan(taskIds: [task.id]);
                  if (context.mounted) await showProposalSheet(context, p, title: 'Schedule "${task.title}"');
                },
              ),
              OutlinedButton.icon(icon: const Icon(Icons.push_pin_outlined, size: 18), label: const Text('Pick a time'), onPressed: () => _placeManually(s, task)),
            ]),
          ),
      ]),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(KSpace.xl, KSpace.sm, KSpace.xl, KSpace.lg),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: task.isDone ? cs.surfaceContainer : KColors.moss, foregroundColor: task.isDone ? cs.onSurface : Colors.white),
            onPressed: () async {
              await s.toggleDone(task);
              if (context.mounted && !task.isDone) toast(context, 'Nice work! "${task.title}" completed.');
            },
            icon: Icon(task.isDone ? Icons.undo_rounded : Icons.check_rounded),
            label: Text(task.isDone ? 'Mark as not done' : 'Complete task'),
          ),
        ),
      ),
    );
  }

  Widget _fact(BuildContext context, IconData i, String label, String value, {Color? color}) {
    final t = Theme.of(context).textTheme;
    return Row(children: [
      Icon(i, size: 20, color: color ?? Theme.of(context).colorScheme.onSurfaceVariant),
      const SizedBox(width: KSpace.md),
      Text(label, style: t.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
      const Spacer(),
      Flexible(child: Text(value, textAlign: TextAlign.end, style: t.titleSmall?.copyWith(color: color))),
    ]);
  }
}
