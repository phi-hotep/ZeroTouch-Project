import 'package:flutter/material.dart';

/// "Command center" theme: dark-first (deep ink, teal aurora, frosted glass),
/// with a matching light theme. The brand teal (#0F6E56, the engine palette)
/// seeds both schemes.
///
/// Fonts are bundled (assets/fonts, see pubspec.yaml): Inter for text,
/// JetBrains Mono for ids and numbers.
class AppTheme {
  AppTheme._();

  static const Color seed = Color(0xFF0F6E56);
  static const String textFont = 'Inter';
  static const String monoFont = 'JetBrainsMono';

  static ThemeData get dark => _build(Brightness.dark, ZtTokens.dark);

  static ThemeData get light => _build(Brightness.light, ZtTokens.light);

  static ThemeData _build(Brightness b, ZtTokens t) {
    final isDark = b == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(seedColor: seed, brightness: b).copyWith(
      primary: t.accent,
      onPrimary: isDark ? const Color(0xFF00241A) : Colors.white,
      surface: t.background,
      error: t.leave,
    );

    final base = ThemeData(
      useMaterial3: true,
      brightness: b,
      colorScheme: scheme,
      scaffoldBackgroundColor: t.background,
      fontFamily: textFont,
    );
    final text = base.textTheme;

    final radius = BorderRadius.circular(14);
    return base.copyWith(
      textTheme: text.apply(
        bodyColor: t.textPrimary,
        displayColor: t.textPrimary,
      ),
      extensions: [t],
      dividerTheme: DividerThemeData(color: t.glassBorder, space: 1),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF13221E) : const Color(0xFF1C2B27),
          borderRadius: BorderRadius.circular(8),
        ),
        textStyle: const TextStyle(color: Colors.white, fontSize: 12),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: t.inputFill,
        labelStyle: TextStyle(color: t.textMuted),
        floatingLabelStyle: TextStyle(color: t.accent),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: t.glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: t.glassBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: t.accent, width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: t.leave),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: radius,
          borderSide: BorderSide(color: t.leave, width: 1.6),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 18),
          shape: RoundedRectangleBorder(borderRadius: radius),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: t.textPrimary,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          minimumSize: const Size(0, 50),
          side: BorderSide(color: t.glassBorder),
          shape: RoundedRectangleBorder(borderRadius: radius),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(foregroundColor: t.accent),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: isDark ? const Color(0xFF0C1A16) : Colors.white,
        // Explicit size: the unlocalized text theme carries no font sizes.
        titleTextStyle: text.headlineSmall?.copyWith(
          fontSize: 22,
          height: 1.3,
          color: t.textPrimary,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.4,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: t.glassBorder),
        ),
      ),
      checkboxTheme: CheckboxThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      snackBarTheme:
          const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    );
  }
}

/// Design tokens beyond the Material color scheme: the action colors shared
/// by the single-request form and roster sync (join teal, move amber, leave
/// rose), glass surfaces and the aurora background.
@immutable
class ZtTokens extends ThemeExtension<ZtTokens> {
  const ZtTokens({
    required this.background,
    required this.backgroundDeep,
    required this.accent,
    required this.accentAlt,
    required this.join,
    required this.move,
    required this.leave,
    required this.same,
    required this.error,
    required this.glassFill,
    required this.glassBorder,
    required this.inputFill,
    required this.textPrimary,
    required this.textMuted,
    required this.aurora,
    required this.isDark,
    this.mono = const TextStyle(
      fontFamily: AppTheme.monoFont,
      fontFamilyFallback: ['monospace'],
    ),
  });

  final Color background;
  final Color backgroundDeep;
  final Color accent;
  final Color accentAlt;
  final Color join;
  final Color move;
  final Color leave;
  final Color same;
  final Color error;
  final Color glassFill;
  final Color glassBorder;
  final Color inputFill;
  final Color textPrimary;
  final Color textMuted;
  final List<Color> aurora;
  final bool isDark;
  final TextStyle mono;

  static const dark = ZtTokens(
    background: Color(0xFF06110E),
    backgroundDeep: Color(0xFF030907),
    accent: Color(0xFF2FD3A6),
    accentAlt: Color(0xFF38C8F0),
    join: Color(0xFF2FD3A6),
    move: Color(0xFFF5B544),
    leave: Color(0xFFFF5D6C),
    same: Color(0xFF7F9590),
    error: Color(0xFFB794F6),
    glassFill: Color(0x0FFFFFFF),
    glassBorder: Color(0x1AFFFFFF),
    inputFill: Color(0x0AFFFFFF),
    textPrimary: Color(0xFFE8F3EF),
    textMuted: Color(0xFF8FA6A0),
    aurora: [Color(0xFF0F6E56), Color(0xFF0B5C70), Color(0xFF1E8C6E)],
    isDark: true,
  );

  static const light = ZtTokens(
    background: Color(0xFFF2F6F4),
    backgroundDeep: Color(0xFFE6EEEA),
    accent: Color(0xFF0F7A5F),
    accentAlt: Color(0xFF0E7490),
    join: Color(0xFF0F8A6A),
    move: Color(0xFFB7791F),
    leave: Color(0xFFD33A4A),
    same: Color(0xFF64748B),
    error: Color(0xFF7C3AED),
    glassFill: Color(0xB3FFFFFF),
    glassBorder: Color(0x1A0F2A24),
    inputFill: Color(0x99FFFFFF),
    textPrimary: Color(0xFF0D1F1A),
    textMuted: Color(0xFF5B6E69),
    aurora: [Color(0xFF7FDCC0), Color(0xFF9ADFF0), Color(0xFFB9EBD9)],
    isDark: false,
  );

  @override
  ZtTokens copyWith({TextStyle? mono}) => ZtTokens(
        background: background,
        backgroundDeep: backgroundDeep,
        accent: accent,
        accentAlt: accentAlt,
        join: join,
        move: move,
        leave: leave,
        same: same,
        error: error,
        glassFill: glassFill,
        glassBorder: glassBorder,
        inputFill: inputFill,
        textPrimary: textPrimary,
        textMuted: textMuted,
        aurora: aurora,
        isDark: isDark,
        mono: mono ?? this.mono,
      );

  @override
  ZtTokens lerp(ZtTokens? other, double t) {
    if (other == null) return this;
    Color c(Color a, Color b) => Color.lerp(a, b, t)!;
    return ZtTokens(
      background: c(background, other.background),
      backgroundDeep: c(backgroundDeep, other.backgroundDeep),
      accent: c(accent, other.accent),
      accentAlt: c(accentAlt, other.accentAlt),
      join: c(join, other.join),
      move: c(move, other.move),
      leave: c(leave, other.leave),
      same: c(same, other.same),
      error: c(error, other.error),
      glassFill: c(glassFill, other.glassFill),
      glassBorder: c(glassBorder, other.glassBorder),
      inputFill: c(inputFill, other.inputFill),
      textPrimary: c(textPrimary, other.textPrimary),
      textMuted: c(textMuted, other.textMuted),
      aurora: [
        for (var i = 0; i < aurora.length; i++) c(aurora[i], other.aurora[i]),
      ],
      isDark: t < 0.5 ? isDark : other.isDark,
      mono: TextStyle.lerp(mono, other.mono, t)!,
    );
  }
}

extension ZtThemeX on BuildContext {
  ZtTokens get zt => Theme.of(this).extension<ZtTokens>() ?? ZtTokens.dark;
  TextTheme get text => Theme.of(this).textTheme;

  /// Honors the OS "reduce motion" setting (and lets widget tests settle).
  bool get reduceMotion => MediaQuery.maybeDisableAnimationsOf(this) ?? false;
}
