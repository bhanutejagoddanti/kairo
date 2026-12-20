// Live end-to-end test against the real Gemini API.
//
//   GEMINI_API_KEY=... flutter test test/integration/gemini_live_test.dart
//
// Skipped automatically when GEMINI_API_KEY is not set. The key is read from
// the environment only; it is never written to disk.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/core/ai/assistant_engine.dart';
import 'package:smart_todo/core/ai/gemini_client.dart';
import 'package:smart_todo/core/ai/tool_executor.dart';
import 'package:smart_todo/core/analytics/analytics_service.dart';
import 'package:smart_todo/core/database/app_database.dart';
import 'package:smart_todo/core/database/task_repository.dart';
import 'package:smart_todo/core/scheduler/schedule_service.dart';
import 'package:smart_todo/shared/models/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final key = Platform.environment['GEMINI_API_KEY'] ?? '';
  final mode = Platform.environment['GEMINI_MODE'] ?? 'auto';
  sqfliteFfiInit();

  late AppDatabase db;
  late TaskRepository repo;
  late AssistantEngine engine;
  late ToolExecutor exec;

  setUpAll(() async {
    db = await AppDatabase.open(path: inMemoryDatabasePath, factory: databaseFactoryFfi);
    repo = TaskRepository(db);
    await repo.replaceAvailability([
      for (var d = 1; d <= 7; d++) AvailabilityWindow(id: '00000000-0000-4000-8000-00000000010$d', weekday: d, startMinute: 8 * 60, endMinute: 22 * 60),
    ]);
    exec = ToolExecutor(
      repo: repo,
      schedules: ScheduleService(repo),
      analytics: AnalyticsService(repo),
      onChanged: (_) async {},
    );
    engine = AssistantEngine(repo: repo, executor: exec);
  });

  AiConfig cfg() => AiConfig(
        apiKey: key,
        model: 'gemini-flash-latest',
        fallbackModels: const ['gemini-3.5-flash-lite', 'gemini-flash-lite-latest'],
        liveModel: 'gemini-3.8-live',
        mode: mode,
      );

  Future<AssistantReply> turn(String text) async {
    final r = await engine.respond(text, cfg());
    await repo.addMessage('user', text);
    await repo.addMessage('assistant', r.text);
    // ignore: avoid_print
    print('USER: $text\nAI (${r.via}, ${r.toolCalls} tool calls): ${r.text}\n');
    return r;
  }

  test('multi-task extraction → validated rows → auto-scheduled', () async {
    final r = await turn('I need to prepare for GATE, complete my Flutter project, and practice coding tomorrow.');
    final tasks = await repo.listTasks(open: true);
    for (final t in tasks) {
      // ignore: avoid_print
      print('  • ${t.title} | prio ${priorityNames[t.priority]} | due ${t.dueAt} | est ${t.estimatedMinutes} | subtasks ${t.subtasks.length} | src ${t.source}');
    }
    expect(r.toolCalls, greaterThan(0));
    expect(tasks.length, greaterThanOrEqualTo(3));
    expect(tasks.every((t) => t.title.isNotEmpty && t.title.length <= 200), isTrue);
    expect(tasks.any((t) => t.subtasks.isNotEmpty), isTrue, reason: 'big goals should be broken down');
    final blocks = await repo.activeBlocks();
    // ignore: avoid_print
    print('  scheduled blocks: ${blocks.length}');
  }, skip: key.isEmpty ? 'GEMINI_API_KEY not set' : false, timeout: const Timeout(Duration(minutes: 3)));

  test('destructive action is deferred for confirmation', () async {
    final r = await turn('Delete the coding practice task.');
    expect(r.pending.any((a) => a.destructive), isTrue, reason: 'delete must require confirmation');
    final before = (await repo.listTasks(open: true)).length;
    expect(before, greaterThanOrEqualTo(3), reason: 'nothing deleted before confirmation');
  }, skip: key.isEmpty ? 'GEMINI_API_KEY not set' : false, timeout: const Timeout(Duration(minutes: 3)));

  test('bad key is classified as auth error', () async {
    try {
      await GeminiRest().verifyKey('invalid-key', 'gemini-flash-latest');
      fail('should throw');
    } on GeminiError catch (e) {
      expect(e.status == 400 || e.isAuth, isTrue, reason: '$e');
    }
  }, skip: key.isEmpty ? 'GEMINI_API_KEY not set' : false);
}
