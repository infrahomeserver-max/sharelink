import 'package:material_ui/material_ui.dart';

/// All colors of the app, the same on every system. To change the accent, only
/// change this one. `test/look_test.dart` fails if text would be hard to read.
const _accent = Color(0xFF2A62BF);

/// Fixed in both modes, so that it never looks like the accent.
const _onlineLight = Color(0xFF0B7A3B);
const _onlineDark = Color(0xFF4ADE80);

ThemeData appTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors = dark ? _dark : _light;
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surface,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      // A shadow cannot be seen on a dark page.
      elevation: dark ? 0 : 1,
      shadowColor: Colors.black38,
      surfaceTintColor: Colors.transparent,
      color: colors.surfaceContainer,
      margin: const EdgeInsets.symmetric(vertical: 5),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      // Without space above them, buttons touch a row that is cut off.
      actionsPadding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    // The chosen one has the accent, and a check mark for those who cannot
    // see it.
    chipTheme: ChipThemeData(
      color: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? colors.primaryContainer
            : colors.surfaceContainerHigh,
      ),
      checkmarkColor: colors.onPrimaryContainer,
      side: BorderSide(color: colors.outline),
    ),
  );
}

/// The color of a device that is there, for its dot and its status.
Color onlineColor(ColorScheme colors) =>
    colors.brightness == Brightness.dark ? _onlineDark : _onlineLight;

/// The accent, mixed with this much white or black.
Color _lighter(double by) => Color.lerp(_accent, Colors.white, by)!;
Color _darker(double by) => Color.lerp(_accent, Colors.black, by)!;

/// Whatever is not named below is grey too, except for errors.
ColorScheme _greys(Brightness brightness) => ColorScheme.fromSeed(
  seedColor: _accent,
  brightness: brightness,
  dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
).copyWith(surfaceTint: Colors.transparent);

final _light = _greys(Brightness.light).copyWith(
  primary: _accent,
  onPrimary: Colors.white,
  primaryContainer: _lighter(0.85),
  onPrimaryContainer: _darker(0.45),
  inversePrimary: _lighter(0.5),
  secondaryContainer: const Color(0xFFE2E3E5),
  onSecondaryContainer: const Color(0xFF2B2C2F),
  tertiary: _lighter(0.12),
  surface: const Color(0xFFECEDEE),
  onSurface: const Color(0xFF1A1B1D),
  onSurfaceVariant: const Color(0xFF4C4E52),
  surfaceContainerLowest: Colors.white,
  surfaceContainerLow: const Color(0xFFFAFAFA),
  surfaceContainer: Colors.white,
  surfaceContainerHigh: const Color(0xFFFAFAFA),
  surfaceContainerHighest: const Color(0xFFE2E3E5),
  outline: const Color(0xFF6E7075),
  outlineVariant: const Color(0xFFCDCED1),
);

final _dark = _greys(Brightness.dark).copyWith(
  primary: _lighter(0.48),
  onPrimary: _darker(0.75),
  primaryContainer: _darker(0.45),
  onPrimaryContainer: _lighter(0.85),
  inversePrimary: _accent,
  secondaryContainer: const Color(0xFF3B3C40),
  onSecondaryContainer: const Color(0xFFE4E5E7),
  tertiary: _lighter(0.62),
  surface: const Color(0xFF121314),
  onSurface: const Color(0xFFE8E9EA),
  onSurfaceVariant: const Color(0xFFB9BBBF),
  surfaceContainerLowest: const Color(0xFF0C0D0E),
  surfaceContainerLow: const Color(0xFF1D1E20),
  surfaceContainer: const Color(0xFF232427),
  surfaceContainerHigh: const Color(0xFF27282B),
  surfaceContainerHighest: const Color(0xFF3B3C40),
  outline: const Color(0xFF94969B),
  outlineVariant: const Color(0xFF414347),
);
