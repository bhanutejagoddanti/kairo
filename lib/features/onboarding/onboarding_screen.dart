import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';
import '../../shared/providers/app_state.dart';
import '../../shared/widgets/art.dart';

/// Three-step intro with original illustrations, then permissions.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _page = PageController();
  int _i = 0;

  static const _pages = [
    (ArtKind.chat, 'Just say what\'s on your mind', 'Type or talk naturally. Kairo turns "prep for GATE, finish my Flutter project and practice coding tomorrow" into clear tasks with deadlines, priorities and steps.'),
    (ArtKind.plan, 'A plan that fits your day', 'Tasks are placed into your free time automatically, with breaks, respecting deadlines and dependencies. Missed something? It gets rescheduled.'),
    (ArtKind.insights, 'Private, fast, offline-first', 'Everything lives on your device. Core features work without internet; AI uses your own Gemini key, stored encrypted.'),
  ];

  Future<void> _finish() async {
    final s = AppScope.read(context);
    await s.native.requestNotificationPermission();
    await s.setPref('onboarded', '1');
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final last = _i == _pages.length - 1;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(KSpace.xl, KSpace.lg, KSpace.sm, 0),
            child: Row(children: [
              const KairoLogo(size: 32),
              const SizedBox(width: 10),
              Text('Kairo', style: t.titleLarge),
              const Spacer(),
              if (!last) TextButton(onPressed: _finish, child: const Text('Skip')),
            ]),
          ),
          Expanded(
            child: PageView.builder(
              controller: _page,
              itemCount: _pages.length,
              onPageChanged: (i) => setState(() => _i = i),
              itemBuilder: (_, i) {
                final (art, title, body) = _pages[i];
                return Padding(
                  padding: const EdgeInsets.symmetric(horizontal: KSpace.xxl),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Illustration(art, size: 240),
                    const SizedBox(height: KSpace.xxl),
                    Text(title, style: t.headlineSmall, textAlign: TextAlign.center),
                    const SizedBox(height: KSpace.md),
                    Text(body, style: t.bodyLarge?.copyWith(color: cs.onSurfaceVariant), textAlign: TextAlign.center),
                  ]),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(KSpace.xl),
            child: Row(children: [
              for (var i = 0; i < _pages.length; i++)
                AnimatedContainer(
                  duration: const Duration(milliseconds: 220),
                  margin: const EdgeInsets.only(right: 6),
                  width: i == _i ? 22 : 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: i == _i ? cs.primary : cs.outlineVariant,
                    borderRadius: BorderRadius.circular(4),
                  ),
                ),
              const Spacer(),
              FilledButton(
                onPressed: last ? _finish : () => _page.nextPage(duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic),
                child: Text(last ? 'Get started' : 'Next'),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
