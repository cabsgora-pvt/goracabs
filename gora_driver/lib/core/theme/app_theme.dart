import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import '../../l10n/l10n.dart';
import '../constants/app_colors.dart';

// Uber-Driver / Rapido-Captain look: white surfaces, white app bars with a
// bold black left-aligned title, flat hairline cards, grey filled fields with a
// single clean border, and one strong navy CTA per screen.
class AppTheme {
  static const Color _lightInk = Color(0xFF111111);
  static const Color _lightMuted = Color(0xFF6B7280);
  static const Color _lightTile = Color(0xFFF3F4F6);
  static const Color _lightLine = Color(0xFFE5E7EB);

  static OutlineInputBorder _border(Color c, [double w = 1]) =>
      OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide(color: c, width: w));

  // ── Fonts: the rider app's (gora_user lib/theme/app_theme.dart) ──────────

  /// Headings in **Baloo 2**, everything else in **Poppins** — the rider
  /// app's two fonts; both have Devanagari, so Hindi matches. google_fonts
  /// fetches each once and keeps it on the phone; until then (or offline)
  /// text shows in the platform font. Off by default — tests and previews
  /// must never fetch fonts — and switched on in main(), as in the rider app.
  static bool useAppFonts = false;

  static const headingFont = 'Baloo 2';
  static const textFont = 'Poppins';

  /// Puts the Google font [family] on [base]. Tests swap it for one that only
  /// names the family (no font is fetched).
  @visibleForTesting
  static TextStyle Function(String family, TextStyle base) fontFor = _googleFont;
  static TextStyle _googleFont(String family, TextStyle base) => GoogleFonts.getFont(family, textStyle: base);

  /// [base] in the heading font (Baloo 2) when fonts are on. As in the rider
  /// app: 6 % larger (Baloo 2 sits smaller than Poppins at the same size), a
  /// tight line height when none is set (Baloo 2's own is tall), and no
  /// letter spacing — it crowds Baloo 2 and breaks the Devanagari headline.
  static TextStyle display(TextStyle base) {
    if (!useAppFonts) return base;
    try {
      return fontFor(headingFont, base.copyWith(
        fontSize: base.fontSize == null ? null : base.fontSize! * 1.06,
        height: base.height ?? 1.15,
        letterSpacing: 0,
      ));
    } catch (_) {
      return base;
    }
  }

  /// [base] in the text font (Poppins) when fonts are on; in Hindi with no
  /// letter spacing (any spacing cuts gaps into the Devanagari headline).
  static TextStyle text(TextStyle base) {
    if (!useAppFonts) return base;
    try {
      return fontFor(textFont, !L10n.isEnglish ? base.copyWith(letterSpacing: 0) : base);
    } catch (_) {
      return base;
    }
  }

  /// The rider app's text sizes and weights (its light theme) without its
  /// colours — the driver app's come from its colour scheme. Material fills
  /// in the rest (labels, display sizes).
  static const TextTheme _scale = TextTheme(
    headlineLarge: TextStyle(fontWeight: FontWeight.bold, fontSize: 32, letterSpacing: -0.5),
    headlineMedium: TextStyle(fontWeight: FontWeight.bold, fontSize: 24, letterSpacing: -0.25),
    headlineSmall: TextStyle(fontWeight: FontWeight.w600, fontSize: 20),
    titleLarge: TextStyle(fontWeight: FontWeight.w600, fontSize: 18),
    titleMedium: TextStyle(fontWeight: FontWeight.w500, fontSize: 16),
    bodyLarge: TextStyle(fontSize: 16, height: 1.5),
    bodyMedium: TextStyle(fontSize: 14, height: 1.4),
    bodySmall: TextStyle(fontSize: 12, height: 1.3),
  );

  static ThemeData get light => _withFonts(_light);
  static ThemeData get dark => _withFonts(_dark);

  /// [t] with the app fonts on every text style it sets: the text themes
  /// (display / headline / titleLarge in Baloo 2, the rest Poppins) and the
  /// component themes that carry their own style — those would otherwise
  /// fall back to the platform font. [t] itself when fonts are off.
  static ThemeData _withFonts(ThemeData t) {
    if (!useAppFonts) return t;
    // The weights Material gives the styles [t] leaves open (labels w500 …),
    // so each gets its own font file rather than a synthesised weight.
    final geometry = !L10n.isEnglish ? t.typography.dense : t.typography.englishLike;
    TextStyle? d(TextStyle? s) => s == null ? null : display(s);
    TextStyle? b(TextStyle? s) => s == null ? null : text(s);
    TextStyle? w(TextStyle? s, TextStyle? g) =>
        s == null || s.fontWeight != null || g?.fontWeight == null ? s : s.copyWith(fontWeight: g!.fontWeight);
    TextTheme fonted(TextTheme tt) => tt.copyWith(
          displayLarge: d(w(tt.displayLarge, geometry.displayLarge)),
          displayMedium: d(w(tt.displayMedium, geometry.displayMedium)),
          displaySmall: d(w(tt.displaySmall, geometry.displaySmall)),
          headlineLarge: d(w(tt.headlineLarge, geometry.headlineLarge)),
          headlineMedium: d(w(tt.headlineMedium, geometry.headlineMedium)),
          headlineSmall: d(w(tt.headlineSmall, geometry.headlineSmall)),
          titleLarge: d(w(tt.titleLarge, geometry.titleLarge)),
          titleMedium: b(w(tt.titleMedium, geometry.titleMedium)),
          titleSmall: b(w(tt.titleSmall, geometry.titleSmall)),
          bodyLarge: b(w(tt.bodyLarge, geometry.bodyLarge)),
          bodyMedium: b(w(tt.bodyMedium, geometry.bodyMedium)),
          bodySmall: b(w(tt.bodySmall, geometry.bodySmall)),
          labelLarge: b(w(tt.labelLarge, geometry.labelLarge)),
          labelMedium: b(w(tt.labelMedium, geometry.labelMedium)),
          labelSmall: b(w(tt.labelSmall, geometry.labelSmall)),
        );
    WidgetStateProperty<TextStyle?>? btn(WidgetStateProperty<TextStyle?>? p) =>
        p == null ? null : WidgetStateProperty.resolveWith((states) => b(p.resolve(states)));
    return t.copyWith(
      textTheme: fonted(t.textTheme),
      primaryTextTheme: fonted(t.primaryTextTheme),
      appBarTheme: t.appBarTheme.copyWith(titleTextStyle: d(t.appBarTheme.titleTextStyle)),
      elevatedButtonTheme: ElevatedButtonThemeData(
          style: t.elevatedButtonTheme.style?.copyWith(textStyle: btn(t.elevatedButtonTheme.style?.textStyle))),
      outlinedButtonTheme: OutlinedButtonThemeData(
          style: t.outlinedButtonTheme.style?.copyWith(textStyle: btn(t.outlinedButtonTheme.style?.textStyle))),
      textButtonTheme: TextButtonThemeData(
          style: t.textButtonTheme.style?.copyWith(textStyle: btn(t.textButtonTheme.style?.textStyle))),
      inputDecorationTheme: t.inputDecorationTheme.copyWith(
        hintStyle: b(t.inputDecorationTheme.hintStyle),
        labelStyle: b(t.inputDecorationTheme.labelStyle),
        floatingLabelStyle: b(t.inputDecorationTheme.floatingLabelStyle),
      ),
      dialogTheme: t.dialogTheme.copyWith(titleTextStyle: d(t.dialogTheme.titleTextStyle)),
      snackBarTheme: t.snackBarTheme.copyWith(contentTextStyle: b(t.snackBarTheme.contentTextStyle)),
    );
  }

  static final ThemeData _light = ThemeData(
    useMaterial3: true,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      primary: AppColors.primary,
      secondary: AppColors.accent,
      surface: Colors.white,
    ),
    scaffoldBackgroundColor: Colors.white,
    primaryColor: AppColors.primary,
    dividerColor: _lightLine,
    dividerTheme: const DividerThemeData(color: _lightLine, thickness: 1, space: 1),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.white,
      foregroundColor: _lightInk,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      iconTheme: IconThemeData(color: _lightInk),
      // The rider app's app-bar title (Baloo 2 with fonts on).
      titleTextStyle: TextStyle(color: _lightInk, fontSize: 18, fontWeight: FontWeight.w600),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(vertical: 16),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: _lightInk,
        side: const BorderSide(color: _lightLine, width: 1.2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.primary,
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: _lightTile,
      hintStyle: const TextStyle(color: _lightMuted, fontWeight: FontWeight.w500),
      labelStyle: const TextStyle(color: _lightMuted, fontWeight: FontWeight.w600),
      floatingLabelStyle: const TextStyle(color: AppColors.primary, fontWeight: FontWeight.w700),
      prefixIconColor: _lightMuted,
      border: _border(_lightLine),
      enabledBorder: _border(_lightLine),
      focusedBorder: _border(AppColors.primary, 1.6),
      errorBorder: _border(AppColors.red),
      focusedErrorBorder: _border(AppColors.red, 1.6),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: _lightLine),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      titleTextStyle: const TextStyle(color: _lightInk, fontSize: 19, fontWeight: FontWeight.w800),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? Colors.white : null),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? AppColors.primary : null),
    ),
    // White text on every snackbar: the red / green / orange ones set only
    // their background, and Material's dark default text is dark.
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Color(0xFF1F2937),
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
      actionTextColor: Color(0xFF9DB8FF),
    ),
    textTheme: _scale,
    fontFamily: 'Roboto',
  );

  // Dark theme — surfaces flip to dark navy.
  static const Color darkBg = Color(0xFF020820);
  static const Color darkSurface = Color(0xFF111A3A);
  static const Color _darkTile = Color(0xFF232B45);
  static const Color _darkLine = Color(0xFF2A3350);
  static final ThemeData _dark = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: ColorScheme.fromSeed(
      seedColor: AppColors.primary,
      brightness: Brightness.dark,
      primary: AppColors.primaryLight,
      secondary: AppColors.accent,
      surface: darkSurface,
    ),
    scaffoldBackgroundColor: darkBg,
    primaryColor: AppColors.primary,
    dividerColor: _darkLine,
    dividerTheme: const DividerThemeData(color: _darkLine, thickness: 1, space: 1),
    appBarTheme: const AppBarTheme(
      backgroundColor: darkSurface,
      foregroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w600),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primaryLight,
        foregroundColor: Colors.white,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(vertical: 16),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
      ),
    ),
    // Same button text styles as the light theme: Settings → Appearance
    // switches themes while buttons are on screen, and Flutter cannot animate
    // between a theme text style and the default one (debug assertion).
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        side: const BorderSide(color: Colors.white24, width: 1.2),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: _darkTile,
      border: _border(_darkLine),
      enabledBorder: _border(_darkLine),
      focusedBorder: _border(AppColors.primaryLight, 1.6),
      errorBorder: _border(AppColors.red),
      focusedErrorBorder: _border(AppColors.red, 1.6),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
    ),
    cardTheme: CardThemeData(
      color: darkSurface,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: _darkLine),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: darkSurface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    // Same text style as the light theme (themes are switched live): a
    // raised dark-blue snackbar with white text instead of Material's light
    // one, whose dark text was unreadable on the coloured (red / green) ones.
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Color(0xFF26304F),
      contentTextStyle: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w500),
      actionTextColor: AppColors.primaryLight,
    ),
    textTheme: _scale,
    fontFamily: 'Roboto',
  );
}
