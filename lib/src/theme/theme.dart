/// DriveTuner design system: a calm, hardware-tool aesthetic.
///
/// Paper & ink neutrals, one burnt-orange accent, hairline borders instead
/// of shadows, sentence-case type, quick 200ms motion. Light and dark.
library;

import 'package:flutter/material.dart';

abstract final class Tokens {
  // Accent (burnt orange) and semantics.
  static const accent = Color(0xFFC2410C);
  static const accentDark = Color(0xFFF97316);
  static const success = Color(0xFF2F9E44);
  static const successDark = Color(0xFF51CF66);
  static const danger = Color(0xFFC92A2A);
  static const dangerDark = Color(0xFFFF6B6B);

  // Light neutrals.
  static const paper = Color(0xFFF7F5F1);
  static const surface = Color(0xFFFFFFFF);
  static const ink = Color(0xFF1B1D21);
  static const inkMuted = Color(0xFF6E6A63);
  static const hairline = Color(0xFFE5E1DA);

  // Dark neutrals.
  static const paperDark = Color(0xFF141518);
  static const surfaceDark = Color(0xFF1C1E23);
  static const inkDark = Color(0xFFECEAE6);
  static const inkMutedDark = Color(0xFF9B978F);
  static const hairlineDark = Color(0xFF2C2E34);

  static const radius = 14.0;
  static const motion = Duration(milliseconds: 220);
  static const curve = Curves.easeOutCubic;
}

/// Convenience accessors resolved against the current brightness.
extension ThemeTokens on ThemeData {
  bool get _dark => brightness == Brightness.dark;
  Color get accent => _dark ? Tokens.accentDark : Tokens.accent;
  Color get success => _dark ? Tokens.successDark : Tokens.success;
  Color get danger => _dark ? Tokens.dangerDark : Tokens.danger;
  Color get paper => _dark ? Tokens.paperDark : Tokens.paper;
  Color get surface2 => _dark ? Tokens.surfaceDark : Tokens.surface;
  Color get ink => _dark ? Tokens.inkDark : Tokens.ink;
  Color get inkMuted => _dark ? Tokens.inkMutedDark : Tokens.inkMuted;
  Color get hairline => _dark ? Tokens.hairlineDark : Tokens.hairline;
}

ThemeData buildTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final accent = dark ? Tokens.accentDark : Tokens.accent;
  final paper = dark ? Tokens.paperDark : Tokens.paper;
  final surface = dark ? Tokens.surfaceDark : Tokens.surface;
  final ink = dark ? Tokens.inkDark : Tokens.ink;
  final inkMuted = dark ? Tokens.inkMutedDark : Tokens.inkMuted;
  final hairline = dark ? Tokens.hairlineDark : Tokens.hairline;

  final scheme = ColorScheme(
    brightness: brightness,
    primary: accent,
    onPrimary: dark ? const Color(0xFF1B0D02) : Colors.white,
    secondary: accent,
    onSecondary: Colors.white,
    error: dark ? Tokens.dangerDark : Tokens.danger,
    onError: Colors.white,
    surface: surface,
    onSurface: ink,
    surfaceContainerHighest: paper,
    outline: hairline,
    onSurfaceVariant: inkMuted,
  );

  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(Tokens.radius),
    side: BorderSide(color: hairline),
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    splashFactory: InkSparkle.splashFactory,
    fontFamilyFallback: const ['Roboto', 'Noto Sans Hebrew', 'Noto Sans'],
    appBarTheme: AppBarTheme(
      backgroundColor: paper,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        color: ink,
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
      ),
    ),
    cardTheme: CardThemeData(
      color: surface,
      elevation: 0,
      shape: shape,
      margin: EdgeInsets.zero,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      showDragHandle: true,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: surface,
      indicatorColor: accent.withValues(alpha: dark ? 0.22 : 0.12),
      elevation: 0,
      height: 68,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ink),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: accent,
        minimumSize: const Size(48, 48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: ink,
        minimumSize: const Size(48, 48),
        side: BorderSide(color: hairline),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: accent,
        textStyle: const TextStyle(fontWeight: FontWeight.w600),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: paper,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: hairline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: hairline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: accent, width: 1.6),
      ),
      hintStyle: TextStyle(color: inkMuted, fontSize: 14),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2A2C32) : ink,
      contentTextStyle: TextStyle(
        color: dark ? Tokens.inkDark : Colors.white,
        fontSize: 14,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    dividerTheme: DividerThemeData(color: hairline, thickness: 1, space: 1),
    listTileTheme: ListTileThemeData(iconColor: inkMuted),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: accent,
      linearTrackColor: hairline,
      circularTrackColor: hairline,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStatePropertyAll(surface),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? accent : hairline,
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
  );
}
