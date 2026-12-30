import 'package:flutter/material.dart';

/// Boje i mere aplikacije (objašnjenje u docs/DESIGN.md). Ekrani koriste samo ovo.
class Boje extends ThemeExtension<Boje> {
  /// papirna etiketa sa najboljom cenom – jedino mesto gde se koristi
  final Color tag, onTag;
  final Color muted, line, soft;
  const Boje({required this.tag, required this.onTag, required this.muted, required this.line, required this.soft});

  static const dark = Boje(
    tag: Color(0xFFF6F1E4),
    onTag: Color(0xFF1B1A16),
    muted: Color(0xFFA7AEA9),
    line: Color(0xFF2A2E2B),
    soft: Color(0xFF1D201E),
  );
  static const light = Boje(
    tag: Color(0xFF14532D),
    onTag: Color(0xFFFBF8EF),
    muted: Color(0xFF5C645F),
    line: Color(0xFFE3E4DD),
    soft: Color(0xFFF0F0EA),
  );

  @override
  Boje copyWith() => this;
  @override
  Boje lerp(Boje? other, double t) => t < 0.5 || other == null ? this : other;
}

extension BojeX on BuildContext {
  Boje get boje => Theme.of(this).extension<Boje>()!;
  TextTheme get txt => Theme.of(this).textTheme;
  ColorScheme get cs => Theme.of(this).colorScheme;
}

/// razmaci: 4 / 8 / 16 / 32
const gapS = SizedBox(height: 8, width: 8);
const gapM = SizedBox(height: 16, width: 16);
const gapL = SizedBox(height: 32, width: 32);
const side = 16.0;

ThemeData ceneTheme(Brightness b) {
  final dark = b == Brightness.dark;
  final boje = dark ? Boje.dark : Boje.light;
  final bg = dark ? const Color(0xFF121413) : const Color(0xFFFAFAF7);
  final fg = dark ? const Color(0xFFF1F3EE) : const Color(0xFF171A18);
  final accent = dark ? const Color(0xFF4CC777) : const Color(0xFF17803D);
  final onAccent = dark ? const Color(0xFF06210F) : Colors.white;
  final cs = ColorScheme.fromSeed(seedColor: const Color(0xFF17803D), brightness: b).copyWith(
    primary: accent,
    onPrimary: onAccent,
    surface: bg,
    onSurface: fg,
    onSurfaceVariant: boje.muted,
    outline: boje.muted,
    outlineVariant: boje.line,
    surfaceContainerLowest: bg,
    surfaceContainerLow: dark ? const Color(0xFF262A27) : Colors.white, // donji listovi i prozori: najsvetliji
    surfaceContainer: bg,
    surfaceContainerHigh: dark ? const Color(0xFF262A27) : Colors.white,
    surfaceContainerHighest: boje.soft,
    secondaryContainer: dark ? const Color(0xFF2A322D) : const Color(0xFFE1EADF),
    onSecondaryContainer: fg,
    surfaceTint: Colors.transparent,
  );
  final base = ThemeData(colorScheme: cs, brightness: b, useMaterial3: true, scaffoldBackgroundColor: bg);
  final t = base.textTheme.apply(bodyColor: fg, displayColor: fg);
  return base.copyWith(
    extensions: [boje],
    textTheme: t.copyWith(
      headlineSmall: t.headlineSmall?.copyWith(fontWeight: FontWeight.w700, fontSize: 24, height: 1.2),
      titleLarge: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 20, height: 1.25),
      titleMedium: t.titleMedium?.copyWith(fontWeight: FontWeight.w600, fontSize: 16, height: 1.3, letterSpacing: 0),
      titleSmall: t.titleSmall?.copyWith(fontWeight: FontWeight.w600, fontSize: 14, letterSpacing: 0),
      bodyLarge: t.bodyLarge?.copyWith(fontSize: 16, height: 1.35, letterSpacing: 0),
      bodyMedium: t.bodyMedium?.copyWith(fontSize: 14, height: 1.4, letterSpacing: 0),
      bodySmall: t.bodySmall?.copyWith(fontSize: 13, height: 1.35, letterSpacing: 0, color: boje.muted),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: bg,
      surfaceTintColor: Colors.transparent,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: t.titleLarge?.copyWith(fontWeight: FontWeight.w700, fontSize: 22, color: fg),
    ),
    dividerTheme: DividerThemeData(color: boje.line, thickness: 1, space: 1),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: bg,
      elevation: 0,
      height: 68,
      indicatorColor: cs.secondaryContainer,
      labelTextStyle: WidgetStateProperty.resolveWith((s) => TextStyle(
          fontSize: 12,
          fontWeight: s.contains(WidgetState.selected) ? FontWeight.w700 : FontWeight.w500,
          color: s.contains(WidgetState.selected) ? fg : boje.muted)),
      iconTheme: WidgetStateProperty.resolveWith(
          (s) => IconThemeData(size: 24, color: s.contains(WidgetState.selected) ? accent : boje.muted)),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
          minimumSize: const Size(64, 52),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
          minimumSize: const Size(48, 48), textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
    ),
    chipTheme: ChipThemeData(
      showCheckmark: false,
      backgroundColor: boje.soft,
      selectedColor: cs.secondaryContainer,
      side: BorderSide.none,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: fg),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: boje.soft,
      hintStyle: TextStyle(color: boje.muted, fontWeight: FontWeight.w400),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide.none),
      focusedBorder:
          OutlineInputBorder(borderRadius: BorderRadius.circular(14), borderSide: BorderSide(color: accent, width: 1.5)),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
      side: BorderSide(color: boje.muted, width: 1.6),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: dark ? const Color(0xFF2E332F) : const Color(0xFF20241F),
      contentTextStyle: const TextStyle(color: Color(0xFFF1F3EE), fontSize: 14),
      actionTextColor: const Color(0xFF6FDB94),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: cs.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: cs.surfaceContainerLow,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
  );
}
