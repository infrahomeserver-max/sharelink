import 'package:material_ui/material_ui.dart';

/// The same colors on every system. `test/look_test.dart` checks that they
/// have enough contrast.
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
      shadowColor: const Color(0x66003238),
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
  );
}

/// The color of a device that is there, for its dot and its status.
Color onlineColor(ColorScheme colors) => colors.brightness == Brightness.dark
    ? const Color(0xFF4ADE80)
    : const Color(0xFF0B7A3B);

const _seed = Color(0xFF00727D);

final _light = ColorScheme.fromSeed(seedColor: _seed).copyWith(
  primary: _seed,
  onPrimary: Colors.white,
  primaryContainer: const Color(0xFFB5EEF5),
  onPrimaryContainer: const Color(0xFF00363C),
  secondaryContainer: const Color(0xFFD0E8EC),
  onSecondaryContainer: const Color(0xFF12373D),
  tertiary: const Color(0xFF3F5FBF),
  surface: const Color(0xFFE6EFF2),
  onSurface: const Color(0xFF0F1C1F),
  onSurfaceVariant: const Color(0xFF435459),
  surfaceContainerLowest: Colors.white,
  surfaceContainerLow: const Color(0xFFF7FBFC),
  surfaceContainer: Colors.white,
  surfaceContainerHigh: const Color(0xFFF7FBFC),
  surfaceContainerHighest: const Color(0xFFDAE5E8),
  outline: const Color(0xFF66777C),
  outlineVariant: const Color(0xFFBFD0D5),
);

final _dark =
    ColorScheme.fromSeed(
      seedColor: _seed,
      brightness: Brightness.dark,
    ).copyWith(
      primary: const Color(0xFF4FDCE8),
      onPrimary: const Color(0xFF00363C),
      primaryContainer: const Color(0xFF0E4F57),
      onPrimaryContainer: const Color(0xFFB5F2F8),
      secondaryContainer: const Color(0xFF274B52),
      onSecondaryContainer: const Color(0xFFCDEBF0),
      tertiary: const Color(0xFF9DB4FF),
      surface: const Color(0xFF0B1315),
      onSurface: const Color(0xFFE4EEF0),
      onSurfaceVariant: const Color(0xFFB3C4C9),
      surfaceContainerLowest: const Color(0xFF070D0F),
      surfaceContainerLow: const Color(0xFF162225),
      surfaceContainer: const Color(0xFF1C2A2E),
      surfaceContainerHigh: const Color(0xFF1F2E33),
      surfaceContainerHighest: const Color(0xFF33464C),
      outline: const Color(0xFF8A9DA2),
      outlineVariant: const Color(0xFF3A4D52),
    );
