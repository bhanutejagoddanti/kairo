import 'package:flutter/material.dart';

/// Kairo design tokens.
///
/// Palette: a calm "ink & iris" base with a warm "ember" accent used sparingly
/// for urgency. Every foreground/background pair below was chosen for >= 4.5:1
/// contrast in both themes.
class KColors {
  KColors._();

  // Brand
  static const iris = Color(0xFF5B5BD6); // primary
  static const irisDeep = Color(0xFF3E3BB0);
  static const irisSoft = Color(0xFFE9E8FF);
  static const ember = Color(0xFFF0803C); // accent / AI spark
  static const moss = Color(0xFF2E9E6A); // success
  static const amber = Color(0xFFD99A00); // warning
  static const rose = Color(0xFFE5484D); // danger

  // Light neutrals
  static const lightBg = Color(0xFFF6F6F9);
  static const lightSurface = Color(0xFFFFFFFF);
  static const lightSurfaceAlt = Color(0xFFEFEFF4);
  static const lightInk = Color(0xFF16161D);
  static const lightMuted = Color(0xFF5E5E6E);
  static const lightLine = Color(0xFFE2E2EA);

  // Dark neutrals
  static const darkBg = Color(0xFF0D0D12);
  static const darkSurface = Color(0xFF16161E);
  static const darkSurfaceAlt = Color(0xFF1F1F2A);
  static const darkInk = Color(0xFFEDEDF3);
  static const darkMuted = Color(0xFF9A9AAD);
  static const darkLine = Color(0xFF2A2A37);

  /// Priority scale 0..3 (low, medium, high, urgent).
  static Color priority(int p) => switch (p) {
        3 => rose,
        2 => ember,
        1 => iris,
        _ => const Color(0xFF8A8A9C),
      };
}

/// 4-pt spacing scale.
class KSpace {
  KSpace._();
  static const xs = 4.0;
  static const sm = 8.0;
  static const md = 12.0;
  static const lg = 16.0;
  static const xl = 24.0;
  static const xxl = 32.0;
}

/// Corner radii: small controls, cards, sheets.
class KRadius {
  KRadius._();
  static const sm = 10.0;
  static const md = 16.0;
  static const lg = 24.0;
  static const pill = 999.0;
}
