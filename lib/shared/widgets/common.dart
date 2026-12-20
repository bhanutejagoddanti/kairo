import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../models/models.dart';
import 'art.dart';

/// Section title with optional trailing action.
class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.action, this.onAction, this.padding = const EdgeInsets.fromLTRB(KSpace.xl, KSpace.xl, KSpace.lg, KSpace.sm)});
  final String title;
  final String? action;
  final VoidCallback? onAction;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: padding,
      child: Row(children: [
        Expanded(child: Text(title.toUpperCase(), style: t.labelSmall)),
        if (action != null)
          TextButton(onPressed: onAction, style: TextButton.styleFrom(visualDensity: VisualDensity.compact), child: Text(action!)),
      ]),
    );
  }
}

/// Coloured priority indicator.
class PriorityChip extends StatelessWidget {
  const PriorityChip(this.priority, {super.key, this.compact = false});
  final int priority;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = KColors.priority(priority);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: compact ? 6 : 8, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: .14), borderRadius: BorderRadius.circular(KRadius.pill)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 6, height: 6, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        if (!compact) ...[
          const SizedBox(width: 5),
          Text(priorityLabel(priority), style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: c)),
        ],
      ]),
    );
  }
}

/// Small rounded metadata pill (icon + text).
class MetaPill extends StatelessWidget {
  const MetaPill({super.key, required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.onSurfaceVariant;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon, size: 13, color: c),
      const SizedBox(width: 3),
      Text(text, style: TextStyle(fontSize: 12, color: c, fontWeight: FontWeight.w500)),
    ]);
  }
}

/// Animated round checkbox.
class CheckCircle extends StatelessWidget {
  const CheckCircle({super.key, required this.checked, required this.onTap, this.color, this.size = 24});
  final bool checked;
  final VoidCallback onTap;
  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Semantics(
      checked: checked,
      button: true,
      label: checked ? 'Mark as not done' : 'Mark as done',
      child: InkResponse(
        onTap: onTap,
        radius: size,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: checked ? KColors.moss : Colors.transparent,
            border: Border.all(color: checked ? KColors.moss : c.withValues(alpha: .55), width: 2),
          ),
          child: checked ? Icon(Icons.check_rounded, size: size * .66, color: Colors.white) : null,
        ),
      ),
    );
  }
}

/// The main task row used across the app.
class TaskTile extends StatelessWidget {
  const TaskTile({super.key, required this.task, required this.onToggle, required this.onTap, this.scheduled, this.dense = false});
  final Task task;
  final VoidCallback onToggle;
  final VoidCallback onTap;
  final ScheduleBlock? scheduled;
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final now = DateTime.now();
    final overdue = task.isOverdue(now);
    final meta = <Widget>[
      if (task.dueAt != null)
        MetaPill(
          icon: overdue ? Icons.error_outline_rounded : Icons.schedule_rounded,
          text: fmtDue(task.dueAt!, now: now),
          color: overdue ? KColors.rose : null,
        ),
      if (scheduled != null) MetaPill(icon: scheduled!.locked ? Icons.lock_rounded : Icons.event_available_rounded, text: fmtTime(scheduled!.start), color: cs.primary),
      if (task.estimatedMinutes != null) MetaPill(icon: Icons.timelapse_rounded, text: fmtMinutes(task.estimatedMinutes!)),
      if (task.subtasks.isNotEmpty) MetaPill(icon: Icons.checklist_rounded, text: '${task.subtasksDone}/${task.subtasks.length}'),
      if (task.source == 'ai' || task.source == 'voice') const SparkIcon(size: 12),
    ];
    return Material(
      color: cs.surface,
      borderRadius: BorderRadius.circular(KRadius.md),
      child: InkWell(
        borderRadius: BorderRadius.circular(KRadius.md),
        onTap: onTap,
        child: Container(
          padding: EdgeInsets.symmetric(horizontal: KSpace.md, vertical: dense ? 10 : 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(KRadius.md),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(padding: const EdgeInsets.only(top: 1), child: CheckCircle(checked: task.isDone, onTap: onToggle, color: KColors.priority(task.priority))),
            const SizedBox(width: KSpace.md),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                    child: Text(
                      task.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: t.titleSmall?.copyWith(
                        fontSize: 15,
                        decoration: task.isDone ? TextDecoration.lineThrough : null,
                        color: task.isDone ? cs.onSurfaceVariant : null,
                      ),
                    ),
                  ),
                  if (task.priority >= 2 && !task.isDone) ...[const SizedBox(width: 6), PriorityChip(task.priority, compact: true)],
                  if (task.startedAt != null) ...[const SizedBox(width: 6), Icon(Icons.play_circle_fill_rounded, size: 16, color: KColors.moss)],
                ]),
                if (meta.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: meta),
                ],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}

/// Circular progress with a centred label.
class ProgressRing extends StatelessWidget {
  const ProgressRing({super.key, required this.value, this.size = 64, this.stroke = 7, this.label, this.color});
  final double value;
  final double size;
  final double stroke;
  final String? label;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: size,
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: value.clamp(0, 1)),
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeOutCubic,
        builder: (_, v, __) => CustomPaint(
          painter: _RingPainter(v, stroke, color ?? cs.primary, cs.outlineVariant),
          child: Center(child: Text(label ?? '${(v * 100).round()}%', style: TextStyle(fontWeight: FontWeight.w700, fontSize: size * .22, color: cs.onSurface))),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  _RingPainter(this.v, this.stroke, this.color, this.track);
  final double v, stroke;
  final Color color, track;
  @override
  void paint(Canvas c, Size s) {
    final r = Rect.fromLTWH(stroke / 2, stroke / 2, s.width - stroke, s.height - stroke);
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round;
    c.drawArc(r, 0, math.pi * 2, false, p..color = track);
    if (v > 0) c.drawArc(r, -math.pi / 2, math.pi * 2 * v, false, p..color = color);
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.v != v || o.color != color;
}

/// Empty state with original illustration.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.art, required this.title, required this.message, this.action, this.onAction});
  final ArtKind art;
  final String title;
  final String message;
  final String? action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.all(KSpace.xxl),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Illustration(art, size: 150),
        const SizedBox(height: KSpace.lg),
        Text(title, style: t.titleMedium, textAlign: TextAlign.center),
        const SizedBox(height: KSpace.xs),
        Text(message, style: t.bodySmall, textAlign: TextAlign.center),
        if (action != null) ...[
          const SizedBox(height: KSpace.lg),
          FilledButton.tonal(onPressed: onAction, child: Text(action!)),
        ],
      ]),
    );
  }
}

/// Simple card container with consistent padding.
class KCard extends StatelessWidget {
  const KCard({super.key, required this.child, this.padding = const EdgeInsets.all(KSpace.lg), this.color, this.onTap});
  final Widget child;
  final EdgeInsets padding;
  final Color? color;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: color ?? cs.surface,
      borderRadius: BorderRadius.circular(KRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(KRadius.md),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(KRadius.md),
            border: color == null ? Border.all(color: cs.outlineVariant) : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// Lightweight bar chart (no chart package).
class BarChart extends StatelessWidget {
  const BarChart({super.key, required this.values, required this.labels, this.height = 140, this.highlightLast = true, this.secondary});
  final List<double> values;
  final List<String> labels;
  final List<double>? secondary; // e.g. tasks due (drawn as ghost bars)
  final double height;
  final bool highlightLast;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SizedBox(
      height: height,
      child: CustomPaint(
        size: Size.infinite,
        painter: _BarPainter(values, labels, secondary, cs.primary, KColors.ember, cs.outlineVariant, cs.onSurfaceVariant, highlightLast),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter(this.v, this.l, this.sec, this.c, this.hi, this.grid, this.text, this.highlightLast);
  final List<double> v;
  final List<String> l;
  final List<double>? sec;
  final Color c, hi, grid, text;
  final bool highlightLast;

  @override
  void paint(Canvas canvas, Size s) {
    if (v.isEmpty) return;
    const labelH = 18.0, top = 14.0;
    final maxV = [...v, ...?sec, 1.0].reduce(math.max);
    final chartH = s.height - labelH - top;
    final slot = s.width / v.length;
    final bw = math.min(22.0, slot * .55);
    final gp = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 0; i <= 2; i++) {
      final y = top + chartH * i / 2;
      canvas.drawLine(Offset(0, y), Offset(s.width, y), gp);
    }
    final tp = TextPainter(textDirection: TextDirection.ltr);
    for (var i = 0; i < v.length; i++) {
      final x = slot * i + (slot - bw) / 2;
      if (sec != null && i < sec!.length && sec![i] > 0) {
        final h2 = chartH * sec![i] / maxV;
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, top + chartH - h2, bw, h2), const Radius.circular(6)),
            Paint()..color = c.withValues(alpha: .14));
      }
      final h = math.max(v[i] > 0 ? 4.0 : 0.0, chartH * v[i] / maxV);
      final isHi = highlightLast && i == v.length - 1;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, top + chartH - h, bw, h), const Radius.circular(6)), Paint()..color = isHi ? hi : c);
      if (v[i] > 0) {
        tp.text = TextSpan(text: v[i].round().toString(), style: TextStyle(fontSize: 10, color: text, fontWeight: FontWeight.w600));
        tp.layout();
        tp.paint(canvas, Offset(x + bw / 2 - tp.width / 2, top + chartH - h - 13));
      }
      if (i < l.length) {
        tp.text = TextSpan(text: l[i], style: TextStyle(fontSize: 10.5, color: text));
        tp.layout();
        tp.paint(canvas, Offset(slot * i + slot / 2 - tp.width / 2, s.height - labelH + 4));
      }
    }
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.v != v || o.sec != sec || o.c != c;
}

/// Shows a snackbar.
void toast(BuildContext context, String msg) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));
}
