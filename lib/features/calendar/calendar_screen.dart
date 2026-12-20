import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';
import '../tasks/task_detail_screen.dart';
import 'proposal_sheet.dart';

/// Smart Calendar: week strip + day timeline with working hours shading,
/// scheduled blocks (locked / missed / done), and planning actions.
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  DateTime _day = dayStart(DateTime.now());
  late DateTime _weekOf = weekStart(DateTime.now());
  final _timeline = ScrollController(initialScrollOffset: 7 * _hourH);

  static const _hourH = 64.0;

  @override
  void dispose() {
    _timeline.dispose();
    super.dispose();
  }

  Future<(List<ScheduleBlock>, List<AvailabilityWindow>, Set<int>)> _load(AppState s) async {
    final blocks = await s.repo.calendarBlocks(_day, dayEnd(_day));
    final avail = await s.repo.availability();
    final week = await s.repo.calendarBlocks(_weekOf, _weekOf.add(const Duration(days: 7)));
    final busyDays = {for (final b in week) if (b.status != BlockStatus.missed) b.start.day};
    return (blocks, avail, busyDays);
  }

  void _blockActions(AppState s, ScheduleBlock b, Task? task) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            title: Text(task?.title ?? 'Task', style: Theme.of(ctx).textTheme.titleMedium),
            subtitle: Text('${fmtRelativeDay(b.start)} · ${fmtTimeRange(b.start, b.end)}${b.locked ? ' · locked' : ''}'),
          ),
          if (task != null)
            ListTile(
              leading: const Icon(Icons.open_in_new_rounded),
              title: const Text('Open task'),
              onTap: () {
                Navigator.pop(ctx);
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(taskId: task.id)));
              },
            ),
          if (b.status == BlockStatus.active) ...[
            ListTile(
              leading: Icon(b.locked ? Icons.lock_open_rounded : Icons.lock_rounded),
              title: Text(b.locked ? 'Unlock (allow auto-planning to move it)' : 'Lock in place'),
              onTap: () {
                Navigator.pop(ctx);
                s.setBlockLocked(b, !b.locked);
              },
            ),
            if (task != null && !task.isDone)
              ListTile(
                leading: const Icon(Icons.check_rounded),
                title: const Text('Mark task done'),
                onTap: () {
                  Navigator.pop(ctx);
                  s.toggleDone(task);
                },
              ),
            ListTile(
              leading: const Icon(Icons.event_busy_rounded),
              title: const Text('Remove from schedule'),
              onTap: () {
                Navigator.pop(ctx);
                s.removeBlock(b);
              },
            ),
          ],
          const SizedBox(height: KSpace.sm),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final today = dayStart(DateTime.now());

    return Scaffold(
      appBar: AppBar(
        title: Text(fmtMonthYear(_day)),
        actions: [
          IconButton(
            tooltip: 'Pick date',
            icon: const Icon(Icons.calendar_today_rounded),
            onPressed: () async {
              final d = await showDatePicker(context: context, initialDate: _day, firstDate: today.subtract(const Duration(days: 365)), lastDate: today.add(const Duration(days: 365)));
              if (d != null) {
                setState(() {
                  _day = dayStart(d);
                  _weekOf = weekStart(d);
                });
              }
            },
          ),
          TextButton(
            onPressed: () => setState(() {
              _day = today;
              _weekOf = weekStart(today);
            }),
            child: const Text('Today'),
          ),
        ],
      ),
      body: FutureBuilder<(List<ScheduleBlock>, List<AvailabilityWindow>, Set<int>)>(
        key: ValueKey('${s.revision}-$_day-$_weekOf'),
        future: _load(s),
        builder: (context, snap) {
          final (blocks, avail, busyDays) = snap.data ?? (const <ScheduleBlock>[], const <AvailabilityWindow>[], const <int>{});
          final dayAvail = avail.where((w) => w.weekday == _day.weekday).toList();
          final focus = blocks.where((b) => b.status != BlockStatus.missed).fold<int>(0, (a, b) => a + b.minutes);
          final free = dayAvail.fold<int>(0, (a, w) => a + w.endMinute - w.startMinute);
          return Column(children: [
            // Week strip
            SizedBox(
              height: 78,
              child: Row(children: [
                IconButton(
                  icon: const Icon(Icons.chevron_left_rounded),
                  onPressed: () => setState(() {
                    _weekOf = _weekOf.subtract(const Duration(days: 7));
                    _day = _weekOf;
                  }),
                ),
                Expanded(
                  child: Row(children: [
                    for (var i = 0; i < 7; i++)
                      Expanded(child: _DayCell(
                        day: _weekOf.add(Duration(days: i)),
                        selected: sameDay(_weekOf.add(Duration(days: i)), _day),
                        isToday: sameDay(_weekOf.add(Duration(days: i)), today),
                        hasBlocks: busyDays.contains(_weekOf.add(Duration(days: i)).day),
                        onTap: () => setState(() => _day = _weekOf.add(Duration(days: i))),
                      )),
                  ]),
                ),
                IconButton(
                  icon: const Icon(Icons.chevron_right_rounded),
                  onPressed: () => setState(() {
                    _weekOf = _weekOf.add(const Duration(days: 7));
                    _day = _weekOf;
                  }),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(KSpace.xl, KSpace.sm, KSpace.lg, KSpace.sm),
              child: Row(children: [
                Expanded(
                  child: Text(
                    '${fmtRelativeDay(_day)} · ${fmtMinutes(focus)} planned of ${fmtMinutes(free)} available',
                    style: t.bodySmall,
                  ),
                ),
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 36)),
                  icon: const SparkIcon(size: 14),
                  label: const Text('Auto-plan'),
                  onPressed: () async {
                    final p = await s.proposePlan();
                    if (context.mounted) await showProposalSheet(context, p, title: 'Re-plan open tasks');
                  },
                ),
              ]),
            ),
            const Divider(),
            Expanded(
              child: blocks.isEmpty && snap.connectionState == ConnectionState.done && dayAvail.isEmpty
                  ? const Center(
                      child: EmptyState(art: ArtKind.calendar, title: 'Day off', message: 'No working hours on this day. Change them in Settings → Working hours.'),
                    )
                  : SingleChildScrollView(
                      controller: _timeline,
                      child: SizedBox(
                        height: 24 * _hourH,
                        child: LayoutBuilder(builder: (context, c) {
                          const left = 56.0;
                          final width = c.maxWidth - left - KSpace.lg;
                          final now = DateTime.now();
                          return Stack(children: [
                            // working hours shading
                            for (final w in dayAvail)
                              Positioned(
                                left: left,
                                right: KSpace.lg,
                                top: w.startMinute / 60 * _hourH,
                                height: (w.endMinute - w.startMinute) / 60 * _hourH,
                                child: Container(decoration: BoxDecoration(color: cs.primary.withValues(alpha: .05), borderRadius: BorderRadius.circular(KRadius.sm))),
                              ),
                            // hour grid
                            for (var h = 0; h < 24; h++)
                              Positioned(
                                top: h * _hourH,
                                left: 0,
                                right: 0,
                                child: Row(children: [
                                  SizedBox(width: left, child: Padding(padding: const EdgeInsets.only(left: KSpace.lg), child: Text(h == 0 ? '' : fmtTime(DateTime(2000, 1, 1, h)), style: t.labelSmall?.copyWith(fontSize: 10)))),
                                  Expanded(child: Divider(color: cs.outlineVariant.withValues(alpha: .6))),
                                ]),
                              ),
                            // blocks
                            for (final b in blocks)
                              Positioned(
                                left: left + 4,
                                width: width - 4,
                                top: (b.start.hour * 60 + b.start.minute) / 60 * _hourH + 1,
                                height: (b.minutes / 60 * _hourH - 2).clamp(22.0, double.infinity),
                                child: _BlockView(block: b, task: s.taskById(b.taskId), onTap: () => _blockActions(s, b, s.taskById(b.taskId))),
                              ),
                            // now line
                            if (sameDay(now, _day))
                              Positioned(
                                top: (now.hour * 60 + now.minute) / 60 * _hourH,
                                left: left - 6,
                                right: KSpace.lg,
                                child: Row(children: [
                                  Container(width: 10, height: 10, decoration: const BoxDecoration(color: KColors.ember, shape: BoxShape.circle)),
                                  Expanded(child: Container(height: 2, color: KColors.ember)),
                                ]),
                              ),
                          ]);
                        }),
                      ),
                    ),
            ),
          ]);
        },
      ),
    );
  }
}

class _DayCell extends StatelessWidget {
  const _DayCell({required this.day, required this.selected, required this.isToday, required this.hasBlocks, required this.onTap});
  final DateTime day;
  final bool selected, isToday, hasBlocks;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final fg = selected ? cs.onPrimary : (isToday ? cs.primary : cs.onSurface);
    return InkWell(
      borderRadius: BorderRadius.circular(KRadius.md),
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
        decoration: BoxDecoration(color: selected ? cs.primary : null, borderRadius: BorderRadius.circular(KRadius.md)),
        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(weekdayShort(day.weekday).substring(0, 1), style: TextStyle(fontSize: 11, color: selected ? cs.onPrimary.withValues(alpha: .8) : cs.onSurfaceVariant)),
          const SizedBox(height: 2),
          Text('${day.day}', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: fg)),
          const SizedBox(height: 3),
          Container(width: 5, height: 5, decoration: BoxDecoration(shape: BoxShape.circle, color: hasBlocks ? (selected ? cs.onPrimary : KColors.ember) : Colors.transparent)),
        ]),
      ),
    );
  }
}

class _BlockView extends StatelessWidget {
  const _BlockView({required this.block, required this.task, required this.onTap});
  final ScheduleBlock block;
  final Task? task;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final missed = block.status == BlockStatus.missed;
    final done = block.status == BlockStatus.done || (task?.isDone ?? false);
    final c = missed ? KColors.rose : (done ? KColors.moss : KColors.priority(task?.priority ?? 1));
    final short = block.minutes < 40;
    return Material(
      color: c.withValues(alpha: missed || done ? .10 : .16),
      borderRadius: BorderRadius.circular(KRadius.sm),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KRadius.sm),
        child: Container(
          decoration: BoxDecoration(border: Border(left: BorderSide(color: c, width: 3))),
          padding: EdgeInsets.symmetric(horizontal: 8, vertical: short ? 2 : 6),
          child: Row(crossAxisAlignment: short ? CrossAxisAlignment.center : CrossAxisAlignment.start, children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(
                  task?.title ?? 'Task',
                  maxLines: short ? 1 : 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13, color: cs.onSurface, decoration: done ? TextDecoration.lineThrough : null),
                ),
                if (!short) Text('${fmtTimeRange(block.start, block.end)}${missed ? ' · missed' : ''}', style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
              ]),
            ),
            if (block.locked) Icon(Icons.lock_rounded, size: 14, color: cs.onSurfaceVariant),
          ]),
        ),
      ),
    );
  }
}
