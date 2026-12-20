import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/core/ai/quick_parser.dart';
import 'package:smart_todo/core/ai/validation.dart';

void main() {
  final now = DateTime(2026, 12, 20, 18, 0); // Sunday
  final p = QuickParser(clock: () => now);
  final v = TaskValidator(clock: () => now);

  group('QuickParser (offline)', () {
    test('date, time, duration and priority', () {
      final d = p.parse('Call mom tomorrow at 5pm 30m !high')!;
      expect(d.title, 'Call mom');
      expect(d.dueAt, DateTime(2026, 12, 21, 17));
      expect(d.estimatedMinutes, 30);
      expect(d.priority, 2);
    });

    test('weekday and urgent', () {
      final d = p.parse('Submit report by friday 10am urgent')!;
      expect(d.title, 'Submit report');
      expect(d.dueAt, DateTime(2026, 12, 25, 10));
      expect(d.priority, 3);
    });

    test('24h time and hours', () {
      final d = p.parse('Gym today 19:30 for 1.5 hours')!;
      expect(d.title, 'Gym');
      expect(d.dueAt, DateTime(2026, 12, 20, 19, 30));
      expect(d.estimatedMinutes, 90);
    });

    test('multiple tasks', () {
      final ds = p.parseMany('Buy milk; Pay rent on 2027-01-01');
      expect(ds.map((d) => d.title), ['Buy milk', 'Pay rent']);
      expect(ds[1].dueAt, DateTime(2027, 1, 1, 23, 59));
    });

    test('plain text keeps defaults', () {
      final d = p.parse('read a book')!;
      expect(d.title, 'Read a book');
      expect(d.dueAt, isNull);
      expect(d.priority, 1);
    });
  });

  group('TaskValidator', () {
    test('accepts a well-formed AI task', () {
      final d = v.draft({
        'title': '  Prepare  for GATE ',
        'priority': 'urgent',
        'due_at': '2027-02-01T09:00',
        'estimated_minutes': 600,
        'subtasks': ['Syllabus', {'title': 'Mock test'}, ''],
      }, source: 'ai');
      expect(d.title, 'Prepare for GATE');
      expect(d.priority, 3);
      expect(d.dueAt, DateTime(2027, 2, 1, 9));
      expect(d.subtasks, ['Syllabus', 'Mock test']);
    });

    test('rejects bad values', () {
      expect(() => v.title(''), throwsA(isA<ValidationError>()));
      expect(() => v.priority('super'), throwsA(isA<ValidationError>()));
      expect(() => v.dateTime('next week'), throwsA(isA<ValidationError>()));
      expect(() => v.dateTime('1999-01-01T10:00'), throwsA(isA<ValidationError>()));
      expect(() => v.estimate(-5), throwsA(isA<ValidationError>()));
      expect(() => v.taskId('abc'), throwsA(isA<ValidationError>()));
    });

    test('date-only means end of day, UTC is converted to local', () {
      expect(v.dateTime('2027-01-05'), DateTime(2027, 1, 5, 23, 59));
      final utc = v.dateTime('2027-01-05T10:00:00Z')!;
      expect(utc.isUtc, isFalse);
      expect(utc.toUtc(), DateTime.utc(2027, 1, 5, 10));
    });
  });
}
