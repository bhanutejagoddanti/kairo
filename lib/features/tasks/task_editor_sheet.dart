import 'package:flutter/material.dart';

import '../../core/database/task_repository.dart';
import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/common.dart';

/// Create (task == null) or edit a task.
Future<void> showTaskEditor(BuildContext context, {Task? task}) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => TaskEditorSheet(task: task),
    );

class TaskEditorSheet extends StatefulWidget {
  const TaskEditorSheet({super.key, this.task});
  final Task? task;

  @override
  State<TaskEditorSheet> createState() => _TaskEditorSheetState();
}

class _TaskEditorSheetState extends State<TaskEditorSheet> {
  late final _title = TextEditingController(text: widget.task?.title ?? '');
  late final _desc = TextEditingController(text: widget.task?.description ?? '');
  final _subtask = TextEditingController();
  late int _priority = widget.task?.priority ?? 1;
  late DateTime? _due = widget.task?.dueAt;
  late int? _estimate = widget.task?.estimatedMinutes;
  final List<String> _subtasks = [];
  bool _saving = false;

  static const _estimates = [15, 30, 45, 60, 90, 120, 180];

  @override
  void dispose() {
    _title.dispose();
    _desc.dispose();
    _subtask.dispose();
    super.dispose();
  }

  Future<void> _pickDue() async {
    final now = DateTime.now();
    final d = await showDatePicker(
      context: context,
      initialDate: _due ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (d == null || !mounted) return;
    final tm = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(_due ?? DateTime(now.year, now.month, now.day, 18)));
    setState(() => _due = DateTime(d.year, d.month, d.day, tm?.hour ?? 23, tm?.minute ?? 59));
  }

  Future<void> _customEstimate() async {
    final c = TextEditingController(text: _estimate?.toString() ?? '');
    final v = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Estimate (minutes)'),
        content: TextField(controller: c, keyboardType: TextInputType.number, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, int.tryParse(c.text.trim())), child: const Text('Set')),
        ],
      ),
    );
    if (v != null && v > 0 && v <= 6000) setState(() => _estimate = v);
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    if (title.isEmpty) {
      toast(context, 'Give the task a title');
      return;
    }
    setState(() => _saving = true);
    final s = AppScope.read(context);
    if (widget.task == null) {
      await s.createTask(TaskDraft(
        title: title.length > 200 ? title.substring(0, 200) : title,
        description: _desc.text.trim(),
        priority: _priority,
        dueAt: _due,
        estimatedMinutes: _estimate,
        subtasks: _subtasks,
      ));
    } else {
      var t = widget.task!.copyWith(title: title, description: _desc.text.trim(), priority: _priority);
      t = _due == null ? t.copyWith(clearDue: true) : t.copyWith(dueAt: _due);
      t = _estimate == null ? t.copyWith(clearEstimate: true) : t.copyWith(estimatedMinutes: _estimate);
      await s.saveTask(t);
      for (final st in _subtasks) {
        await s.addSubtask(t.id, st);
      }
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final insets = MediaQuery.viewInsetsOf(context).bottom;
    return Padding(
      padding: EdgeInsets.only(bottom: insets),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, KSpace.xl),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(widget.task == null ? 'New task' : 'Edit task', style: t.titleLarge),
          const SizedBox(height: KSpace.lg),
          TextField(
            controller: _title,
            autofocus: widget.task == null,
            textCapitalization: TextCapitalization.sentences,
            maxLength: 200,
            decoration: const InputDecoration(hintText: 'What needs to be done?', counterText: ''),
            style: t.titleMedium,
          ),
          const SizedBox(height: KSpace.sm),
          TextField(
            controller: _desc,
            minLines: 1,
            maxLines: 4,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(hintText: 'Notes (optional)'),
          ),
          const SectionHeader('Priority', padding: EdgeInsets.only(top: KSpace.lg, bottom: KSpace.sm)),
          SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [for (var p = 0; p < 4; p++) ButtonSegment(value: p, label: Text(priorityLabel(p)))],
            selected: {_priority},
            onSelectionChanged: (v) => setState(() => _priority = v.first),
          ),
          const SectionHeader('Deadline', padding: EdgeInsets.only(top: KSpace.lg, bottom: KSpace.sm)),
          Wrap(spacing: KSpace.sm, children: [
            ActionChip(
              avatar: const Icon(Icons.event_rounded, size: 18),
              label: Text(_due == null ? 'Set deadline' : fmtDue(_due!)),
              onPressed: _pickDue,
            ),
            if (_due != null) ActionChip(label: const Text('Clear'), onPressed: () => setState(() => _due = null)),
          ]),
          const SectionHeader('Estimate', padding: EdgeInsets.only(top: KSpace.lg, bottom: KSpace.sm)),
          Wrap(spacing: KSpace.sm, runSpacing: KSpace.sm, children: [
            for (final m in _estimates)
              ChoiceChip(label: Text(fmtMinutes(m)), selected: _estimate == m, onSelected: (sel) => setState(() => _estimate = sel ? m : null)),
            ChoiceChip(
              label: Text(_estimate != null && !_estimates.contains(_estimate) ? fmtMinutes(_estimate!) : 'Custom'),
              selected: _estimate != null && !_estimates.contains(_estimate),
              onSelected: (_) => _customEstimate(),
            ),
          ]),
          if (_estimate != null)
            Padding(
              padding: const EdgeInsets.only(top: KSpace.sm),
              child: Text('Tasks with an estimate are placed in your free time automatically.', style: t.bodySmall),
            ),
          SectionHeader(widget.task == null ? 'Subtasks' : 'Add subtasks', padding: const EdgeInsets.only(top: KSpace.lg, bottom: KSpace.sm)),
          for (final st in _subtasks)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.radio_button_unchecked_rounded, size: 18, color: cs.onSurfaceVariant),
              title: Text(st),
              trailing: IconButton(icon: const Icon(Icons.close_rounded, size: 18), onPressed: () => setState(() => _subtasks.remove(st))),
            ),
          TextField(
            controller: _subtask,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(
              hintText: 'Add a step',
              suffixIcon: IconButton(
                icon: const Icon(Icons.add_rounded),
                onPressed: () {
                  final v = _subtask.text.trim();
                  if (v.isNotEmpty) setState(() => _subtasks.add(v));
                  _subtask.clear();
                },
              ),
            ),
            onSubmitted: (v) {
              if (v.trim().isNotEmpty) setState(() => _subtasks.add(v.trim()));
              _subtask.clear();
            },
          ),
          const SizedBox(height: KSpace.xl),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _saving ? null : _save,
              child: Text(widget.task == null ? 'Create task' : 'Save changes'),
            ),
          ),
        ]),
      ),
    );
  }
}
