import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';
import 'task_detail_screen.dart';
import 'task_editor_sheet.dart';

enum _Filter { open, today, overdue, upcoming, someday, done }

/// Task Manager: search, filters, sorting, swipe actions.
class TaskListScreen extends StatefulWidget {
  const TaskListScreen({super.key});

  @override
  State<TaskListScreen> createState() => _TaskListScreenState();
}

class _TaskListScreenState extends State<TaskListScreen> {
  _Filter _filter = _Filter.open;
  String _query = '';
  bool _byPriority = false;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<Task> _apply(AppState s) {
    final now = DateTime.now();
    var list = switch (_filter) {
      _Filter.done => s.doneTasks,
      _ => s.openTasks,
    };
    list = list.where((t) {
      switch (_filter) {
        case _Filter.today:
          return t.dueAt != null && sameDay(t.dueAt!, now);
        case _Filter.overdue:
          return t.isOverdue(now);
        case _Filter.upcoming:
          return t.dueAt != null && t.dueAt!.isAfter(dayEnd(now));
        case _Filter.someday:
          return t.dueAt == null;
        default:
          return true;
      }
    }).toList();
    if (_query.isNotEmpty) {
      final q = _query.toLowerCase();
      list = list.where((t) => t.title.toLowerCase().contains(q) || t.description.toLowerCase().contains(q)).toList();
    }
    if (_byPriority && _filter != _Filter.done) {
      list = [...list]..sort((a, b) => b.priority != a.priority ? b.priority.compareTo(a.priority) : (a.dueAt ?? DateTime(9999)).compareTo(b.dueAt ?? DateTime(9999)));
    }
    return list;
  }

  Future<bool> _confirmDelete(Task t) async {
    return await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Delete task?'),
            content: Text('"${t.title}" and its subtasks, schedule and reminders will be removed. This cannot be undone.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(style: FilledButton.styleFrom(backgroundColor: KColors.rose), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
            ],
          ),
        ) ??
        false;
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final list = _apply(s);
    final counts = {
      _Filter.open: s.openTasks.length,
      _Filter.overdue: s.overdue.length,
      _Filter.done: s.doneTasks.length,
    };
    const labels = {
      _Filter.open: 'All open',
      _Filter.today: 'Today',
      _Filter.overdue: 'Overdue',
      _Filter.upcoming: 'Upcoming',
      _Filter.someday: 'No date',
      _Filter.done: 'Completed',
    };

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tasks'),
        actions: [
          IconButton(
            tooltip: _byPriority ? 'Sort by deadline' : 'Sort by priority',
            icon: Icon(_byPriority ? Icons.flag_rounded : Icons.sort_rounded),
            onPressed: () => setState(() => _byPriority = !_byPriority),
          ),
        ],
      ),
      body: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(KSpace.lg, 0, KSpace.lg, KSpace.sm),
          child: TextField(
            controller: _search,
            onChanged: (v) => setState(() => _query = v.trim()),
            decoration: InputDecoration(
              hintText: 'Search tasks',
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(icon: const Icon(Icons.close_rounded), onPressed: () => setState(() {
                        _search.clear();
                        _query = '';
                      })),
            ),
          ),
        ),
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: KSpace.lg),
            children: [
              for (final f in _Filter.values)
                Padding(
                  padding: const EdgeInsets.only(right: KSpace.sm),
                  child: ChoiceChip(
                    label: Text(counts[f] != null && counts[f]! > 0 ? '${labels[f]} · ${counts[f]}' : labels[f]!),
                    selected: _filter == f,
                    onSelected: (_) => setState(() => _filter = f),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: list.isEmpty
              ? Center(
                  child: SingleChildScrollView(
                    child: EmptyState(
                      art: _filter == _Filter.done ? ArtKind.done : ArtKind.tasks,
                      title: _query.isNotEmpty ? 'No matches' : (_filter == _Filter.done ? 'Nothing completed yet' : 'No tasks here'),
                      message: _query.isNotEmpty ? 'Try another search.' : 'Tasks you add, type or say to the assistant show up here.',
                      action: _filter == _Filter.done ? null : 'New task',
                      onAction: () => showTaskEditor(context),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.sm, KSpace.lg, 96),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: KSpace.sm),
                  itemBuilder: (_, i) {
                    final task = list[i];
                    return Dismissible(
                      key: ValueKey(task.id),
                      background: _swipeBg(context, Icons.check_rounded, task.isDone ? 'Reopen' : 'Done', KColors.moss, Alignment.centerLeft),
                      secondaryBackground: _swipeBg(context, Icons.delete_outline_rounded, 'Delete', KColors.rose, Alignment.centerRight),
                      confirmDismiss: (dir) async {
                        if (dir == DismissDirection.startToEnd) {
                          await s.toggleDone(task);
                          return false;
                        }
                        return _confirmDelete(task);
                      },
                      onDismissed: (_) {
                        s.deleteTask(task.id);
                        toast(context, 'Task deleted');
                      },
                      child: TaskTile(
                        task: task,
                        onToggle: () => s.toggleDone(task),
                        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(taskId: task.id))),
                      ),
                    );
                  },
                ),
        ),
        if (list.isNotEmpty) Text('${list.length} task${list.length == 1 ? '' : 's'}', style: t.labelSmall),
      ]),
      floatingActionButton: FloatingActionButton.extended(
        heroTag: null,
        onPressed: () => showTaskEditor(context),
        icon: const Icon(Icons.add_rounded),
        label: const Text('New task'),
      ),
    );
  }

  Widget _swipeBg(BuildContext context, IconData icon, String label, Color c, Alignment a) => Container(
        alignment: a,
        padding: const EdgeInsets.symmetric(horizontal: KSpace.xl),
        decoration: BoxDecoration(color: c.withValues(alpha: .15), borderRadius: BorderRadius.circular(KRadius.md)),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, color: c),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: c, fontWeight: FontWeight.w600)),
        ]),
      );
}
