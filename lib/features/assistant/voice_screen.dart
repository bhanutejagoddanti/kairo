import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/ai/live_voice.dart';
import '../../core/theme/tokens.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';
import 'assistant_screen.dart' show ActionCard;

/// Result of the voice screen: `dictate` asks the caller to fall back to
/// on-device dictation (Gemini Live unreachable).
enum VoiceExit { done, dictate }

/// Full-screen, hands-free conversation with Kairo over Gemini Live.
/// Just talk: pauses are fine, talk over Kairo to interrupt, tap the orb to
/// stop it speaking.
class VoiceScreen extends StatefulWidget {
  const VoiceScreen({super.key});

  static Future<VoiceExit?> open(BuildContext context) =>
      Navigator.of(context).push<VoiceExit>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => const VoiceScreen()));

  @override
  State<VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<VoiceScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();
  final _scroll = ScrollController();
  LiveVoiceSession? _session;
  String? _startError;
  int _lastTurns = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    final s = AppScope.read(context);
    setState(() {
      _startError = null;
      _session = null;
    });
    final session = await s.startVoice();
    if (!mounted) {
      await s.endVoice();
      return;
    }
    setState(() {
      _session = session;
      _startError = session == null ? s.voiceStartError : null;
    });
  }

  Future<void> _close([VoiceExit exit = VoiceExit.done]) async {
    await AppScope.read(context).endVoice();
    if (mounted) Navigator.of(context).pop(exit);
  }

  @override
  void dispose() {
    _pulse.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _autoScroll(int turns) {
    if (turns == _lastTurns) return;
    _lastTurns = turns;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = AppScope.of(context);
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    final session = _session;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(tooltip: 'End conversation', icon: const Icon(Icons.close_rounded), onPressed: _close),
          title: Row(mainAxisSize: MainAxisSize.min, children: [
            const SparkIcon(size: 18, color: KColors.ember),
            const SizedBox(width: KSpace.sm),
            const Text('Talk to Kairo'),
          ]),
          actions: [
            Padding(
              padding: const EdgeInsets.only(right: KSpace.lg),
              child: Center(
                child: Text('Voice · ${s.liveVoiceName}', style: t.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: session == null
              ? _Starting(error: _startError, onRetry: _start, onClose: _close)
              : ListenableBuilder(
                  listenable: session,
                  builder: (context, _) {
                    _autoScroll(session.turns.length);
                    final pendingIds = s.pending.keys.toList();
                    return Column(children: [
                      Expanded(
                        child: ListView(
                          controller: _scroll,
                          padding: const EdgeInsets.fromLTRB(KSpace.lg, KSpace.sm, KSpace.lg, KSpace.lg),
                          children: [
                            for (final turn in session.turns) ...[
                              if (turn.user.isNotEmpty) _Caption(text: turn.user, mine: true),
                              if (turn.model.isNotEmpty) _Caption(text: turn.model, mine: false),
                            ],
                            if (session.userText.trim().isNotEmpty) _Caption(text: session.userText.trim(), mine: true, live: true),
                            if (session.modelText.trim().isNotEmpty) _Caption(text: session.modelText.trim(), mine: false, live: true),
                            for (final id in pendingIds) ActionCard(id: id),
                          ],
                        ),
                      ),
                      _Orb(session: session, pulse: _pulse),
                      const SizedBox(height: KSpace.md),
                      _StatusLine(session: session),
                      if (session.status == LiveStatus.error)
                        Padding(
                          padding: const EdgeInsets.only(top: KSpace.md),
                          child: Wrap(spacing: KSpace.sm, children: [
                            FilledButton.tonal(onPressed: _start, child: const Text('Try again')),
                            OutlinedButton(onPressed: () => _close(VoiceExit.dictate), child: const Text('Use dictation')),
                          ]),
                        ),
                      const SizedBox(height: KSpace.lg),
                      _Controls(
                        muted: session.muted,
                        enabled: session.active,
                        onMute: () => session.setMuted(!session.muted),
                        onEnd: _close,
                      ),
                      const SizedBox(height: KSpace.lg),
                    ]);
                  },
                ),
        ),
      ),
    );
  }
}

class _Starting extends StatelessWidget {
  const _Starting({required this.error, required this.onRetry, required this.onClose});
  final String? error;
  final VoidCallback onRetry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(KSpace.xl),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          if (error == null) ...[
            const SizedBox(width: 36, height: 36, child: CircularProgressIndicator(strokeWidth: 3)),
            const SizedBox(height: KSpace.lg),
            Text('Connecting…', style: t.titleMedium),
          ] else ...[
            const Illustration(ArtKind.voice, size: 150),
            const SizedBox(height: KSpace.lg),
            Text(error!, textAlign: TextAlign.center, style: t.bodyLarge),
            const SizedBox(height: KSpace.lg),
            Wrap(spacing: KSpace.sm, children: [
              FilledButton.tonal(onPressed: onRetry, child: const Text('Try again')),
              OutlinedButton(onPressed: onClose, child: const Text('Close')),
            ]),
          ],
        ]),
      ),
    );
  }
}

class _Caption extends StatelessWidget {
  const _Caption({required this.text, required this.mine, this.live = false});
  final String text;
  final bool mine;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final t = Theme.of(context).textTheme;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * .8),
        margin: const EdgeInsets.only(bottom: KSpace.sm),
        padding: const EdgeInsets.symmetric(horizontal: KSpace.md, vertical: KSpace.sm + 2),
        decoration: BoxDecoration(
          color: mine ? cs.primary.withValues(alpha: live ? .18 : .28) : cs.surfaceContainerHighest.withValues(alpha: live ? .6 : 1),
          borderRadius: BorderRadius.circular(KRadius.md),
        ),
        child: Text(text, style: t.bodyMedium?.copyWith(fontStyle: live ? FontStyle.italic : FontStyle.normal, height: 1.4)),
      ),
    );
  }
}

/// Animated orb: breathes with the mic level while listening, ripples while
/// Kairo speaks, spins slowly while thinking. Tap to stop Kairo talking.
class _Orb extends StatelessWidget {
  const _Orb({required this.session, required this.pulse});
  final LiveVoiceSession session;
  final Animation<double> pulse;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: session.status == LiveStatus.speaking ? 'Stop Kairo speaking' : 'Voice activity',
      child: GestureDetector(
        onTap: session.interrupt,
        child: SizedBox(
          width: 190,
          height: 190,
          child: AnimatedBuilder(
            animation: pulse,
            builder: (_, __) => CustomPaint(painter: _OrbPainter(session.status, session.level, session.muted, pulse.value)),
          ),
        ),
      ),
    );
  }
}

class _OrbPainter extends CustomPainter {
  _OrbPainter(this.status, this.level, this.muted, this.t);
  final LiveStatus status;
  final double level;
  final bool muted;
  final double t;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final base = size.width * .28;
    final speaking = status == LiveStatus.speaking;
    final thinking = status == LiveStatus.thinking || status == LiveStatus.connecting || status == LiveStatus.reconnecting;
    final dead = status == LiveStatus.error || status == LiveStatus.ended;
    final a = dead || muted ? const Color(0xFF6B6B7B) : (speaking ? KColors.ember : KColors.iris);
    final b = dead || muted ? const Color(0xFF45454F) : (speaking ? const Color(0xFFFFB37A) : const Color(0xFF8E8CFF));

    // Ripples while speaking.
    if (speaking) {
      for (var i = 0; i < 3; i++) {
        final p = (t + i / 3) % 1.0;
        canvas.drawCircle(c, base + p * size.width * .22, Paint()..color = a.withValues(alpha: (1 - p) * .35));
      }
    }
    // Halo follows the microphone level while listening / hearing.
    final listening = status == LiveStatus.listening || status == LiveStatus.hearing;
    final halo = listening && !muted ? level : (thinking ? .15 + .1 * math.sin(t * 2 * math.pi) : .1);
    canvas.drawCircle(c, base * (1.15 + halo * .7), Paint()..color = a.withValues(alpha: .18));

    final r = base * (1 + (listening && !muted ? level * .18 : 0) + (speaking ? .05 * math.sin(t * 4 * math.pi) : 0));
    final rect = Rect.fromCircle(center: c, radius: r);
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..shader = SweepGradient(
          colors: [a, b, a],
          transform: GradientRotation(t * 2 * math.pi * (thinking ? 2 : .5)),
        ).createShader(rect),
    );
    // Soft highlight.
    canvas.drawCircle(
      c.translate(-r * .25, -r * .3),
      r * .45,
      Paint()..shader = RadialGradient(colors: [Colors.white.withValues(alpha: .35), Colors.white.withValues(alpha: 0)]).createShader(Rect.fromCircle(center: c.translate(-r * .25, -r * .3), radius: r * .45)),
    );
  }

  @override
  bool shouldRepaint(_OrbPainter o) => o.t != t || o.level != level || o.status != status || o.muted != muted;
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({required this.session});
  final LiveVoiceSession session;

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final (title, sub) = switch (session.status) {
      LiveStatus.connecting => ('Connecting…', ''),
      LiveStatus.listening => session.muted ? ('Muted', 'Tap the mic to unmute') : ('Listening', 'Just talk. Take your time.'),
      LiveStatus.hearing => ('Hearing you…', ''),
      LiveStatus.thinking => ('Thinking…', ''),
      LiveStatus.speaking => ('Kairo is speaking', 'Talk or tap the orb to interrupt'),
      LiveStatus.reconnecting => ('Reconnecting…', ''),
      LiveStatus.ended => ('Conversation ended', ''),
      LiveStatus.error => ('Voice stopped', session.error ?? ''),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: KSpace.xl),
      child: Column(children: [
        Text(title, style: t.titleMedium),
        if (sub.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(sub, textAlign: TextAlign.center, style: t.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
        ],
      ]),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({required this.muted, required this.enabled, required this.onMute, required this.onEnd});
  final bool muted;
  final bool enabled;
  final VoidCallback onMute;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return Row(mainAxisAlignment: MainAxisAlignment.center, children: [
      IconButton.filledTonal(
        tooltip: muted ? 'Unmute' : 'Mute',
        iconSize: 28,
        style: IconButton.styleFrom(minimumSize: const Size(60, 60)),
        onPressed: enabled ? onMute : null,
        icon: Icon(muted ? Icons.mic_off_rounded : Icons.mic_rounded),
      ),
      const SizedBox(width: KSpace.xl),
      IconButton.filled(
        tooltip: 'End conversation',
        iconSize: 30,
        style: IconButton.styleFrom(backgroundColor: KColors.rose, foregroundColor: Colors.white, minimumSize: const Size(72, 72)),
        onPressed: onEnd,
        icon: const Icon(Icons.call_end_rounded),
      ),
      const SizedBox(width: KSpace.xl),
      IconButton.filledTonal(
        tooltip: 'Type instead',
        iconSize: 28,
        style: IconButton.styleFrom(minimumSize: const Size(60, 60)),
        onPressed: onEnd,
        icon: const Icon(Icons.keyboard_rounded),
      ),
    ]);
  }
}
