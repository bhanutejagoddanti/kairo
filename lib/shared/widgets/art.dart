import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../core/theme/tokens.dart';

/// Original vector artwork drawn with CustomPainter: zero asset bytes,
/// crisp at any density, and theme-aware.

/// The Kairo mark: rounded iris tile, a check whose rising stroke ends in an
/// AI spark. Same geometry as the Android adaptive icon (108-unit grid).
class KairoLogo extends StatelessWidget {
  const KairoLogo({super.key, this.size = 40, this.tile = true});
  final double size;
  final bool tile;

  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _LogoPainter(tile, Theme.of(context).colorScheme.primary),
      );
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.tile, this.color);
  final bool tile;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 108;
    canvas.scale(s);
    if (tile) {
      final r = RRect.fromRectAndRadius(const Rect.fromLTWH(0, 0, 108, 108), const Radius.circular(30));
      canvas.drawRRect(
        r,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF6E6EE6), Color(0xFF2F2C99)],
          ).createShader(const Rect.fromLTWH(0, 0, 108, 108)),
      );
    }
    final check = Path()
      ..moveTo(31, 57)
      ..lineTo(46, 72)
      ..lineTo(71, 44);
    canvas.drawPath(
      check,
      Paint()
        ..color = tile ? Colors.white : color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 11
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(sparkPath(const Offset(79, 30), 14), Paint()..color = const Color(0xFFFFB27A));
  }

  @override
  bool shouldRepaint(_LogoPainter old) => old.tile != tile || old.color != color;
}

/// Four-point "AI spark" star centred at [c] with radius [r].
Path sparkPath(Offset c, double r) {
  final k = r * 0.16;
  return Path()
    ..moveTo(c.dx, c.dy - r)
    ..quadraticBezierTo(c.dx + k, c.dy - k, c.dx + r, c.dy)
    ..quadraticBezierTo(c.dx + k, c.dy + k, c.dx, c.dy + r)
    ..quadraticBezierTo(c.dx - k, c.dy + k, c.dx - r, c.dy)
    ..quadraticBezierTo(c.dx - k, c.dy - k, c.dx, c.dy - r)
    ..close();
}

/// Small inline spark icon used to mark AI-generated content.
class SparkIcon extends StatelessWidget {
  const SparkIcon({super.key, this.size = 16, this.color});
  final double size;
  final Color? color;
  @override
  Widget build(BuildContext context) => CustomPaint(
        size: Size.square(size),
        painter: _SparkPainter(color ?? KColors.ember),
      );
}

class _SparkPainter extends CustomPainter {
  _SparkPainter(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawPath(sparkPath(c, size.width / 2), Paint()..color = color);
    canvas.drawPath(sparkPath(c + Offset(size.width * .36, -size.height * .3), size.width * .16),
        Paint()..color = color.withValues(alpha: .7));
  }

  @override
  bool shouldRepaint(_SparkPainter old) => old.color != color;
}

enum ArtKind { tasks, calendar, chat, done, plan, voice, insights }

/// Empty-state / onboarding illustrations. Composed from soft geometric
/// shapes in the brand palette so they feel consistent and stay tiny.
class Illustration extends StatelessWidget {
  const Illustration(this.kind, {super.key, this.size = 160});
  final ArtKind kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return CustomPaint(size: Size.square(size), painter: _ArtPainter(kind, cs, Theme.of(context).brightness == Brightness.dark));
  }
}

class _ArtPainter extends CustomPainter {
  _ArtPainter(this.kind, this.cs, this.dark);
  final ArtKind kind;
  final ColorScheme cs;
  final bool dark;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 200);
    final soft = Paint()..color = cs.primary.withValues(alpha: dark ? .16 : .10);
    final card = Paint()..color = dark ? const Color(0xFF23232F) : Colors.white;
    final line = Paint()
      ..color = cs.primary.withValues(alpha: .35)
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    final faint = Paint()
      ..color = cs.onSurfaceVariant.withValues(alpha: .25)
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round;
    final shadow = Paint()
      ..color = Colors.black.withValues(alpha: dark ? .35 : .07)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
    final ember = Paint()..color = KColors.ember;
    final iris = Paint()..color = cs.primary;
    final moss = Paint()..color = KColors.moss;

    // Backdrop blob
    canvas.drawCircle(const Offset(100, 104), 84, soft);
    canvas.drawCircle(const Offset(160, 48), 14, Paint()..color = KColors.ember.withValues(alpha: .18));
    canvas.drawCircle(const Offset(38, 160), 9, Paint()..color = cs.primary.withValues(alpha: .22));

    void cardAt(Rect r, {double radius = 16}) {
      final rr = RRect.fromRectAndRadius(r, Radius.circular(radius));
      canvas.drawRRect(rr.shift(const Offset(0, 6)), shadow);
      canvas.drawRRect(rr, card);
    }

    void checkBox(Offset o, bool done) {
      final r = RRect.fromRectAndRadius(Rect.fromCenter(center: o, width: 18, height: 18), const Radius.circular(6));
      if (done) {
        canvas.drawRRect(r, moss);
        final p = Path()
          ..moveTo(o.dx - 5, o.dy)
          ..lineTo(o.dx - 1.5, o.dy + 4)
          ..lineTo(o.dx + 5.5, o.dy - 4);
        canvas.drawPath(
            p,
            Paint()
              ..color = Colors.white
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.6
              ..strokeCap = StrokeCap.round);
      } else {
        canvas.drawRRect(
            r,
            Paint()
              ..color = cs.primary.withValues(alpha: .5)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 2.4);
      }
    }

    switch (kind) {
      case ArtKind.tasks:
      case ArtKind.done:
        cardAt(const Rect.fromLTWH(42, 40, 116, 128));
        for (var i = 0; i < 3; i++) {
          final y = 70.0 + i * 34;
          checkBox(Offset(64, y), kind == ArtKind.done || i == 0);
          canvas.drawLine(Offset(82, y - 4), Offset(kind == ArtKind.done ? 138 : 140 - i * 14, y - 4), i == 0 ? line : faint);
          canvas.drawLine(Offset(82, y + 6), Offset(112 - i * 6, y + 6), faint..strokeWidth = 4);
          faint.strokeWidth = 6;
        }
        canvas.drawPath(sparkPath(const Offset(154, 44), 15), ember);
        if (kind == ArtKind.done) {
          // confetti
          final rnd = math.Random(4);
          for (var i = 0; i < 9; i++) {
            final p = Offset(30 + rnd.nextDouble() * 140, 20 + rnd.nextDouble() * 30);
            canvas.drawCircle(p, 2.5 + rnd.nextDouble() * 2, i.isEven ? ember : iris);
          }
        }
      case ArtKind.calendar:
        cardAt(const Rect.fromLTWH(36, 44, 128, 118));
        canvas.drawRRect(RRect.fromRectAndCorners(const Rect.fromLTWH(36, 44, 128, 26), topLeft: const Radius.circular(16), topRight: const Radius.circular(16)), iris);
        canvas.drawLine(const Offset(64, 36), const Offset(64, 52), line..color = cs.primary);
        canvas.drawLine(const Offset(136, 36), const Offset(136, 52), line);
        line.color = cs.primary.withValues(alpha: .35);
        for (var r = 0; r < 3; r++) {
          for (var c = 0; c < 4; c++) {
            final o = Offset(56 + c * 29.0, 88 + r * 24.0);
            final hi = r == 1 && c == 2;
            canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center: o, width: 20, height: 14), const Radius.circular(5)),
                hi ? ember : (Paint()..color = cs.primary.withValues(alpha: .14)));
          }
        }
        canvas.drawPath(sparkPath(const Offset(158, 150), 14), ember);
      case ArtKind.chat:
      case ArtKind.voice:
        cardAt(const Rect.fromLTWH(30, 52, 104, 52), radius: 22);
        canvas.drawLine(const Offset(50, 72), const Offset(112, 72), faint);
        canvas.drawLine(const Offset(50, 86), const Offset(92, 86), faint);
        final bubble = RRect.fromRectAndRadius(const Rect.fromLTWH(74, 114, 100, 48), const Radius.circular(22));
        canvas.drawRRect(bubble.shift(const Offset(0, 6)), shadow);
        canvas.drawRRect(bubble, iris);
        if (kind == ArtKind.voice) {
          for (var i = 0; i < 7; i++) {
            final h = const <double>[10, 20, 30, 18, 26, 12, 8][i];
            canvas.drawLine(Offset(92 + i * 10.0, 138 - h / 2), Offset(92 + i * 10.0, 138 + h / 2),
                Paint()
                  ..color = Colors.white
                  ..strokeWidth = 5
                  ..strokeCap = StrokeCap.round);
          }
        } else {
          final w = Paint()
            ..color = Colors.white.withValues(alpha: .9)
            ..strokeWidth = 6
            ..strokeCap = StrokeCap.round;
          canvas.drawLine(const Offset(94, 132), const Offset(154, 132), w);
          canvas.drawLine(const Offset(94, 146), const Offset(132, 146), w);
        }
        canvas.drawPath(sparkPath(const Offset(160, 104), 15), ember);
      case ArtKind.plan:
        // timeline blocks
        cardAt(const Rect.fromLTWH(34, 38, 132, 128));
        final bars = [
          (const Rect.fromLTWH(72, 56, 70, 20), iris),
          (const Rect.fromLTWH(72, 84, 50, 20), Paint()..color = KColors.ember.withValues(alpha: .85)),
          (const Rect.fromLTWH(72, 112, 80, 20), moss),
          (const Rect.fromLTWH(72, 140, 40, 14), Paint()..color = cs.primary.withValues(alpha: .3)),
        ];
        for (final (r, p) in bars) {
          canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(7)), p);
        }
        for (var i = 0; i < 4; i++) {
          canvas.drawLine(Offset(50, 66.0 + i * 28), Offset(60, 66.0 + i * 28), faint..strokeWidth = 4);
        }
        faint.strokeWidth = 6;
        canvas.drawPath(sparkPath(const Offset(158, 40), 15), ember);
      case ArtKind.insights:
        cardAt(const Rect.fromLTWH(36, 46, 128, 116));
        final hs = const <double>[30, 52, 40, 70, 58, 84];
        for (var i = 0; i < hs.length; i++) {
          final r = Rect.fromLTWH(52 + i * 17.0, 146 - hs[i], 11, hs[i]);
          canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(5)),
              i == hs.length - 1 ? ember : (Paint()..color = cs.primary.withValues(alpha: .25 + i * .1)));
        }
        canvas.drawPath(sparkPath(const Offset(156, 50), 14), ember);
    }
  }

  @override
  bool shouldRepaint(_ArtPainter old) => old.kind != kind || old.cs != cs || old.dark != dark;
}
