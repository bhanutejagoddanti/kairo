import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/ai/assistant_engine.dart';
import '../../core/ai/gemini_client.dart';
import '../../core/ai/live_voice.dart';
import '../../core/ai/quick_parser.dart';
import '../../core/ai/tool_declarations.dart';
import '../../core/ai/tool_executor.dart';
import '../../core/ai/validation.dart';
import '../../core/analytics/analytics_service.dart';
import '../../core/database/app_database.dart';
import '../../core/database/task_repository.dart';
import '../../core/notifications/reminder_service.dart';
import '../../core/platform/native_bridge.dart';
import '../../core/scheduler/schedule_service.dart';
import '../../core/utils/dates.dart';
import '../../core/voice/voice_controller.dart';
import '../models/models.dart';

/// Application state: a thin, observable facade over the repository and
/// services. Screens read from here and call its methods; every mutation goes
/// through SQLite first, then [refresh] republishes.
///
/// (A single ChangeNotifier + InheritedNotifier is enough for this app, so we
/// avoid adding Riverpod/Provider as dependencies.)
class AppState extends ChangeNotifier {
  AppState._(this.db, this.repo, this.native)
      : schedules = ScheduleService(repo),
        analytics = AnalyticsService(repo),
        reminders = ReminderService(repo, native),
        voice = VoiceController(native) {
    executor = ToolExecutor(
      repo: repo,
      schedules: schedules,
      analytics: analytics,
      onChanged: (ids) async {
        await reminders.syncTasks(ids);
        await refresh();
      },
    );
    engine = AssistantEngine(repo: repo, executor: executor);
  }

  final AppDatabase db;
  final TaskRepository repo;
  final NativeBridge native;
  final ScheduleService schedules;
  final AnalyticsService analytics;
  final ReminderService reminders;
  final VoiceController voice;
  late final ToolExecutor executor;
  late final AssistantEngine engine;

  static const _keyName = 'gemini_api_key';

  Map<String, String> prefs = {};
  String? _apiKey;
  List<Task> openTasks = [];
  List<Task> doneTasks = [];
  List<ScheduleBlock> todayBlocks = [];
  List<ChatMessage> messages = [];
  final Map<String, PendingAction> pending = {};
  final List<String> attention = []; // human-readable items needing review
  ScheduleProposal? pendingProposal; // e.g. from missed-task recovery
  int revision = 0;
  bool assistantBusy = false;

  /// The running voice conversation, if any.
  LiveVoiceSession? liveVoice;
  String assistantPartial = '';
  String? openTaskRequest; // task id from a notification tap

  static Future<AppState> create({AppDatabase? database, NativeBridge? bridge}) async {
    final db = database ?? await AppDatabase.open();
    final s = AppState._(db, TaskRepository(db), bridge ?? NativeBridge.instance);
    await s._init();
    return s;
  }

  Future<void> _init() async {
    prefs = await repo.preferences();
    executor.autoSchedule = prefs['auto_schedule'] != '0';
    voice.locale = prefs['voice_locale'] ?? '';
    _apiKey = await native.secureRead(_keyName);
    await recoverMissed(silent: true);
    await refresh();
    // Background-safe work that must not block first frame.
    unawaited(reminders.syncAll().then((_) => reminders.scheduleDailySummary(analytics)));
    native.notificationTaps.listen((id) {
      openTaskRequest = id;
      notifyListeners();
    });
    openTaskRequest = await native.launchTaskId();
  }

  // ----------------------------------------------------------------- reads

  bool get hasApiKey => (_apiKey ?? '').isNotEmpty;
  String get maskedKey {
    final k = _apiKey ?? '';
    if (k.length < 10) return k.isEmpty ? '' : '••••';
    return '${k.substring(0, 4)}••••${k.substring(k.length - 4)}';
  }

  bool get onboarded => prefs['onboarded'] == '1';
  ThemeMode get themeMode => switch (prefs['theme_mode']) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system };
  bool get voiceReply => prefs['voice_reply'] != '0';

  Task? taskById(String id) {
    for (final t in openTasks) {
      if (t.id == id) return t;
    }
    for (final t in doneTasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  List<Task> get overdue => openTasks.where((t) => t.isOverdue(DateTime.now())).toList();
  List<Task> get dueToday {
    final n = DateTime.now();
    return openTasks.where((t) => t.dueAt != null && sameDay(t.dueAt!, n) && !t.isOverdue(n)).toList();
  }

  int get completedToday {
    final n = DateTime.now();
    return doneTasks.where((t) => t.completedAt != null && sameDay(t.completedAt!, n)).length;
  }

  Future<void> refresh() async {
    openTasks = await repo.listTasks(open: true);
    doneTasks = await repo.listTasks(open: false, limit: 200);
    final n = DateTime.now();
    todayBlocks = await repo.calendarBlocks(dayStart(n), dayEnd(n));
    messages = await repo.recentMessages();
    revision++;
    notifyListeners();
    unawaited(reminders.scheduleDailySummary(analytics));
  }

  // ------------------------------------------------------------- task ops

  Future<Task> createTask(TaskDraft d, {bool schedule = true}) async {
    final t = await repo.createTask(d);
    String? note;
    if (schedule && executor.autoSchedule && t.estimatedMinutes != null) {
      final p = await schedules.autoSchedule(t);
      if (p.requiresConfirmation && !p.isEmpty) {
        pendingProposal = p;
        note = p.confirmationReason;
      }
    }
    await reminders.syncTask(t.id);
    if (note != null) attention.add('"${t.title}": $note');
    await refresh();
    return t;
  }

  Future<void> saveTask(Task t) async {
    final before = await repo.getTask(t.id);
    await repo.updateTask(t);
    if (before != null && (before.dueAt != t.dueAt || before.estimatedMinutes != t.estimatedMinutes)) {
      final blocks = await repo.blocksForTask(t.id);
      if (blocks.any((b) => !b.locked) || (blocks.isEmpty && executor.autoSchedule && t.estimatedMinutes != null)) {
        final p = await schedules.propose([(await repo.getTask(t.id))!], reason: 'updated', replaceExisting: true);
        if (!p.result.needsConfirmation && !p.isEmpty) {
          await schedules.apply(p);
        } else if (!p.isEmpty) {
          pendingProposal = p;
        }
      }
    }
    await reminders.syncTask(t.id);
    await refresh();
  }

  Future<void> toggleDone(Task t) async {
    if (t.isDone) {
      await repo.reopenTask(t.id);
    } else {
      await repo.completeTask(t.id);
    }
    await reminders.syncTask(t.id);
    await refresh();
  }

  Future<void> deleteTask(String id) async {
    for (final n in await repo.deleteRemindersForTask(id)) {
      await native.cancelNotification(n);
    }
    await repo.deleteTask(id);
    await refresh();
  }

  Future<void> toggleTimer(Task t) async {
    if (t.startedAt == null) {
      await repo.startTimer(t.id);
    } else {
      await repo.stopTimer(t.id);
    }
    await refresh();
  }

  Future<void> addSubtask(String taskId, String title) async {
    await repo.addSubtask(taskId, title);
    await refresh();
  }

  Future<void> toggleSubtask(Subtask s) async {
    await repo.toggleSubtask(s.id, !s.done);
    await refresh();
  }

  Future<void> deleteSubtask(Subtask s) async {
    await repo.deleteSubtask(s.id);
    await refresh();
  }

  Future<bool> addDependency(String taskId, String dependsOn) async {
    final ok = await repo.addDependency(taskId, dependsOn);
    await refresh();
    return ok;
  }

  Future<void> removeDependency(String taskId, String dependsOn) async {
    await repo.removeDependency(taskId, dependsOn);
    await refresh();
  }

  // -------------------------------------------------------- scheduling ops

  Future<ScheduleProposal> proposePlan({List<String> taskIds = const []}) async {
    if (taskIds.isEmpty) return schedules.planAll();
    final tasks = [for (final id in taskIds) (await repo.getTask(id))!];
    return schedules.propose(tasks, reason: 'manual', replaceExisting: true);
  }

  Future<void> applyProposal(ScheduleProposal p) async {
    await schedules.apply(p);
    if (identical(p, pendingProposal)) pendingProposal = null;
    await reminders.syncTasks(p.taskIds);
    await refresh();
  }

  void dismissProposal() {
    pendingProposal = null;
    notifyListeners();
  }

  Future<void> setBlockLocked(ScheduleBlock b, bool locked) async {
    await repo.setBlockLocked(b.id, locked);
    await refresh();
  }

  Future<void> removeBlock(ScheduleBlock b) async {
    await repo.removeBlock(b.id);
    await reminders.syncTask(b.taskId);
    await refresh();
  }

  Future<void> placeBlock(String taskId, DateTime start, int minutes, {String? replaceId}) async {
    await repo.placeBlock(taskId, start, start.add(Duration(minutes: minutes)), replaceId: replaceId);
    await reminders.syncTask(taskId);
    await refresh();
  }

  /// Missed-block recovery; runs at launch and on resume.
  Future<void> recoverMissed({bool silent = false}) async {
    final r = await schedules.recoverMissed();
    if (r.rescheduledTaskIds.isNotEmpty) {
      await reminders.syncTasks(r.rescheduledTaskIds);
      attention.add('Moved ${r.rescheduledTaskIds.length} missed task(s) to new slots.');
    }
    if (r.lockedMissedTaskIds.isNotEmpty) {
      attention.add('${r.lockedMissedTaskIds.length} locked block(s) were missed. Review them in Calendar.');
    }
    if (r.pendingProposal != null) pendingProposal = r.pendingProposal;
    if (!silent) await refresh();
  }

  void clearAttention() {
    attention.clear();
    notifyListeners();
  }

  // ------------------------------------------------------------ settings

  Future<void> setPref(String key, String value) async {
    await repo.setPreference(key, value);
    prefs[key] = value;
    if (key == 'auto_schedule') executor.autoSchedule = value != '0';
    if (key == 'daily_summary_hour' || key == 'reminder_lead_minutes') {
      unawaited(reminders.syncAll().then((_) => reminders.scheduleDailySummary(analytics)));
    }
    notifyListeners();
  }

  Future<void> setApiKey(String key) async {
    final k = key.trim();
    if (k.isEmpty) {
      await native.secureDelete(_keyName);
      _apiKey = null;
    } else {
      await native.secureWrite(_keyName, k);
      _apiKey = k;
    }
    notifyListeners();
  }

  /// Verifies the stored key against the models endpoint (no generate quota).
  Future<String> testApiKey() async {
    if (!hasApiKey) return 'No key saved.';
    try {
      await engine.rest.verifyKey(_apiKey!, prefs['ai_model'] ?? 'gemini-flash-latest');
      return 'Connected. Key is valid.';
    } on GeminiError catch (e) {
      return e.friendly;
    }
  }

  Future<void> replaceAvailability(List<AvailabilityWindow> w) async {
    await repo.replaceAvailability(w);
    await refresh();
  }

  AiConfig get _aiConfig => AiConfig(
        apiKey: _apiKey ?? '',
        model: prefs['ai_model'] ?? 'gemini-flash-latest',
        fallbackModels: (prefs['ai_fallback_models'] ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList(),
        liveModel: prefs['ai_live_model'] ?? 'gemini-3.8-live',
        mode: prefs['ai_mode'] ?? 'auto',
      );

  // ------------------------------------------------------------ assistant

  /// Sends a message to the assistant. Returns the reply text (for TTS).
  Future<String> send(String text, {bool fromVoice = false}) async {
    final input = text.trim();
    if (input.isEmpty || assistantBusy) return '';
    assistantBusy = true;
    assistantPartial = '';
    executor.source = fromVoice ? 'voice' : 'ai';
    notifyListeners();
    String reply;
    Map<String, Object?> meta = {};
    try {
      if (!hasApiKey) {
        reply = await _offline(input, reason: 'No Gemini API key yet (add one in Settings).');
        meta = {'offline': true};
        await repo.addMessage('user', input, meta: fromVoice ? {'voice': true} : null);
      } else {
        try {
          final r = await engine.respond(input, _aiConfig, onPartial: (p) {
            assistantPartial = p;
            notifyListeners();
          });
          reply = r.text;
          await repo.addMessage('user', input, meta: fromVoice ? {'voice': true} : null);
          final actionIds = <String>[];
          for (final a in r.pending) {
            pending[a.id] = a;
            actionIds.add(a.id);
          }
          meta = {
            'via': r.via,
            if (r.toolCalls > 0) 'tools': r.toolCalls,
            if (actionIds.isNotEmpty) 'actions': actionIds,
            if (r.createdTaskIds.isNotEmpty) 'created': r.createdTaskIds,
          };
        } on GeminiError catch (e) {
          await repo.addMessage('user', input, meta: fromVoice ? {'voice': true} : null);
          if (e.isNetwork || (e.canFallback && executor.calls == 0)) {
            reply = await _offline(input, reason: e.friendly);
            meta = {'offline': true};
          } else {
            reply = e.friendly;
            meta = {'error': true};
          }
        }
      }
      await repo.addMessage('assistant', reply, meta: meta);
    } catch (e) {
      reply = 'Something went wrong: $e';
      await repo.addMessage('assistant', reply, meta: {'error': true});
    } finally {
      assistantBusy = false;
      assistantPartial = '';
    }
    await refresh();
    return reply;
  }

  /// Offline path: deterministic quick-add parser (no AI involved).
  Future<String> _offline(String input, {required String reason}) async {
    final looksLikeQuestion = RegExp(r'^\s*(what|how|when|why|which|who|show|list|plan|reschedule|delete|remove)\b', caseSensitive: false)
        .hasMatch(input);
    if (looksLikeQuestion) {
      return '$reason Offline I can only add tasks, e.g. "Call mom tomorrow 5pm 30m !high".';
    }
    final drafts = QuickParser().parseMany(input, source: 'quick');
    if (drafts.isEmpty) return '$reason I couldn\'t find a task in that.';
    final created = <Task>[];
    for (final d in drafts) {
      created.add(await createTask(d));
    }
    final names = created.map((t) => '"${t.title}"${t.dueAt != null ? ' (${fmtDue(t.dueAt!)})' : ''}').join(', ');
    return 'Added offline: $names. $reason';
  }

  // ------------------------------------------------------- voice conversation

  static const liveVoices = {
    'Kore': 'Firm, clear',
    'Aoede': 'Breezy, warm',
    'Puck': 'Upbeat',
    'Charon': 'Informative, deep',
    'Fenrir': 'Excitable',
    'Leda': 'Youthful',
    'Orus': 'Firm, low',
    'Zephyr': 'Bright',
  };
  String get liveVoiceName => prefs['live_voice'] ?? 'Kore';

  /// Starts a continuous spoken conversation with Gemini Live. Returns null
  /// with [voiceStartError] set when it can't (no key, no mic permission).
  String? voiceStartError;
  Future<LiveVoiceSession?> startVoice() async {
    voiceStartError = null;
    if (!hasApiKey) {
      voiceStartError = 'Add your Gemini API key in Settings to talk with Kairo.';
      return null;
    }
    if (!await native.requestMicPermission()) {
      voiceStartError = 'Microphone permission is needed to talk. You can still type.';
      return null;
    }
    await liveVoice?.end();
    await voice.stopSpeaking();
    executor.resetTurn();
    executor.source = 'voice';
    final cfg = _aiConfig;
    final system = '${await engine.systemInstruction()}\n'
        'This is a live spoken conversation. Speak naturally and briefly, like a helpful person: no lists, no ids, '
        'no ISO timestamps (say "tomorrow at 5 pm"). Respond in the language the user speaks. '
        'If the user pauses mid-thought, wait for them rather than guessing. '
        'When something needs confirmation, tell them to tap Confirm on the card on screen.\n'
        'App data (JSON, for reference; call get_tasks for anything else): ${await engine.contextFor('')}';
    final session = LiveVoiceSession(
      audio: NativeVoiceAudio(native),
      apiKey: _apiKey!,
      model: cfg.liveModel,
      voiceName: liveVoiceName,
      systemInstruction: system,
      functionDeclarations: toolDeclarations,
      onTool: executor.execute,
      onTurn: (t) => _saveVoiceTurn(t, cfg.liveModel),
    );
    liveVoice = session;
    notifyListeners();
    await session.start();
    return session;
  }

  Future<void> _saveVoiceTurn(VoiceTurn t, String model) async {
    if (t.user.isNotEmpty) await repo.addMessage('user', t.user, meta: {'voice': true});
    final actionIds = <String>[];
    for (final a in executor.raised) {
      pending[a.id] = a;
      actionIds.add(a.id);
    }
    final created = [...executor.createdIds];
    executor.resetTurn();
    if (t.model.isNotEmpty || actionIds.isNotEmpty || created.isNotEmpty) {
      await repo.addMessage('assistant', t.model.isEmpty ? 'Done.' : t.model, meta: {
        'via': 'live:$model',
        'voice': true,
        if (t.toolCalls > 0) 'tools': t.toolCalls,
        if (actionIds.isNotEmpty) 'actions': actionIds,
        if (created.isNotEmpty) 'created': created,
      });
    }
    await refresh();
  }

  Future<void> endVoice() async {
    final s = liveVoice;
    liveVoice = null;
    await s?.end();
    executor.source = 'ai';
    notifyListeners();
  }

  Future<void> confirmAction(String id) async {
    final a = pending.remove(id);
    if (a == null) return;
    String result;
    try {
      result = await a.run();
    } catch (e) {
      result = 'Could not complete: $e';
    }
    await repo.addMessage('action', result, meta: {'resolved': id});
    await refresh();
  }

  Future<void> dismissAction(String id) async {
    final a = pending.remove(id);
    if (a == null) return;
    await repo.addMessage('action', 'Cancelled: ${a.title}', meta: {'resolved': id});
    await refresh();
  }

  Future<void> clearChat() async {
    pending.clear();
    await repo.clearConversation();
    await refresh();
  }

  /// AI goal breakdown → subtasks (structured JSON output). Falls back to the
  /// assistant (tool calling, works over Live) when structured output fails.
  Future<String> breakdown(Task t) async {
    if (!hasApiKey) return 'Add a Gemini API key in Settings to use AI breakdown.';
    try {
      final r = await engine.breakdown(t, _aiConfig);
      final v = TaskValidator();
      final subs = v.subtasks(r['subtasks']);
      if (subs.isEmpty) return 'Gemini returned no usable steps.';
      await repo.addSubtasks(t.id, subs);
      final total = r['total_minutes'];
      if (t.estimatedMinutes == null && total is num && total > 0) {
        await repo.updateTask(t.copyWith(estimatedMinutes: v.estimate(total)));
      }
      await refresh();
      final tip = r['tip'];
      return 'Added ${subs.length} steps.${tip is String && tip.isNotEmpty ? ' Tip: $tip' : ''}';
    } on GeminiError catch (e) {
      if (e.canFallback) {
        final reply = await send('Break the task "${t.title}" (id ${t.id}) into 3-8 concrete subtasks using update_task add_subtasks.');
        return reply;
      }
      return e.friendly;
    } on ValidationError catch (e) {
      return 'Gemini returned invalid steps: ${e.message}';
    }
  }

  @override
  void dispose() {
    liveVoice?.end();
    voice.dispose();
    super.dispose();
  }
}

/// Exposes [AppState] to the widget tree and rebuilds dependents on change.
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
