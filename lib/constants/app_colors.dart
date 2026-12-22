import 'package:flutter/material.dart';

/// Wakil Legal Intelligence color palette.
///
/// A refined light monochrome foundation: pure white surfaces, neutral grays,
/// and black ink for focus states, badges, and motion highlights.
class AppColors {
  AppColors._();

  // Surface Hierarchy (pure white to subtle neutral elevations)
  static const Color surfacePure = Color(0xFFFFFFFF);
  static const Color surfaceCanvas = Color(0xFFF7F8FA);
  static const Color surfaceLow = Color(0xFFF2F4F7);
  static const Color surfaceContainer = Color(0xFFEDF0F4);
  static const Color surfaceHigh = Color(0xFFE4E8EE);
  static const Color surfaceHighest = Color(0xFFD9DEE7);

  // Primary Brand Ink
  static const Color primaryBlack = Color(0xFF0B0C0E);
  static const Color ink = Color(0xFF111318);
  static const Color inkSoft = Color(0xFF1D2129);

  // Monochrome accents (black ink + neutral grays)
  static const Color accent = Color(0xFF0B0C0E);
  static const Color accentDeep = Color(0xFF000000);
  static const Color accentSoft = Color(0xFFF0F0F2);
  static const Color accentGlow = Color(0xFFB8B8C0);

  static const Color emerald = Color(0xFF1F1F23);
  static const Color emeraldSoft = Color(0xFFEFEFF1);

  static const Color amber = Color(0xFF4A4A50);
  static const Color amberSoft = Color(0xFFF1F1F3);

  static const Color violet = Color(0xFF3A3A40);
  static const Color violetSoft = Color(0xFFEDEDF0);

  // Typography & Ink Hierarchy
  static const Color textPrimary = Color(0xFF14161A);
  static const Color textOnVariant = Color(0xFF444851);
  static const Color textSecondary = Color(0xFF5C6170);
  static const Color textMuted = Color(0xFF7C8291);

  // Outlines & Dividers
  static const Color outlineVariant = Color(0xFFD3D8E0);
  static const Color hairline = Color(0xFFE8EBF0);

  // Semantic Error Tokens
  static const Color crimsonError = Color(0xFFBA1A1A);
  static const Color onErrorContainer = Color(0xFF93000A);
  static const Color errorContainer = Color(0xFFFFDAD6);

  // Google 4-Color Brand Mark Tokens
  static const Color googleBlue = Color(0xFF4285F4);
  static const Color googleGreen = Color(0xFF34A853);
  static const Color googleYellow = Color(0xFFFBBC05);
  static const Color googleRed = Color(0xFFEA4335);

  // Semantic Aliases
  static const Color surfaceCard = surfacePure;
  static const Color surfaceBackground = surfaceCanvas;
  static const Color borderSubtle = hairline;
  static const Color crimsonRed = crimsonError;

  // Gradients
  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF1B1F2A), Color(0xFF050607)],
  );

  static const LinearGradient accentGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF2A2A2E), Color(0xFF000000)],
  );

  static const LinearGradient emeraldGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF3A3A3E), Color(0xFF101012)],
  );

  static const LinearGradient auroraGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      Color(0xFFF4F4F6),
      Color(0xFFFBFBFC),
      Color(0xFFFFFFFF),
    ],
  );

  // Soft Shadows
  static List<BoxShadow> softShadow({
    double alpha = 0.06,
    double blur = 24,
    double y = 10,
  }) {
    return <BoxShadow>[
      BoxShadow(
        color: primaryBlack.withValues(alpha: alpha),
        blurRadius: blur,
        offset: Offset(0, y),
      ),
    ];
  }

  static List<BoxShadow> accentShadow({double alpha = 0.28}) {
    return <BoxShadow>[
      BoxShadow(
        color: accent.withValues(alpha: alpha),
        blurRadius: 22,
        offset: const Offset(0, 10),
      ),
    ];
  }
}
