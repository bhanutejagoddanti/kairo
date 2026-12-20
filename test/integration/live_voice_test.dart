// End-to-end test of the streaming voice conversation against Gemini Live.
//
//   GEMINI_API_KEY=... flutter test test/integration/live_voice_test.dart
//
// A fake microphone streams recorded speech (test/fixtures/*.pcm, 16 kHz mono
// PCM16) in real time, with silence in between like a real open mic. Gemini's
// server-side voice detection decides when each utterance ends. The real
// ToolExecutor writes to an in-memory SQLite database.
// Skipped when GEMINI_API_KEY is not set; the key is never written to disk.
import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_todo/core/ai/assistant_engine.dart';
import 'package:smart_todo/core/ai/live_voice.dart';
import 'package:smart_todo/core/ai/tool_declarations.dart';
import 'package:smart_todo/core/ai/tool_executor.dart';
import 'package:smart_todo/core/analytics/analytics_service.dart';
import 'package:smart_todo/core/database/app_database.dart';
import 'package:smart_todo/core/database/task_repository.dart';
import 'package:smart_todo/core/platform/native_bridge.dart';
import 'package:smart_todo/core/scheduler/schedule_service.dart';
import 'package:smart_todo/shared/models/models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Real-time fake mic + speaker.
class FakeAudio implements VoiceAudio {
  final _mic = StreamController<MicChunk>.broadcast();
  final _speaking = StreamController<bool>.broadcast();
  final _errors = StreamController<String>.broadcast();
  final Queue<Uint8List> _speech = Queue();
  Timer? _timer;
  int playedBytes = 0;
  bool _isSpeaking = false;
  DateTime _speakUntil = DateTime.now();
  int flushes = 0;

  void say(Uint8List pcm) {
    for (var i = 0; i < pcm.length; i += 3200) {
      final end = i + 3200 > pcm.length ? pcm.length : i + 3200;
      final c = Uint8List(3200)..setRange(0, end - i, pcm.sublist(i, end));
      _speech.add(c);
    }
  }

  @override
  Stream<MicChunk> get mic => _mic.stream;
  @override
  Stream<bool> get speaking => _speaking.stream;
  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<({bool ok, bool echoCancel})> start() async {
    _timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      final c = _speech.isNotEmpty ? _speech.removeFirst() : Uint8List(3200);
      _mic.add(MicChunk(c, _speech.isNotEmpty ? .2 : 0));
      if (_isSpeaking && DateTime.now().isAfter(_speakUntil)) {
        _isSpeaking = false;
        _speaking.add(false);
      }
    });
    return (ok: true, echoCancel: true);
  }

  @override
  Future<void> play(Uint8List pcm24k) async {
    playedBytes += pcm24k.length;
    final now = DateTime.now();
    final base = _speakUntil.isAfter(now) ? _speakUntil : now;
    _speakUntil = base.add(Duration(milliseconds: pcm24k.length * 1000 ~/ 48000));
    if (!_isSpeaking) {
      _isSpeaking = true;
      _speaking.add(true);
    }
  }

  @override
  Future<void> flush() async {
    flushes++;
    _speakUntil = DateTime.now();
  }

  @override
  Future<void> mute(bool muted) async {}

  @override
  Future<void> stop() async => _timer?.cancel();
}

void main() {
  final key = Platform.environment['GEMINI_API_KEY'] ?? '';
  final model = Platform.environment['GEMINI_LIVE_MODEL'] ?? 'gemini-3.8-live';
  sqfliteFfiInit();

  test('voice conversation: speak a task, then ask about it', () async {
    final db = await AppDatabase.open(path: inMemoryDatabasePath, factory: databaseFactoryFfi);
    final repo = TaskRepository(db);
    await repo.replaceAvailability([
      for (var d = 1; d <= 7; d++) AvailabilityWindow(id: '00000000-0000-4000-8000-00000000020$d', weekday: d, startMinute: 8 * 60, endMinute: 22 * 60),
    ]);
    final exec = ToolExecutor(repo: repo, schedules: ScheduleService(repo), analytics: AnalyticsService(repo), onChanged: (_) async {})
      ..source = 'voice';
    final engine = AssistantEngine(repo: repo, executor: exec);
    final audio = FakeAudio();
    final turns = <VoiceTurn>[];
    final tools = <String>[];

    final session = LiveVoiceSession(
      audio: audio,
      apiKey: key,
      model: model,
      voiceName: 'Kore',
      systemInstruction: '${await engine.systemInstruction()}\nThis is a live spoken conversation; reply briefly.',
      functionDeclarations: toolDeclarations,
      onTool: (n, a) {
        tools.add(n);
        return exec.execute(n, a);
      },
      onTurn: (t) async => turns.add(t),
    );
    await session.start();

    Future<void> waitFor(bool Function() cond, String what, {int seconds = 45}) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!cond()) {
        if (session.status == LiveStatus.error) fail('session error while waiting for $what: ${session.error}');
        if (DateTime.now().isAfter(end)) fail('timed out waiting for $what (status ${session.status})');
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }

    await waitFor(() => session.status == LiveStatus.listening, 'setup');

    // Turn 1: spoken task.
    audio.say(File('test/fixtures/voice_add_task.pcm').readAsBytesSync());
    await waitFor(() => turns.isNotEmpty, 'first reply');
    final tasks = await repo.listTasks(open: true);
    debugPrint('USER 1: ${turns[0].user}\nKAIRO 1: ${turns[0].model}\nTOOLS: $tools\nTASKS: ${tasks.map((t) => '${t.title} p${t.priority} ${t.dueAt} ${t.estimatedMinutes}m').toList()}');
    expect(turns[0].user.toLowerCase(), contains('electricity'));
    expect(tools, contains('create_task'));
    expect(tasks.where((t) => t.title.toLowerCase().contains('electric')), isNotEmpty);
    final bill = tasks.firstWhere((t) => t.title.toLowerCase().contains('electric'));
    expect(bill.dueAt, isNotNull);
    expect(bill.dueAt!.weekday, DateTime.friday);
    expect(turns[0].model, isNotEmpty);

    // Wait until Kairo stops talking, then turn 2: a question in the same session.
    await waitFor(() => session.status == LiveStatus.listening, 'reply playback to finish');
    audio.say(File('test/fixtures/voice_question.pcm').readAsBytesSync());
    await waitFor(() => turns.length >= 2, 'second reply');
    debugPrint('USER 2: ${turns[1].user}\nKAIRO 2: ${turns[1].model}');
    expect(turns[1].model.toLowerCase(), anyOf(contains('electric'), contains('bill')));

    expect(audio.playedBytes, greaterThan(48000)); // > 1 s of natural voice audio
    await session.end();
    expect(session.status, LiveStatus.ended);
    await db.close();
  }, skip: key.isEmpty ? 'GEMINI_API_KEY not set' : false, timeout: const Timeout(Duration(minutes: 3)));
}
