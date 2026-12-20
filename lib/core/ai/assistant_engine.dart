import 'dart:convert';

import '../../shared/models/models.dart';
import '../database/task_repository.dart';
import '../utils/dates.dart';
import 'gemini_client.dart';
import 'tool_declarations.dart';
import 'tool_executor.dart';

class AiConfig {
  final String apiKey;
  final String model;
  final List<String> fallbackModels;
  final String liveModel;
  final String mode; // auto | rest | live
  const AiConfig({
    required this.apiKey,
    required this.model,
    this.fallbackModels = const [],
    this.liveModel = 'gemini-3.8-live',
    this.mode = 'auto',
  });
}

class AssistantReply {
  final String text;
  final List<PendingAction> pending;
  final List<String> createdTaskIds;
  final String via; // model name or "live:<model>"
  final int toolCalls;
  const AssistantReply(this.text, this.pending, this.createdTaskIds, this.via, this.toolCalls);
}

/// Orchestrates one user turn:
///   context (from SQLite, compact) → Gemini (REST, model fallback chain,
///   then Live API) → function calls executed by [ToolExecutor] → reply.
class AssistantEngine {
  AssistantEngine({required this.repo, required this.executor, GeminiRest? rest, GeminiLive? live})
      : rest = rest ?? GeminiRest(),
        live = live ?? GeminiLive();

  final TaskRepository repo;
  final ToolExecutor executor;
  final GeminiRest rest;
  final GeminiLive live;

  static const maxRounds = 6;
  static const historyTurns = 10;

  /// System instruction with the current date/time and user preferences.
  Future<String> systemInstruction({DateTime? now}) async {
    final n = now ?? DateTime.now();
    final windows = await repo.availability();
    final prefs = await repo.preferences();
    final hours = <int, List<String>>{};
    for (final w in windows) {
      (hours[w.weekday] ??= []).add('${two(w.startMinute ~/ 60)}:${two(w.startMinute % 60)}-${two(w.endMinute ~/ 60)}:${two(w.endMinute % 60)}');
    }
    final hoursStr = hours.entries.map((e) => '${weekdayShort(e.key)} ${e.value.join(', ')}').join('; ');
    return '''
You are Kairo, the planning assistant inside a personal to-do app. You act only through the provided functions; the app validates and executes them.

Now: ${weekdayLong(n.weekday)} ${isoLocal(n)} (UTC${tzOffset(n)}). Interpret relative dates ("tomorrow", "next Friday", "tonight") from this. Use local ISO-8601 "YYYY-MM-DDTHH:MM" for all times.
Working hours: ${hoursStr.isEmpty ? 'not set' : hoursStr}. Break between blocks: ${prefs['break_minutes'] ?? '10'} min.

Rules:
- When the user mentions things to do, call create_task once with ALL tasks. Extract title, deadline, priority, a realistic estimated_minutes, and dependencies. Split big goals (exam prep, projects) into 3-8 subtasks.
- Default priority medium. "urgent", "asap", "important", near deadlines → high/urgent.
- Never invent task ids: use ids from the context below or from get_tasks.
- For "plan my day/week" call generate_schedule (unscheduled tasks) or reschedule_tasks. Give your recommended order of ids, most important first.
- Deletions and big schedule changes are confirmed by the user in the app: tell them to review the card.
- If a request is ambiguous (which task?), ask one short question instead of guessing.
- Reply in 1-3 short sentences of plain text (no markdown, no lists), friendly and specific. Replies may be read aloud.
''';
  }

  /// Compact, relevant snapshot of the user's data (never the whole DB).
  Future<String> contextFor(String userText, {DateTime? now}) async {
    final n = now ?? DateTime.now();
    final open = await repo.listTasks(open: true, limit: 300);
    final overdue = open.where((t) => t.isOverdue(n)).toList();
    final soon = open.where((t) => t.dueAt != null && !t.isOverdue(n) && t.dueAt!.isBefore(n.add(const Duration(days: 3)))).toList();
    final matches = await repo.searchTasks(userText, limit: 6);
    final picked = <String, Task>{};
    for (final t in [...overdue.take(5), ...soon.take(6), ...matches, ...open.where((t) => t.priority >= 2).take(4)]) {
      picked[t.id] = t;
    }
    if (picked.length < 8) {
      for (final t in open.take(8 - picked.length)) {
        picked[t.id] = t;
      }
    }
    final today = await repo.activeBlocks(from: dayStart(n), to: dayEnd(n));
    final titles = {for (final t in open) t.id: t.title};
    final ctx = {
      'open_tasks_total': open.length,
      'overdue_total': overdue.length,
      'relevant_tasks': [for (final t in picked.values.take(14)) t.toAiJson()],
      'today_schedule': [
        for (final b in today)
          {'task': titles[b.taskId] ?? b.taskId, 'start': isoLocal(b.start), 'end': isoLocal(b.end), if (b.locked) 'locked': true}
      ],
    };
    return jsonEncode(ctx);
  }

  Future<List<Map<String, Object?>>> _history() async {
    final msgs = await repo.recentMessages(limit: historyTurns * 2);
    final out = <Map<String, Object?>>[];
    for (final m in msgs) {
      if (m.role != 'user' && m.role != 'assistant') continue;
      if (m.content.trim().isEmpty) continue;
      out.add({
        'role': m.role == 'user' ? 'user' : 'model',
        'parts': [
          {'text': m.content}
        ],
      });
    }
    // Contents must start with a user turn.
    while (out.isNotEmpty && out.first['role'] != 'user') {
      out.removeAt(0);
    }
    return out;
  }

  /// Runs a user turn. [userText] must already be stored in conversations
  /// by the caller *after* this returns (history excludes the new message).
  Future<AssistantReply> respond(String userText, AiConfig cfg, {void Function(String)? onPartial}) async {
    executor.resetTurn();
    final system = await systemInstruction();
    final context = await contextFor(userText);
    final history = await _history();
    final userTurn = {
      'role': 'user',
      'parts': [
        {'text': 'App data (JSON, for reference): $context\n\nUser: $userText'}
      ],
    };

    GeminiError? last;
    if (cfg.mode != 'live') {
      for (final model in [cfg.model, ...cfg.fallbackModels].where((m) => m.trim().isNotEmpty).toSet()) {
        try {
          final r = await _restLoop(cfg.apiKey, model.trim(), system, [...history, userTurn]);
          return AssistantReply(r.$1, List.of(executor.raised), List.of(executor.createdIds), model, r.$2);
        } on GeminiError catch (e) {
          last = e;
          // A partially executed tool loop must not be replayed on another model.
          if (executor.calls > 0) rethrow;
          if (!e.canFallback) rethrow;
        }
      }
    }
    if (cfg.mode != 'rest' && cfg.liveModel.trim().isNotEmpty && executor.calls == 0) {
      final turns = [...history, userTurn];
      final r = await live.run(
        apiKey: cfg.apiKey,
        model: cfg.liveModel.trim(),
        systemInstruction: system,
        functionDeclarations: toolDeclarations,
        turns: turns,
        onTool: executor.execute,
        onPartial: onPartial,
      );
      final text = r.text.isEmpty ? _fallbackSummary() : r.text;
      return AssistantReply(text, List.of(executor.raised), List.of(executor.createdIds), 'live:${cfg.liveModel}', r.toolCalls);
    }
    throw last ?? const GeminiError(-3, 'No model configured');
  }

  String _fallbackSummary() {
    if (executor.raised.isNotEmpty) return 'Please review the confirmation below.';
    if (executor.createdIds.isNotEmpty) return 'Added ${executor.createdIds.length} task(s).';
    return 'Done.';
  }

  Future<(String, int)> _restLoop(String key, String model, String system, List<Map<String, Object?>> contents) async {
    var calls = 0;
    for (var round = 0; round < maxRounds; round++) {
      final res = await rest.generate(apiKey: key, model: model, body: {
        'systemInstruction': {
          'parts': [
            {'text': system}
          ]
        },
        'contents': contents,
        'tools': [
          {'functionDeclarations': toolDeclarations}
        ],
        'toolConfig': {
          'functionCallingConfig': {'mode': 'AUTO'}
        },
        'generationConfig': {'temperature': 0.4, 'maxOutputTokens': 2048},
      });
      final cands = (res['candidates'] as List?) ?? const [];
      if (cands.isEmpty) {
        final block = (res['promptFeedback'] as Map?)?['blockReason'];
        return (block != null ? 'I can\'t help with that request.' : 'I didn\'t get a response. Please try again.', calls);
      }
      final content = ((cands.first as Map)['content'] as Map?)?.cast<String, Object?>() ?? {'role': 'model', 'parts': []};
      final parts = ((content['parts'] as List?) ?? const []).cast<Map>();
      // Echo the model turn back verbatim (keeps thoughtSignature for Gemini 3).
      contents.add({'role': 'model', 'parts': parts});
      final fcs = parts.where((p) => p['functionCall'] != null).toList();
      if (fcs.isEmpty) {
        final text = parts
            .where((p) => p['text'] is String && p['thought'] != true)
            .map((p) => p['text'] as String)
            .join()
            .trim();
        return (text.isEmpty ? _fallbackSummary() : text, calls);
      }
      final responses = <Map<String, Object?>>[];
      for (final p in fcs) {
        final fc = (p['functionCall'] as Map).cast<String, Object?>();
        final name = fc['name'] as String;
        final args = (fc['args'] as Map?)?.cast<String, Object?>() ?? const {};
        calls++;
        final out = await executor.execute(name, args);
        responses.add({
          'functionResponse': {
            if (fc['id'] != null) 'id': fc['id'],
            'name': name,
            'response': out,
          }
        });
      }
      contents.add({'role': 'user', 'parts': responses});
    }
    return (_fallbackSummary(), calls);
  }

  /// Structured-output goal breakdown (responseSchema). REST only; callers
  /// fall back to a normal assistant turn if this fails.
  Future<Map<String, Object?>> breakdown(Task t, AiConfig cfg) async {
    final prompt = 'Break this task into 3-8 concrete, ordered subtasks with minute estimates.\n'
        'Task: ${t.title}\n'
        '${t.description.isNotEmpty ? 'Details: ${t.description}\n' : ''}'
        '${t.dueAt != null ? 'Deadline: ${isoLocal(t.dueAt!)} (now ${isoLocal(DateTime.now())})\n' : ''}'
        '${t.subtasks.isNotEmpty ? 'Existing subtasks (do not repeat): ${t.subtasks.map((s) => s.title).join('; ')}\n' : ''}';
    GeminiError? last;
    for (final model in [cfg.model, ...cfg.fallbackModels].where((m) => m.trim().isNotEmpty).toSet()) {
      try {
        final res = await rest.generate(apiKey: cfg.apiKey, model: model.trim(), body: {
          'contents': [
            {
              'role': 'user',
              'parts': [
                {'text': prompt}
              ]
            }
          ],
          'generationConfig': {
            'responseMimeType': 'application/json',
            'responseSchema': breakdownSchema,
            'temperature': 0.3,
          },
        });
        final parts = (((res['candidates'] as List).first as Map)['content'] as Map)['parts'] as List;
        final text = parts.map((p) => (p as Map)['text'] ?? '').join();
        return (jsonDecode(text) as Map).cast<String, Object?>();
      } on GeminiError catch (e) {
        last = e;
        if (!e.canFallback) rethrow;
      }
    }
    throw last ?? const GeminiError(-3, 'No model');
  }
}
