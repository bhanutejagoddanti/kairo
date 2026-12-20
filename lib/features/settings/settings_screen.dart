import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../core/utils/uuid.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _key = TextEditingController();
  bool _obscure = true;
  bool _testing = false;
  String? _keyStatus;
  bool? _notifOk;
  bool? _exactOk;

  @override
  void initState() {
    super.initState();
    _checkPerms();
  }

  Future<void> _checkPerms() async {
    final n = AppScope.read(context).native;
    final a = await n.notificationsEnabled();
    final b = await n.canScheduleExact();
    if (mounted) {
      setState(() {
        _notifOk = a;
        _exactOk = b;
      });
    }
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _saveKey(AppState s) async {
    final k = _key.text.trim();
    if (k.isEmpty) return;
    FocusScope.of(context).unfocus();
    await s.setApiKey(k);
    _key.clear();
    setState(() => _testing = true);
    final r = await s.testApiKey();
    if (mounted) {
      setState(() {
        _testing = false;
        _keyStatus = r;
      });
    }
  }

  Future<void> _pickVoice(AppState s) async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final e in AppState.liveVoices.entries)
              ListTile(
                leading: Icon(e.key == s.liveVoiceName ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded),
                title: Text(e.key),
                subtitle: Text(e.value),
                onTap: () => Navigator.pop(ctx, e.key),
              ),
          ],
        ),
      ),
    );
    if (picked != null) await s.setPref('live_voice', picked);
  }

  Future<void> _editText(AppState s, String pref, String title, {String hint = ''}) async {
    final c = TextEditingController(text: s.prefs[pref] ?? '');
    final v = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: TextField(controller: c, autofocus: true, decoration: InputDecoration(hintText: hint)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('Save')),
        ],
      ),
    );
    if (v != null) await s.setPref(pref, v);
  }

  Future<void> _pickNumber(AppState s, String pref, String title, List<int> options, String Function(int) label) async {
    final cur = int.tryParse(s.prefs[pref] ?? '');
    final v = await showModalBottomSheet<int>(
      context: context,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, children: [
          Padding(padding: const EdgeInsets.fromLTRB(KSpace.xl, 0, KSpace.xl, KSpace.sm), child: Text(title, style: Theme.of(ctx).textTheme.titleMedium)),
          for (final o in options)
            ListTile(
              title: Text(label(o)),
              trailing: o == cur ? const Icon(Icons.check_rounded) : null,
              onTap: () => Navigator.pop(ctx, o),
            ),
        ]),
      ),
    );
    if (v != null) await s.setPref(pref, '$v');
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final mode = s.prefs['ai_mode'] ?? 'auto';
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(padding: const EdgeInsets.only(bottom: KSpace.xxl), children: [
        // ---------------- AI
        const SectionHeader('Gemini AI'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: KSpace.lg),
          child: KCard(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                const SparkIcon(size: 18),
                const SizedBox(width: KSpace.sm),
                Text('API key', style: t.titleSmall),
                const Spacer(),
                if (s.hasApiKey)
                  Text(s.maskedKey, style: t.labelMedium)
                else
                  Text('Not set', style: t.labelMedium?.copyWith(color: KColors.amber)),
              ]),
              const SizedBox(height: KSpace.sm),
              Text(
                'Paste a key from Google AI Studio (aistudio.google.com). It is encrypted with the Android Keystore, '
                'never leaves this device except to call Gemini, and is excluded from backups.',
                style: t.bodySmall,
              ),
              const SizedBox(height: KSpace.md),
              TextField(
                controller: _key,
                obscureText: _obscure,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: s.hasApiKey ? 'Replace key' : 'Paste API key',
                  suffixIcon: IconButton(icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded), onPressed: () => setState(() => _obscure = !_obscure)),
                ),
                onSubmitted: (_) => _saveKey(s),
              ),
              const SizedBox(height: KSpace.md),
              Wrap(spacing: KSpace.sm, runSpacing: KSpace.sm, children: [
                FilledButton(onPressed: () => _saveKey(s), child: const Text('Save key')),
                if (s.hasApiKey)
                  OutlinedButton(
                    onPressed: _testing
                        ? null
                        : () async {
                            setState(() => _testing = true);
                            final r = await s.testApiKey();
                            if (mounted) {
                              setState(() {
                                _testing = false;
                                _keyStatus = r;
                              });
                            }
                          },
                    child: const Text('Test connection'),
                  ),
                if (s.hasApiKey)
                  TextButton(
                    onPressed: () async {
                      await s.setApiKey('');
                      setState(() => _keyStatus = 'Key removed.');
                    },
                    child: const Text('Remove'),
                  ),
              ]),
              if (_testing) const Padding(padding: EdgeInsets.only(top: KSpace.md), child: LinearProgressIndicator()),
              if (_keyStatus != null) Padding(padding: const EdgeInsets.only(top: KSpace.sm), child: Text(_keyStatus!, style: t.bodySmall?.copyWith(color: cs.onSurface))),
            ]),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.memory_rounded),
          title: const Text('Primary model'),
          subtitle: Text(s.prefs['ai_model'] ?? ''),
          onTap: () => _editText(s, 'ai_model', 'Primary model', hint: 'gemini-flash-latest'),
        ),
        ListTile(
          leading: const Icon(Icons.alt_route_rounded),
          title: const Text('Fallback models'),
          subtitle: Text((s.prefs['ai_fallback_models'] ?? '').isEmpty ? 'None' : s.prefs['ai_fallback_models']!),
          onTap: () => _editText(s, 'ai_fallback_models', 'Fallback models (comma separated)', hint: 'gemini-3.5-flash-lite'),
        ),
        ListTile(
          leading: const Icon(Icons.stream_rounded),
          title: const Text('Live API model'),
          subtitle: Text('${s.prefs['ai_live_model'] ?? ''} · voice conversations, and fallback when the others are out of quota'),
          onTap: () => _editText(s, 'ai_live_model', 'Live API model', hint: 'gemini-3.8-live'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: KSpace.lg, vertical: KSpace.sm),
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'auto', label: Text('Auto')),
              ButtonSegment(value: 'rest', label: Text('Standard only')),
              ButtonSegment(value: 'live', label: Text('Live only')),
            ],
            selected: {mode},
            onSelectionChanged: (v) => s.setPref('ai_mode', v.first),
          ),
        ),

        // ---------------- Scheduling
        const SectionHeader('Scheduling'),
        SwitchListTile(
          secondary: const Icon(Icons.auto_mode_rounded),
          title: const Text('Auto-schedule new tasks'),
          subtitle: const Text('Place tasks with an estimate into free time when there are no conflicts'),
          value: s.prefs['auto_schedule'] != '0',
          onChanged: (v) => s.setPref('auto_schedule', v ? '1' : '0'),
        ),
        ListTile(
          leading: const Icon(Icons.coffee_rounded),
          title: const Text('Break between blocks'),
          subtitle: Text('${s.prefs['break_minutes'] ?? '10'} minutes'),
          onTap: () => _pickNumber(s, 'break_minutes', 'Break between blocks', const [0, 5, 10, 15, 20, 30], (v) => v == 0 ? 'No break' : '$v minutes'),
        ),
        ListTile(
          leading: const Icon(Icons.work_history_outlined),
          title: const Text('Working hours'),
          subtitle: const Text('When Kairo may schedule tasks'),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AvailabilityScreen())),
        ),

        // ---------------- Reminders
        const SectionHeader('Reminders'),
        ListTile(
          leading: Icon(_notifOk == false ? Icons.notifications_off_outlined : Icons.notifications_active_outlined),
          title: const Text('Notifications'),
          subtitle: Text(_notifOk == null ? '…' : (_notifOk! ? 'Allowed' : 'Blocked – tap to allow')),
          onTap: () async {
            await s.native.requestNotificationPermission();
            await _checkPerms();
          },
        ),
        ListTile(
          leading: const Icon(Icons.alarm_rounded),
          title: const Text('Exact reminder timing'),
          subtitle: Text(_exactOk == null ? '…' : (_exactOk! ? 'On' : 'Off – reminders may arrive a few minutes late to save battery')),
          onTap: () async {
            await s.native.openExactAlarmSettings();
          },
        ),
        ListTile(
          leading: const Icon(Icons.timer_outlined),
          title: const Text('Remind before deadline'),
          subtitle: Text('${s.prefs['reminder_lead_minutes'] ?? '15'} minutes'),
          onTap: () => _pickNumber(s, 'reminder_lead_minutes', 'Remind before deadline', const [5, 10, 15, 30, 60, 120], (v) => fmtMinutes(v)),
        ),
        ListTile(
          leading: const Icon(Icons.summarize_outlined),
          title: const Text('Daily summary'),
          subtitle: Text(((int.tryParse(s.prefs['daily_summary_hour'] ?? '') ?? -1) < 0) ? 'Off' : 'Every day at ${fmtTime(DateTime(2000, 1, 1, int.parse(s.prefs['daily_summary_hour']!)))}'),
          onTap: () => _pickNumber(s, 'daily_summary_hour', 'Daily summary', const [-1, 7, 8, 9, 18, 20, 21, 22], (v) => v < 0 ? 'Off' : fmtTime(DateTime(2000, 1, 1, v))),
        ),

        // ---------------- Voice
        const SectionHeader('Voice'),
        ListTile(
          leading: const Icon(Icons.graphic_eq_rounded),
          title: const Text('Kairo\'s voice'),
          subtitle: Text('${s.liveVoiceName} · ${AppState.liveVoices[s.liveVoiceName] ?? ''} (Gemini natural voice)'),
          onTap: () => _pickVoice(s),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.record_voice_over_outlined),
          title: const Text('Speak replies offline'),
          subtitle: const Text('Without an API key, read quick-add answers aloud with the phone\'s voice'),
          value: s.voiceReply,
          onChanged: (v) => s.setPref('voice_reply', v ? '1' : '0'),
        ),
        ListTile(
          leading: const Icon(Icons.translate_rounded),
          title: const Text('Speech language'),
          subtitle: Text((s.prefs['voice_locale'] ?? '').isEmpty ? 'Device default' : s.prefs['voice_locale']!),
          onTap: () async {
            await _editText(s, 'voice_locale', 'Language tag (e.g. en-IN, hi-IN, en-US). Empty = device default.');
            s.voice.locale = s.prefs['voice_locale'] ?? '';
          },
        ),

        // ---------------- Appearance
        const SectionHeader('Appearance'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: KSpace.lg),
          child: SegmentedButton<String>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto_rounded)),
              ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_rounded)),
              ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_rounded)),
            ],
            selected: {s.prefs['theme_mode'] ?? 'system'},
            onSelectionChanged: (v) => s.setPref('theme_mode', v.first),
          ),
        ),

        // ---------------- Data
        const SectionHeader('Data & privacy'),
        ListTile(
          leading: const Icon(Icons.forum_outlined),
          title: const Text('Clear assistant history'),
          subtitle: const Text('Tasks are kept'),
          onTap: () async {
            await s.clearChat();
            if (context.mounted) toast(context, 'Conversation cleared');
          },
        ),
        const SizedBox(height: KSpace.xl),
        Center(
          child: Column(children: [
            const KairoLogo(size: 44),
            const SizedBox(height: KSpace.sm),
            Text('Kairo · Smart To-Do AI', style: t.titleSmall),
            Text('v1.0.0 · Your data stays on this device', style: t.bodySmall),
          ]),
        ),
      ]),
    );
  }
}

/// Weekly working-hours editor (feeds the scheduler).
class AvailabilityScreen extends StatefulWidget {
  const AvailabilityScreen({super.key});
  @override
  State<AvailabilityScreen> createState() => _AvailabilityScreenState();
}

class _AvailabilityScreenState extends State<AvailabilityScreen> {
  List<AvailabilityWindow>? _w;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_w == null) {
      AppScope.read(context).repo.availability().then((v) => setState(() => _w = v));
    }
  }

  String _fmt(int m) => fmtTime(DateTime(2000, 1, 1, m ~/ 60, m % 60));

  Future<void> _edit(int weekday, [AvailabilityWindow? w]) async {
    final start = await showTimePicker(
      context: context,
      helpText: 'Start',
      initialTime: TimeOfDay(hour: (w?.startMinute ?? 540) ~/ 60, minute: (w?.startMinute ?? 540) % 60),
    );
    if (start == null || !mounted) return;
    final end = await showTimePicker(
      context: context,
      helpText: 'End',
      initialTime: TimeOfDay(hour: (w?.endMinute ?? 1020) ~/ 60, minute: (w?.endMinute ?? 1020) % 60),
    );
    if (end == null) return;
    final a = start.hour * 60 + start.minute, b = end.hour * 60 + end.minute;
    if (b <= a) {
      if (mounted) toast(context, 'End must be after start');
      return;
    }
    if (!mounted) return;
    final s = AppScope.read(context);
    setState(() {
      _w!.removeWhere((x) => x.id == w?.id);
      _w!.add(AvailabilityWindow(id: w?.id ?? uuidV4(), weekday: weekday, startMinute: a, endMinute: b));
      _w!.sort((x, y) => x.weekday != y.weekday ? x.weekday.compareTo(y.weekday) : x.startMinute.compareTo(y.startMinute));
    });
    await s.replaceAvailability(_w!);
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final w = _w;
    return Scaffold(
      appBar: AppBar(title: const Text('Working hours')),
      body: w == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.fromLTRB(KSpace.lg, 0, KSpace.lg, KSpace.xxl), children: [
              Text('Kairo only schedules tasks inside these windows. Add several per day to keep lunch or classes free.', style: t.bodySmall),
              const SizedBox(height: KSpace.md),
              for (var d = 1; d <= 7; d++)
                Padding(
                  padding: const EdgeInsets.only(bottom: KSpace.sm),
                  child: KCard(
                    padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.sm, KSpace.sm, KSpace.sm),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 92, child: Padding(padding: const EdgeInsets.only(top: 10), child: Text(weekdayLong(d), style: t.titleSmall))),
                      Expanded(
                        child: Wrap(spacing: KSpace.sm, runSpacing: KSpace.xs, children: [
                          for (final x in w.where((x) => x.weekday == d))
                            InputChip(
                              label: Text('${_fmt(x.startMinute)} – ${_fmt(x.endMinute)}'),
                              onPressed: () => _edit(d, x),
                              onDeleted: () async {
                                final s = AppScope.read(context);
                                setState(() => w.remove(x));
                                await s.replaceAvailability(w);
                              },
                            ),
                          if (!w.any((x) => x.weekday == d)) Padding(padding: const EdgeInsets.only(top: 10), child: Text('Day off', style: t.bodySmall)),
                        ]),
                      ),
                      IconButton(tooltip: 'Add window', icon: const Icon(Icons.add_rounded), onPressed: () => _edit(d)),
                    ]),
                  ),
                ),
            ]),
    );
  }
}
