import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../core/utils/dates.dart';
import '../../core/voice/voice_controller.dart';
import 'voice_screen.dart';
import '../../shared/models/models.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import '../../shared/widgets/common.dart';
import '../settings/settings_screen.dart';
import '../tasks/task_detail_screen.dart';

/// AI Assistant: text + push-to-talk voice, confirmation cards for
/// destructive / major actions, spoken replies.
class AssistantScreen extends StatefulWidget {
  const AssistantScreen({super.key});

  @override
  State<AssistantScreen> createState() => _AssistantScreenState();
}

class _AssistantScreenState extends State<AssistantScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  int _lastCount = 0;

  static const _suggestions = [
    'I need to prepare for GATE, complete my Flutter project, and practice coding tomorrow.',
    'Plan my day',
    'What\'s overdue?',
    'Move my missed tasks',
    'How productive was I this week?',
  ];

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent + 200, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _send(String text, {bool voice = false}) async {
    final s = AppScope.read(context);
    _input.clear();
    FocusScope.of(context).unfocus();
    final reply = await s.send(text, fromVoice: voice);
    if (voice && s.voiceReply && reply.isNotEmpty) await s.voice.speak(reply);
  }

  /// Mic: with a key, open the hands-free Gemini Live conversation; without
  /// one (or if Live is unreachable and the user picks it), on-device dictation.
  Future<void> _mic() async {
    final s = AppScope.read(context);
    final v = s.voice;
    if (v.listening) {
      await v.stop();
      return;
    }
    if (s.hasApiKey) {
      final exit = await VoiceScreen.open(context);
      if (exit != VoiceExit.dictate || !mounted) return;
    }
    await _dictate();
  }

  Future<void> _dictate() async {
    final v = AppScope.read(context).voice;
    final text = await v.listen();
    if (!mounted) return;
    if (text != null && text.isNotEmpty) {
      await _send(text, voice: true);
    } else if (v.error != null) {
      toast(context, v.error!);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final msgs = s.messages;
    if (msgs.length != _lastCount || s.assistantBusy) {
      _lastCount = msgs.length;
      _scrollToEnd();
    }
    final resolved = {for (final m in msgs) if (m.meta['resolved'] is String) m.meta['resolved'] as String};

    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          const SparkIcon(size: 18),
          const SizedBox(width: KSpace.sm),
          const Text('Assistant'),
          const SizedBox(width: KSpace.sm),
          if (!s.hasApiKey)
            Flexible(
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: KColors.amber.withValues(alpha: .15), borderRadius: BorderRadius.circular(KRadius.pill)),
                child: const Text('Offline mode',
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: KColors.amber, fontWeight: FontWeight.w600)),
              ),
            ),
        ]),
        actions: [
          if (msgs.isNotEmpty)
            IconButton(
              tooltip: 'Clear conversation',
              icon: const Icon(Icons.delete_sweep_outlined),
              onPressed: () async {
                final ok = await showDialog<bool>(
                  context: context,
                  builder: (ctx) => AlertDialog(
                    title: const Text('Clear conversation?'),
                    content: const Text('Chat history is deleted. Your tasks are not affected.'),
                    actions: [
                      TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                      FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Clear')),
                    ],
                  ),
                );
                if (ok == true) await s.clearChat();
              },
            ),
        ],
      ),
      body: Column(children: [
        if (!s.hasApiKey)
          MaterialBanner(
            content: const Text('Add your Gemini API key to unlock AI planning. Until then, quick-add works offline.'),
            leading: const Icon(Icons.key_rounded),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
                child: const Text('Add key'),
              ),
            ],
          ),
        Expanded(
          child: msgs.isEmpty && !s.assistantBusy
              ? ListView(padding: const EdgeInsets.all(KSpace.xl), children: [
                  const SizedBox(height: KSpace.lg),
                  const Center(child: Illustration(ArtKind.chat, size: 150)),
                  const SizedBox(height: KSpace.lg),
                  Text('What\'s on your plate?', style: t.titleLarge, textAlign: TextAlign.center),
                  const SizedBox(height: KSpace.xs),
                  Text('Describe tasks naturally. Kairo extracts deadlines, priorities, durations and steps, then finds time for them.',
                      style: t.bodySmall, textAlign: TextAlign.center),
                  const SizedBox(height: KSpace.xl),
                  for (final q in _suggestions)
                    Padding(
                      padding: const EdgeInsets.only(bottom: KSpace.sm),
                      child: KCard(
                        padding: const EdgeInsets.symmetric(horizontal: KSpace.lg, vertical: KSpace.md),
                        onTap: () => _send(q),
                        child: Row(children: [
                          Expanded(child: Text(q, style: t.bodyMedium)),
                          Icon(Icons.north_east_rounded, size: 16, color: cs.onSurfaceVariant),
                        ]),
                      ),
                    ),
                ])
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.sm, KSpace.lg, KSpace.lg),
                  itemCount: msgs.length + (s.assistantBusy ? 1 : 0),
                  itemBuilder: (_, i) {
                    if (i == msgs.length) return _Thinking(partial: s.assistantPartial);
                    final m = msgs[i];
                    final actions = (m.meta['actions'] as List?)?.whereType<String>().toList() ?? const <String>[];
                    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      _Bubble(m: m),
                      for (final id in actions)
                        if (s.pending[id] != null)
                          ActionCard(id: id)
                        else if (!resolved.contains(id))
                          Padding(
                            padding: const EdgeInsets.only(left: KSpace.sm, bottom: KSpace.sm),
                            child: Text('This confirmation expired (app restarted). Ask again if needed.', style: t.bodySmall),
                          ),
                      if (m.meta['created'] is List)
                        Padding(
                          padding: const EdgeInsets.only(bottom: KSpace.md),
                          child: Wrap(spacing: KSpace.sm, runSpacing: KSpace.xs, children: [
                            for (final id in (m.meta['created'] as List).whereType<String>())
                              if (s.taskById(id) != null)
                                ActionChip(
                                  avatar: const Icon(Icons.check_circle_outline_rounded, size: 16),
                                  label: Text(s.taskById(id)!.title, overflow: TextOverflow.ellipsis),
                                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => TaskDetailScreen(taskId: id))),
                                ),
                          ]),
                        ),
                    ]);
                  },
                ),
        ),
        ListenableBuilder(listenable: s.voice, builder: (_, __) => _InputBar(controller: _input, voice: s.voice, busy: s.assistantBusy, onSend: _send, onMic: _mic)),
      ]),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.m});
  final ChatMessage m;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final user = m.role == 'user';
    final action = m.role == 'action';
    final err = m.meta['error'] == true;
    if (action) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: KSpace.sm),
        child: Row(children: [
          Icon(Icons.task_alt_rounded, size: 16, color: cs.onSurfaceVariant),
          const SizedBox(width: KSpace.sm),
          Expanded(child: Text(m.content, style: t.bodySmall)),
        ]),
      );
    }
    final via = m.meta['via'] as String?;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .82),
        child: Container(
          margin: const EdgeInsets.only(bottom: KSpace.sm),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: user ? cs.primary : (err ? KColors.rose.withValues(alpha: .1) : cs.surface),
            border: user ? null : Border.all(color: cs.outlineVariant),
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(user ? 18 : 4),
              bottomRight: Radius.circular(user ? 4 : 18),
            ),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (m.meta['voice'] == true)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Icon(Icons.mic_rounded, size: 13, color: cs.onPrimary.withValues(alpha: .8)),
              ),
            SelectableText(m.content, style: t.bodyMedium?.copyWith(color: user ? cs.onPrimary : cs.onSurface)),
            if (!user && (via != null || m.meta['offline'] == true))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  m.meta['offline'] == true ? 'offline · ${fmtTime(m.createdAt)}' : '${via!.replaceFirst('live:', 'live · ')} · ${fmtTime(m.createdAt)}',
                  style: t.labelSmall?.copyWith(fontSize: 10, letterSpacing: 0),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

class ActionCard extends StatefulWidget {
  const ActionCard({super.key, required this.id});
  final String id;
  @override
  State<ActionCard> createState() => ActionCardState();
}

class ActionCardState extends State<ActionCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final a = s.pending[widget.id];
    if (a == null) return const SizedBox.shrink();
    final t = Theme.of(context).textTheme;
    final c = a.destructive ? KColors.rose : Theme.of(context).colorScheme.primary;
    return Container(
      margin: const EdgeInsets.only(bottom: KSpace.md),
      padding: const EdgeInsets.all(KSpace.lg),
      decoration: BoxDecoration(
        color: c.withValues(alpha: .08),
        borderRadius: BorderRadius.circular(KRadius.md),
        border: Border.all(color: c.withValues(alpha: .35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(a.destructive ? Icons.warning_amber_rounded : Icons.event_repeat_rounded, color: c, size: 20),
          const SizedBox(width: KSpace.sm),
          Expanded(child: Text(a.title, style: t.titleSmall)),
        ]),
        const SizedBox(height: KSpace.sm),
        Text(a.detail, style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurface, height: 1.5)),
        const SizedBox(height: KSpace.md),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(onPressed: _busy ? null : () => s.dismissAction(a.id), child: const Text('Cancel')),
          const SizedBox(width: KSpace.sm),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: c, minimumSize: const Size(0, 40)),
            onPressed: _busy
                ? null
                : () async {
                    setState(() => _busy = true);
                    await s.confirmAction(a.id);
                  },
            child: Text(a.confirmLabel),
          ),
        ]),
      ]),
    );
  }
}

class _Thinking extends StatelessWidget {
  const _Thinking({required this.partial});
  final String partial;
  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: KSpace.sm),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        const SizedBox(width: KSpace.md),
        Expanded(child: Text(partial.isEmpty ? 'Thinking and organising…' : partial, style: t.bodySmall)),
      ]),
    );
  }
}

class _InputBar extends StatelessWidget {
  const _InputBar({required this.controller, required this.voice, required this.busy, required this.onSend, required this.onMic});
  final TextEditingController controller;
  final VoiceController voice;
  final bool busy;
  final void Function(String) onSend;
  final VoidCallback onMic;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final listening = voice.listening;
    return Container(
      decoration: BoxDecoration(color: cs.surface, border: Border(top: BorderSide(color: cs.outlineVariant))),
      padding: const EdgeInsets.fromLTRB(KSpace.md, KSpace.sm, KSpace.md, KSpace.sm),
      child: SafeArea(
        top: false,
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (listening)
            Padding(
              padding: const EdgeInsets.only(bottom: KSpace.sm),
              child: Row(children: [
                _LevelBars(level: voice.level),
                const SizedBox(width: KSpace.md),
                Expanded(child: Text(voice.partial.isEmpty ? 'Listening… tap the mic to finish' : voice.partial, style: t.bodyMedium, maxLines: 2, overflow: TextOverflow.ellipsis)),
                TextButton(onPressed: voice.cancel, child: const Text('Cancel')),
              ]),
            ),
          Row(children: [
            Expanded(
              child: TextField(
                controller: controller,
                enabled: !busy && !listening,
                minLines: 1,
                maxLines: 4,
                textCapitalization: TextCapitalization.sentences,
                textInputAction: TextInputAction.send,
                onSubmitted: (v) => v.trim().isEmpty ? null : onSend(v),
                decoration: InputDecoration(
                  hintText: busy ? 'Working on it…' : 'Ask or add tasks…',
                  contentPadding: const EdgeInsets.symmetric(horizontal: KSpace.lg, vertical: 12),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(24), borderSide: BorderSide.none),
                ),
              ),
            ),
            const SizedBox(width: KSpace.sm),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (_, v, __) {
                final hasText = v.text.trim().isNotEmpty;
                return Semantics(
                  button: true,
                  label: hasText ? 'Send' : (listening ? 'Stop listening' : 'Push to talk'),
                  child: GestureDetector(
                    onTap: busy ? null : (hasText ? () => onSend(v.text) : onMic),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 200),
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: listening ? KColors.ember : (busy ? cs.outlineVariant : cs.primary),
                        boxShadow: listening ? [BoxShadow(color: KColors.ember.withValues(alpha: .45), blurRadius: 8 + voice.level * 18, spreadRadius: voice.level * 6)] : null,
                      ),
                      child: Icon(hasText ? Icons.arrow_upward_rounded : (listening ? Icons.stop_rounded : Icons.mic_rounded), color: Colors.white),
                    ),
                  ),
                );
              },
            ),
          ]),
        ]),
      ),
    );
  }
}

class _LevelBars extends StatelessWidget {
  const _LevelBars({required this.level});
  final double level;
  @override
  Widget build(BuildContext context) {
    const shape = [.5, .8, 1.0, .7, .45];
    return Row(children: [
      for (final k in shape)
        AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          margin: const EdgeInsets.symmetric(horizontal: 1.5),
          width: 4,
          height: 6 + 18 * k * level,
          decoration: BoxDecoration(color: KColors.ember, borderRadius: BorderRadius.circular(2)),
        ),
    ]);
  }
}
