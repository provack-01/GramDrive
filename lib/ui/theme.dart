import 'package:material_ui/material_ui.dart';

/// GramDrive's look: calm neutral surfaces, content first, one blue accent,
/// amber for folders. Light and dark follow the system setting. Colours
/// live here only; screens ask the theme, never a raw colour.
/// True when the person asked the system for less motion.
bool reduceMotion(BuildContext context) =>
    MediaQuery.maybeOf(context)?.disableAnimations ?? false;

class AppTheme {
  static const _blueLight = Color(0xFF1A73E8);
  static const _blueDark = Color(0xFF8AB4F8);

  static ColorScheme _scheme(Brightness b) {
    final dark = b == Brightness.dark;
    return ColorScheme.fromSeed(
      seedColor: dark ? _blueDark : _blueLight,
      brightness: b,
    ).copyWith(
      primary: dark ? _blueDark : _blueLight,
      onPrimary: dark ? const Color(0xFF0B2A57) : Colors.white,
      surface: dark ? const Color(0xFF0F1115) : const Color(0xFFF7F9FC),
      onSurface: dark ? const Color(0xFFE8EAED) : const Color(0xFF1B1E23),
      surfaceContainerLowest: dark ? const Color(0xFF0B0C0F) : Colors.white,
      surfaceContainerLow: dark ? const Color(0xFF14171C) : const Color(0xFFF1F4F9),
      surfaceContainer: dark ? const Color(0xFF1A1D23) : const Color(0xFFEBEFF6),
      surfaceContainerHigh: dark ? const Color(0xFF21252C) : const Color(0xFFE4E9F2),
      surfaceContainerHighest: dark ? const Color(0xFF2A2F37) : const Color(0xFFDCE2EE),
      outline: dark ? const Color(0xFF5F6673) : const Color(0xFF8A93A3),
      outlineVariant: dark ? const Color(0xFF2F343D) : const Color(0xFFD5DBE6),
      error: dark ? const Color(0xFFF28B82) : const Color(0xFFD93025),
    );
  }

  /// Folder colour (amber), readable on both themes.
  static Color folder(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFFDD663)
          : const Color(0xFFF2A100);

  static ThemeData build(Brightness brightness) {
    final scheme = _scheme(brightness);
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: 'Inter',
      scaffoldBackgroundColor: scheme.surface,
      visualDensity: VisualDensity.standard,
    );
    final text = base.textTheme;
    return base.copyWith(
      textTheme: text.copyWith(
        headlineSmall: text.headlineSmall?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.3),
        titleLarge: text.titleLarge?.copyWith(fontWeight: FontWeight.w600, letterSpacing: -0.2),
        titleMedium: text.titleMedium?.copyWith(fontWeight: FontWeight.w600),
        titleSmall: text.titleSmall?.copyWith(fontWeight: FontWeight.w600),
        bodyMedium: text.bodyMedium?.copyWith(height: 1.4),
        labelLarge: text.labelLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: scheme.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        margin: const EdgeInsets.symmetric(vertical: 6),
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: scheme.outlineVariant),
        ),
      ),
      dividerTheme: DividerThemeData(color: scheme.outlineVariant, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        isDense: true,
        filled: true,
        fillColor: scheme.surfaceContainer,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide.none,
        ),
        // A visible edge, so a field can be found without relying on a tint.
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.outline),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(44, 44),
          side: BorderSide(color: scheme.outlineVariant),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        side: BorderSide(color: scheme.outlineVariant),
        backgroundColor: scheme.surfaceContainerLow,
      ),
      listTileTheme: ListTileThemeData(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        // No fixed width: it can never be wider than a phone screen.
        insetPadding: const EdgeInsets.all(16),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surface,
        indicatorColor: scheme.primary.withValues(alpha: 0.16),
        selectedIconTheme: IconThemeData(color: scheme.primary),
        selectedLabelTextStyle: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primary.withValues(alpha: 0.16),
        surfaceTintColor: Colors.transparent,
      ),
      sliderTheme: base.sliderTheme.copyWith(
        trackHeight: 3,
        overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: scheme.surfaceContainerHigh,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
  }
}
