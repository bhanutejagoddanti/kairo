import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/core/scheduler/scheduler.dart';

void main() {
  const s = Scheduler();
  // Monday 2026-12-21 08:00 local.
  final now = DateTime(2026, 12, 21, 8, 0);
  final weekdays9to17 = [for (var d = 1; d <= 5; d++) WeeklyWindow(d, 9 * 60, 17 * 60)];

  test('places a task at the first free slot inside working hours', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [SchedTask(id: 'a', minutes: 60)],
      windows: weekdays9to17,
      now: now,
    ));
    expect(r.issues, isEmpty);
    expect(r.placements.single.start, DateTime(2026, 12, 21, 9));
    expect(r.placements.single.end, DateTime(2026, 12, 21, 10));
  });

  test('respects busy/locked blocks and inserts breaks', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [SchedTask(id: 'a', minutes: 60)],
      windows: weekdays9to17,
      now: now,
      breakMinutes: 10,
      busy: [Busy(DateTime(2026, 12, 21, 9), DateTime(2026, 12, 21, 10), locked: true)],
    ));
    expect(r.placements.single.start, DateTime(2026, 12, 21, 10, 10));
  });

  test('orders by deadline, then priority, and honours dependencies', () {
    final r = s.plan(ScheduleRequest(
      tasks: [
        const SchedTask(id: 'write', minutes: 60, dependsOn: ['research']),
        const SchedTask(id: 'research', minutes: 60),
        SchedTask(id: 'urgent', minutes: 30, priority: 3, deadline: DateTime(2026, 12, 21, 12)),
      ],
      windows: weekdays9to17,
      now: now,
      breakMinutes: 0,
    ));
    expect(r.issues, isEmpty);
    final first = r.placements.first;
    expect(first.taskId, 'urgent');
    final research = r.forTask('research').single;
    final write = r.forTask('write').single;
    expect(write.start.isBefore(research.end), isFalse);
    expect(
        s.validate(
          placements: r.placements,
          busy: const [],
          windows: weekdays9to17,
          dependsOn: const {'write': ['research']},
        ),
        isEmpty);
  });

  test('splits long tasks into chunks across days', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [SchedTask(id: 'big', minutes: 600)],
      windows: weekdays9to17,
      now: now,
      maxChunk: 120,
      breakMinutes: 10,
    ));
    expect(r.issues, isEmpty);
    expect(r.placements.length, greaterThan(4));
    expect(r.placements.fold<int>(0, (a, p) => a + p.minutes), 600);
    expect(r.placements.every((p) => p.minutes <= 120), isTrue);
  });

  test('reports a deadline that cannot be met as an important issue', () {
    final r = s.plan(ScheduleRequest(
      tasks: [SchedTask(id: 'x', minutes: 240, priority: 2, deadline: DateTime(2026, 12, 21, 11))],
      windows: weekdays9to17,
      now: now,
    ));
    expect(r.issues.single.kind, IssueKind.deadlineMiss);
    expect(r.needsConfirmation, isTrue);
  });

  test('reports no-slot and rolls back partial placements', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [SchedTask(id: 'huge', minutes: 5000)],
      windows: weekdays9to17,
      now: now,
      horizonDays: 2,
    ));
    expect(r.placements, isEmpty);
    expect(r.issues.single.kind, IssueKind.noSlot);
  });

  test('detects dependency cycles', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [
        SchedTask(id: 'a', minutes: 30, dependsOn: ['b']),
        SchedTask(id: 'b', minutes: 30, dependsOn: ['a']),
      ],
      windows: weekdays9to17,
      now: now,
    ));
    expect(r.issues.where((i) => i.kind == IssueKind.cycle).length, 2);
  });

  test('ordering hint (rank) is applied after deadlines', () {
    final r = s.plan(ScheduleRequest(
      tasks: const [
        SchedTask(id: 'a', minutes: 30, priority: 3, rank: 1),
        SchedTask(id: 'b', minutes: 30, priority: 0, rank: 0),
      ],
      windows: weekdays9to17,
      now: now,
    ));
    expect(r.placements.first.taskId, 'b');
  });

  test('validator flags overlaps and out-of-hours blocks', () {
    final errs = s.validate(
      placements: [
        Placement('a', DateTime(2026, 12, 21, 9), DateTime(2026, 12, 21, 10)),
        Placement('b', DateTime(2026, 12, 21, 9, 30), DateTime(2026, 12, 21, 10, 30)),
        Placement('c', DateTime(2026, 12, 21, 20), DateTime(2026, 12, 21, 21)),
      ],
      busy: const [],
      windows: weekdays9to17,
    );
    expect(errs.any((e) => e.contains('Overlap')), isTrue);
    expect(errs.any((e) => e.contains('outside availability')), isTrue);
  });

  test('roundUp snaps to the next 5 minutes', () {
    expect(Scheduler.roundUp(DateTime(2026, 1, 1, 9, 1)), DateTime(2026, 1, 1, 9, 5));
    expect(Scheduler.roundUp(DateTime(2026, 1, 1, 9, 5)), DateTime(2026, 1, 1, 9, 5));
    expect(Scheduler.roundUp(DateTime(2026, 1, 1, 9, 5, 30)), DateTime(2026, 1, 1, 9, 10));
  });
}
