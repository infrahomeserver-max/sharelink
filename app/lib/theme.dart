import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:material_ui/material_ui.dart';

/// The whole look of the app, the same on every system: flat, solid surfaces
/// with thin borders, and one accent, the green of the icon, for the main
/// button, progress and what is selected. No gradients, glow or blur, and a shadow only below
/// dialogs. Colors, sizes, weights and animation times are only here.
/// `test/look_test.dart` fails if text would be hard to read, or if a screen
/// has numbers of its own.

const _tabular = [FontFeature.tabularFigures()];

/// Small, so that much fits on a screen. The percentage is the largest thing on
/// a card, then the speed, and their digits keep their place.
const _text = TextTheme(
  displaySmall: TextStyle(
    fontSize: 24,
    height: 1.15,
    fontWeight: strong,
    letterSpacing: -0.5,
    fontFeatures: _tabular,
  ),
  headlineMedium: TextStyle(
    fontSize: 15,
    height: 1.2,
    fontWeight: strong,
    letterSpacing: 0,
    fontFeatures: _tabular,
  ),
  headlineSmall: TextStyle(fontSize: 20, height: 1.25, letterSpacing: -0.2),
  titleLarge: TextStyle(fontSize: 18, height: 1.25, letterSpacing: -0.2),
  titleMedium: TextStyle(fontSize: 15, height: 1.3, letterSpacing: 0),
  titleSmall: TextStyle(fontSize: 13, height: 1.3, letterSpacing: 0),
  bodyLarge: TextStyle(fontSize: 14.5, height: 1.35, letterSpacing: 0),
  bodyMedium: TextStyle(fontSize: 14, height: 1.35, letterSpacing: 0),
  bodySmall: TextStyle(fontSize: 12.5, height: 1.35, letterSpacing: 0),
  labelLarge: TextStyle(fontSize: 14, letterSpacing: 0, fontWeight: strong),
);

/// Only for the small dot of a device that is there. The accent is green too,
/// so nothing else may have these, least of all text.
const _onlineLight = Color(0xFF0B7A3B);
const _onlineDark = Color(0xFF58C48A);

/// Distances between things.
abstract final class Gap {
  static const hair = 2.0;
  static const tiny = 4.0;
  static const small = 8.0;
  static const medium = 12.0;
  static const large = 16.0;
  static const wide = 20.0;
  static const huge = 24.0;

  /// Between cards, half above and half below each.
  static const card = 3.0;
  static const section = 4.0;
}

/// How large things are.
abstract final class Sizes {
  /// Of every button, field, chip and menu. Larger things are rounder.
  static const corner = 12.0;
  static const cardCorner = corner + 4;
  static const dialogCorner = corner + 8;

  /// Of bars and of text that can be tapped.
  static const smallCorner = 4.0;
  static const line = 1.0;

  static const header = 48.0;

  /// What is drawn of a button. Where fingers press it, the space around it
  /// counts too, which makes it [touch] high.
  static const button = 36.0;
  static const touch = 48.0;

  static const smallIcon = 18.0;
  static const buttonIcon = 20.0;
  static const logo = 28.0;
  static const largeLogo = 80.0;
  static const bigIcon = 40.0;
  static const deviceIcon = 36.0;
  static const deviceCircle = 16.0;

  /// The dot of a device with the ring around it that keeps it apart.
  static const dot = 14.0;
  static const dotGap = 2.0;
  static const dotRing = 2.0;

  /// How a transfer goes, next to its name.
  static const stateCircle = 14.0;
  static const stateIcon = 16.0;

  static const bar = 6.0;

  /// In a row of the table.
  static const thinBar = 4.0;
  static const tab = 48.0;

  /// A row in the settings and in lists, at least.
  static const row = 48.0;
  static const spinner = 20.0;
  static const spinnerLine = 2.0;
  static const menuLabel = 32.0;
  static const qr = 240.0;

  /// Holds the place of the QR code until it is there.
  static const qrPlace = 260.0;

  /// From here on, devices and transfers are side by side.
  static const wideWindow = 840.0;
  static const devices = 400.0;

  /// A card with buttons at its side needs this, for text of normal size.
  /// Otherwise, they are below.
  static const sideBySide = 250.0;

  /// A percentage and a speed next to it need this.
  static const pace = 130.0;

  /// A notice with two buttons needs this to stay one line.
  static const twoActions = 560.0;

  /// A card this wide has room for what is only nice to know.
  static const roomy = 400.0;

  /// Text is hard to read in longer lines.
  static const problem = 480.0;
  static const text = 560.0;
  static const settings = 640.0;
  static const history = 720.0;
  static const page = 1200.0;
  static const chip = 200.0;
}

/// How wide the columns of the table of transfers are, for text of normal size.
/// All of them fit next to the devices in a window of the usual size.
abstract final class Columns {
  /// At least. It gets what the others leave.
  static const name = 104.0;
  static const device = 92.0;
  static const direction = 76.0;
  static const size = 68.0;
  static const progress = 72.0;
  static const speed = 80.0;
  static const status = 72.0;

  /// A button in a row, which is larger where fingers press it.
  static const button = Sizes.button;
  static const touchButton = Sizes.touch;
}

/// For commands, with the system's own font.
const codeText = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: ['Menlo', 'Consolas', 'Courier New'],
  fontSize: 12.5,
  height: 1.4,
);

/// For names, headings and numbers that stand out.
const strong = FontWeight.w600;

/// How long things move. Short, and not at all with "Reduce animations".
abstract final class Motion {
  static const change = Duration(milliseconds: 180);
  static const move = Duration(milliseconds: 250);

  /// [time], or none if animations are off.
  static Duration of(BuildContext context, Duration time) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : time;
}

const _round = BorderRadius.all(Radius.circular(Sizes.corner));

/// Around every field to type in.
const fieldBorder = OutlineInputBorder(borderRadius: _round);

/// Without [moving], the next screen is there at once.
ThemeData appTheme(Brightness brightness, {bool moving = true}) {
  final colors = brightness == Brightness.dark ? _dark : _light;
  const inner = PageTransitionsTheme();
  final border = BorderSide(color: colors.outlineVariant);
  RoundedRectangleBorder box(double corner) => RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(corner),
    side: border,
  );
  // Flat, also while the mouse is over it.
  const flat = WidgetStatePropertyAll(0.0);
  const button = RoundedRectangleBorder(borderRadius: _round);
  // The same height on every system. Only the space around it differs.
  const compact = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size.square(Sizes.button)),
    iconSize: WidgetStatePropertyAll(Sizes.buttonIcon),
    visualDensity: VisualDensity.standard,
  );
  const padded = WidgetStatePropertyAll(
    EdgeInsets.symmetric(horizontal: Gap.medium),
  );
  return ThemeData(
    colorScheme: colors,
    textTheme: _text,
    scaffoldBackgroundColor: colors.surface,
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: moving
              ? _InTime(
                  inner.builders[platform] ??
                      const ZoomPageTransitionsBuilder(),
                )
              : const _AtOnce(),
      },
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surface,
      toolbarHeight: Sizes.header,
      titleSpacing: Gap.medium,
      scrolledUnderElevation: 0,
      // Otherwise guessed from the color of the header. That was wrong in
      // 0.2.1, whose header was see-through.
      systemOverlayStyle: barStyle(colors),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: colors.surfaceContainer,
      margin: const EdgeInsets.symmetric(vertical: Gap.card),
      shape: box(Sizes.cardCorner),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: compact.copyWith(
        elevation: flat,
        padding: padded,
        shape: const WidgetStatePropertyAll(button),
      ),
    ),
    // Only the main button has the accent. All others have a border, since
    // plain text does not look like something to press.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.onSurface,
        side: BorderSide(color: colors.outline),
        shape: button,
      ).merge(compact).copyWith(padding: padded),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: compact.copyWith(
        shape: const WidgetStatePropertyAll(button),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(Gap.tiny)),
      ),
    ),
    badgeTheme: BadgeThemeData(
      backgroundColor: colors.primary,
      textColor: colors.onPrimary,
    ),
    // The line below the chosen tab has the accent. Its text is brighter too.
    tabBarTheme: TabBarThemeData(
      labelColor: colors.onSurface,
      unselectedLabelColor: colors.onSurfaceVariant,
      labelStyle: _text.labelLarge,
      unselectedLabelStyle: _text.labelLarge,
      indicatorColor: colors.primary,
      dividerColor: colors.outlineVariant,
      labelPadding: const EdgeInsets.symmetric(horizontal: Gap.medium),
    ),
    listTileTheme: const ListTileThemeData(
      minTileHeight: Sizes.row,
      minVerticalPadding: Gap.tiny,
      horizontalTitleGap: Gap.medium,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      // The only shadow in the app.
      elevation: 3,
      shadowColor: Colors.black,
      shape: box(Sizes.dialogCorner),
      iconColor: colors.onSurfaceVariant,
      // Without space above them, buttons touch a row that is cut off.
      actionsPadding: const EdgeInsets.fromLTRB(
        Gap.wide,
        Gap.small,
        Gap.wide,
        Gap.large,
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: colors.surfaceContainerHigh,
      elevation: 0,
      shape: box(Sizes.corner),
    ),
    menuTheme: MenuThemeData(
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(colors.surfaceContainerHigh),
        elevation: flat,
        shape: WidgetStatePropertyAll(box(Sizes.corner)),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: colors.surfaceContainerLow,
      elevation: 0,
      modalElevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(Sizes.dialogCorner),
        ),
        side: border,
      ),
    ),
    // Like the notices at the top.
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      backgroundColor: colors.surfaceContainerHigh,
      contentTextStyle: _text.bodyMedium?.copyWith(color: colors.onSurface),
      shape: RoundedRectangleBorder(
        borderRadius: _round,
        side: BorderSide(color: colors.outline),
      ),
    ),
    // The chosen one has the accent, and a check mark for those who cannot
    // see it.
    chipTheme: ChipThemeData(
      shape: button,
      color: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? chosenColor(colors)
            : colors.surfaceContainerHigh,
      ),
      checkmarkColor: colors.primary,
      side: WidgetStateBorderSide.resolveWith(
        (states) => BorderSide(
          color: states.contains(WidgetState.selected)
              ? colors.primary
              : colors.outline,
        ),
      ),
    ),
  );
}

/// The phone's own bars: as the page below them, with icons that stand out.
SystemUiOverlayStyle barStyle(ColorScheme colors) {
  final icons = colors.brightness == Brightness.dark
      ? Brightness.light
      : Brightness.dark;
  return SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: icons,
    // For iOS, which wants to know what is behind the icons.
    statusBarBrightness: colors.brightness,
    systemStatusBarContrastEnforced: false,
    systemNavigationBarColor: colors.surface,
    systemNavigationBarIconBrightness: icons,
    systemNavigationBarContrastEnforced: false,
  );
}

/// The color of the dot of a device that is there. Its status is plain text.
Color onlineColor(ColorScheme colors) =>
    colors.brightness == Brightness.dark ? _onlineDark : _onlineLight;

/// Behind something that is selected: a solid color with a little accent.
Color chosenColor(ColorScheme colors) => Color.alphaBlend(
  colors.primary.withValues(alpha: 0.16),
  colors.surfaceContainerHigh,
);

/// Darkens the screen behind a question.
const barrier = Colors.black54;

/// A QR code is the same in both modes, since many scanners cannot read light
/// on dark.
const qrPaper = Colors.white;
const qrInk = Colors.black;

/// The logo, straight on the page. Its pictures are the owner's artwork for
/// each mode, which scripts/icons.sh only scales. Screen readers skip it, since
/// the text next to it says what matters.
class Mark extends StatelessWidget {
  /// Small, for the header.
  const Mark({super.key}) : large = false;

  /// With the circuit lines, which are too fine for the header.
  const Mark.large({super.key}) : large = true;

  final bool large;

  static AssetImage picture(Brightness brightness, {required bool large}) =>
      AssetImage(
        'assets/logo-${large ? 'lines' : 'header'}-${brightness.name}.png',
      );

  @override
  Widget build(BuildContext context) => Image(
    image: picture(Theme.of(context).brightness, large: large),
    width: large ? Sizes.largeLogo : Sizes.logo,
    height: large ? Sizes.largeLogo : Sizes.logo,
    filterQuality: FilterQuality.medium,
    excludeFromSemantics: true,
    // Keeps the old one until the other is there when the mode changes.
    gaplessPlayback: true,
  );
}

/// The system's own way to show the next screen, but in the app's time.
class _InTime extends PageTransitionsBuilder {
  const _InTime(this.inner);

  final PageTransitionsBuilder inner;

  @override
  Duration get transitionDuration => Motion.move;

  @override
  Duration get reverseTransitionDuration => Motion.move;

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      inner.delegatedTransition;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => inner.buildTransitions(
    route,
    context,
    animation,
    secondaryAnimation,
    child,
  );
}

/// Shows the next screen at once.
class _AtOnce extends PageTransitionsBuilder {
  const _AtOnce();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}

/// Whatever is not named below is grey, except for errors.
ColorScheme _greys(Brightness brightness) => ColorScheme.fromSeed(
  seedColor: const Color(0xFF2FB274),
  brightness: brightness,
  dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
).copyWith(surfaceTint: Colors.transparent);

/// Near white, with the same greys turned around and a deeper accent.
final _light = _greys(Brightness.light).copyWith(
  primary: const Color(0xFF137346),
  onPrimary: Colors.white,
  primaryContainer: const Color(0xFFE6E6E9),
  onPrimaryContainer: const Color(0xFF111113),
  secondaryContainer: const Color(0xFFE6E6E9),
  onSecondaryContainer: const Color(0xFF111113),
  surface: const Color(0xFFF5F5F6),
  onSurface: const Color(0xFF111113),
  onSurfaceVariant: const Color(0xFF55555C),
  surfaceContainerLowest: Colors.white,
  surfaceContainerLow: Colors.white,
  surfaceContainer: Colors.white,
  surfaceContainerHigh: Colors.white,
  surfaceContainerHighest: const Color(0xFFE6E6E9),
  errorContainer: const Color(0xFFFBE4E2),
  onErrorContainer: const Color(0xFF8C1D18),
  outline: const Color(0xFF74747C),
  outlineVariant: const Color(0xFFD4D4D9),
);

/// Near black, with cool greys.
final _dark = _greys(Brightness.dark).copyWith(
  primary: const Color(0xFF2FB274),
  onPrimary: const Color(0xFF0A0A0B),
  primaryContainer: const Color(0xFF232327),
  onPrimaryContainer: const Color(0xFFF2F2F3),
  secondaryContainer: const Color(0xFF232327),
  onSecondaryContainer: const Color(0xFFF2F2F3),
  surface: const Color(0xFF0A0A0B),
  onSurface: const Color(0xFFF2F2F3),
  onSurfaceVariant: const Color(0xFFA6A6AE),
  surfaceContainerLowest: const Color(0xFF060607),
  surfaceContainerLow: const Color(0xFF111113),
  surfaceContainer: const Color(0xFF111113),
  surfaceContainerHigh: const Color(0xFF17171A),
  surfaceContainerHighest: const Color(0xFF232327),
  errorContainer: const Color(0xFF3A1719),
  onErrorContainer: const Color(0xFFFFB4AB),
  outline: const Color(0xFF75757E),
  outlineVariant: const Color(0xFF2C2C31),
);
