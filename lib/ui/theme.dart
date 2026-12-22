import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Design tokens of the sketch `.agents/design/mockup-v1.html`.
const Color accentColor = Color(0xFF0A84FF);
const Color okColor = Color(0xFF30D158);
const Color warnColor = Color(0xFFFF9F0A);
const Color dangerColor = Color(0xFFFF453A);
const double cornerRadius = 10;

/// Colors that Material's [ColorScheme] has no slot for.
@immutable
class ScanColors extends ThemeExtension<ScanColors> {
  const ScanColors({
    required this.stage,
    required this.sidebar,
    required this.line,
    required this.muted,
    required this.paper,
    required this.errorFill,
    required this.errorLine,
    required this.errorText,
  });

  /// Background of the page viewer area.
  final Color stage;

  /// Background of the inspector and the page strip.
  final Color sidebar;
  final Color line;
  final Color muted;

  /// The sheet of paper and the chip surface.
  final Color paper;
  final Color errorFill;
  final Color errorLine;
  final Color errorText;

  static const light = ScanColors(
    stage: Color(0xFFE9E9ED),
    sidebar: Color(0xFFF5F5F7),
    line: Color(0xFFD9D9DE),
    muted: Color(0xFF6E6E73),
    paper: Color(0xFFFFFFFF),
    errorFill: Color(0xFFFFF4E5),
    errorLine: Color(0xFFFFD8A8),
    errorText: Color(0xFF1D1D1F),
  );

  static const dark = ScanColors(
    stage: Color(0xFF1C1C1E),
    sidebar: Color(0xFF2C2C2E),
    line: Color(0xFF3A3A3C),
    muted: Color(0xFF98989D),
    paper: Color(0xFF1C1C1E),
    errorFill: Color(0xFF3A2A12),
    errorLine: Color(0xFF6B4A12),
    errorText: Color(0xFFF5F5F7),
  );

  @override
  ScanColors copyWith({
    Color? stage,
    Color? sidebar,
    Color? line,
    Color? muted,
    Color? paper,
    Color? errorFill,
    Color? errorLine,
    Color? errorText,
  }) => ScanColors(
    stage: stage ?? this.stage,
    sidebar: sidebar ?? this.sidebar,
    line: line ?? this.line,
    muted: muted ?? this.muted,
    paper: paper ?? this.paper,
    errorFill: errorFill ?? this.errorFill,
    errorLine: errorLine ?? this.errorLine,
    errorText: errorText ?? this.errorText,
  );

  @override
  ScanColors lerp(ThemeExtension<ScanColors>? other, double t) {
    if (other is! ScanColors) return this;
    return ScanColors(
      stage: Color.lerp(stage, other.stage, t)!,
      sidebar: Color.lerp(sidebar, other.sidebar, t)!,
      line: Color.lerp(line, other.line, t)!,
      muted: Color.lerp(muted, other.muted, t)!,
      paper: Color.lerp(paper, other.paper, t)!,
      errorFill: Color.lerp(errorFill, other.errorFill, t)!,
      errorLine: Color.lerp(errorLine, other.errorLine, t)!,
      errorText: Color.lerp(errorText, other.errorText, t)!,
    );
  }
}

/// Returns the [ScanColors] of the nearest theme.
ScanColors scanColors(BuildContext context) =>
    Theme.of(context).extension<ScanColors>() ?? ScanColors.light;

ThemeData _build(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = dark ? ScanColors.dark : ScanColors.light;
  final scheme =
      ColorScheme.fromSeed(
        seedColor: accentColor,
        brightness: brightness,
      ).copyWith(
        primary: accentColor,
        error: dangerColor,
        surface: dark ? const Color(0xFF1E1E1E) : const Color(0xFFFFFFFF),
        outline: colors.line,
      );
  final shape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(cornerRadius),
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: scheme.surface,
    dividerColor: colors.line,
    extensions: [colors],
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(shape: shape),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(shape: shape),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(shape: shape),
    ),
    cardTheme: CardThemeData(shape: shape, elevation: 0),
  );
}

/// Light Material theme. The font is the system font of the platform.
ThemeData lightTheme() => _build(Brightness.light);

/// Dark Material theme. The font is the system font of the platform.
ThemeData darkTheme() => _build(Brightness.dark);

/// Light Cupertino theme for the iPhone layout.
CupertinoThemeData lightCupertinoTheme() => const CupertinoThemeData(
  brightness: Brightness.light,
  primaryColor: accentColor,
  scaffoldBackgroundColor: Color(0xFFF2F2F7),
);

/// Dark Cupertino theme for the iPhone layout.
CupertinoThemeData darkCupertinoTheme() => const CupertinoThemeData(
  brightness: Brightness.dark,
  primaryColor: accentColor,
  scaffoldBackgroundColor: Color(0xFF000000),
);
