import 'package:material_ui/material_ui.dart';

/// The whole look of the app, the same on every system: glass cards with a soft
/// glow behind them. Colors, sizes, weights and animation times are only here.
/// `test/look_test.dart` fails if text would be hard to read, or if a screen
/// has numbers of its own.

/// The one accent, an ice blue. Everything that is tinted has this hue.
const _hue = 203.0;
Color _accent(double lightness) =>
    HSLColor.fromAHSL(1, _hue, 0.95, lightness).toColor();

/// Fixed in both modes, so that it never looks like the accent.
const _onlineLight = Color(0xFF0B7A3B);
const _onlineDark = Color(0xFF4ADE80);

/// Distances between things.
abstract final class Gap {
  static const tiny = 4.0;
  static const small = 8.0;
  static const medium = 12.0;
  static const large = 16.0;
  static const wide = 20.0;
  static const huge = 24.0;

  /// Above and below what an empty list says.
  static const empty = 40.0;

  /// Between cards, half above and half below each.
  static const card = 5.0;
  static const section = 6.0;
}

/// How large things are.
abstract final class Sizes {
  static const corner = 16.0;
  static const smallCorner = 4.0;
  static const searchCorner = 28.0;

  static const smallIcon = 18.0;
  static const logo = 36.0;
  static const hintIcon = 32.0;
  static const bigIcon = 48.0;
  static const deviceIcon = 48.0;
  static const deviceCircle = 22.0;

  /// The dot of a device with the ring around it that keeps it apart.
  static const dot = 19.0;
  static const dotGap = 3.0;
  static const dotRing = 2.5;

  static const bar = 8.0;
  static const spinner = 20.0;
  static const spinnerLine = 2.0;
  static const menuLabel = 32.0;
  static const qr = 240.0;

  /// Holds the place of the QR code until it is there.
  static const qrPlace = 260.0;

  /// From here on, devices and transfers are side by side.
  static const wideWindow = 840.0;
  static const devices = 440.0;

  /// Text is hard to read in longer lines.
  static const problem = 480.0;
  static const text = 560.0;
  static const settings = 640.0;
  static const history = 720.0;
  static const page = 1200.0;
  static const chip = 200.0;
}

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

/// Without [moving], the next screen is there at once.
ThemeData appTheme(Brightness brightness, {bool moving = true}) {
  final dark = brightness == Brightness.dark;
  final colors = dark ? _dark : _light;
  const inner = PageTransitionsTheme();
  return ThemeData(
    colorScheme: colors,
    // Each page brings its own [Backdrop].
    scaffoldBackgroundColor: Colors.transparent,
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final platform in TargetPlatform.values)
          platform: moving
              ? _OnBackdrop(
                  inner.builders[platform] ??
                      const ZoomPageTransitionsBuilder(),
                )
              : const _AtOnce(),
      },
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      // Lets the glow behind it through. Nothing is blurred live, which is slow
      // on phones.
      color: Colors.white.withValues(alpha: dark ? 0.09 : 0.75),
      margin: const EdgeInsets.symmetric(vertical: Gap.card),
      shape: GlassBorder(
        edge: dark
            ? [
                Colors.white.withValues(alpha: 0.34),
                Colors.white.withValues(alpha: 0.08),
              ]
            : [Colors.white, colors.outlineVariant],
        glow: dark
            ? _accent(0.5).withValues(alpha: 0.10)
            : _accent(0.3).withValues(alpha: 0.14),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: ButtonStyle(
        elevation: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.disabled) ? 0 : 5,
        ),
        shadowColor: WidgetStatePropertyAll(
          colors.primary.withValues(alpha: dark ? 0.7 : 0.5),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      // Without space above them, buttons touch a row that is cut off.
      actionsPadding: const EdgeInsets.fromLTRB(
        Gap.huge,
        Gap.medium,
        Gap.huge,
        Gap.huge,
      ),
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

/// A soft light around something small that has this color.
List<BoxShadow> glowOf(Color color) => [
  BoxShadow(color: color.withValues(alpha: 0.55), blurRadius: 8),
];

/// The same below a bar.
Paint barGlow(Color color) => Paint()
  ..color = color.withValues(alpha: 0.45)
  ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 5);

/// Darkens the screen behind a question.
const barrier = Colors.black54;

/// A QR code is the same in both modes, since many scanners cannot read light
/// on dark.
const qrPaper = Colors.white;
const qrInk = Colors.black;

/// What is brightest in the two glows of a page.
(Color, Color) _glows(Brightness brightness) => switch (brightness) {
  Brightness.dark => (
    _accent(0.6).withValues(alpha: 0.20),
    _accent(0.5).withValues(alpha: 0.15),
  ),
  Brightness.light => (
    _accent(0.74).withValues(alpha: 0.30),
    _accent(0.74).withValues(alpha: 0.24),
  ),
};

/// Every kind of background that text on a page can have, for the contrast
/// tests: the plain page, and the middle of each glow.
List<Color> backdropColors(Brightness brightness) {
  final page = (brightness == Brightness.dark ? _dark : _light).surface;
  final (above, below) = _glows(brightness);
  return [page, Color.alphaBlend(above, page), Color.alphaBlend(below, page)];
}

/// The page behind the glass: one color with two soft glows. It never moves,
/// so it costs nothing once it is drawn.
class Backdrop extends StatelessWidget {
  const Backdrop({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (above, below) = _glows(colors.brightness);
    BoxDecoration glow(Alignment center, Color color) => BoxDecoration(
      gradient: RadialGradient(
        center: center,
        radius: 0.95,
        colors: [color, color.withValues(alpha: 0)],
      ),
    );
    return ColoredBox(
      color: colors.surface,
      child: DecoratedBox(
        decoration: glow(const Alignment(-0.7, -1), above),
        child: DecoratedBox(
          decoration: glow(const Alignment(0.9, 0.9), below),
          child: child,
        ),
      ),
    );
  }
}

/// The edge of a glass card: lit from above, with a soft glow around it.
class GlassBorder extends RoundedRectangleBorder {
  const GlassBorder({required this.edge, required this.glow})
    : super(
        borderRadius: const BorderRadius.all(Radius.circular(Sizes.corner)),
      );

  /// From top to bottom.
  final List<Color> edge;
  final Color glow;

  static const _line = 1.0;
  static const _spread = 12.0;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    final card = borderRadius.resolve(textDirection).toRRect(rect);
    canvas
      ..save()
      // Only around the card, since it would show through.
      ..clipPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(rect.inflate(3 * _spread))
          ..addRRect(card),
      )
      ..drawRRect(
        card,
        Paint()
          ..color = glow
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, _spread),
      )
      ..restore()
      ..drawRRect(
        card.deflate(_line / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = _line
          ..shader = LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: edge,
          ).createShader(rect),
      );
  }

  /// Changes at once, between light and dark.
  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) => t < 0.5 ? a : this;

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) => t < 0.5 ? this : b;

  @override
  bool operator ==(Object other) =>
      other is GlassBorder &&
      other.glow == glow &&
      other.edge.first == edge.first &&
      other.edge.last == edge.last;

  @override
  int get hashCode => Object.hash(glow, edge.first, edge.last);
}

/// The system's own way to show the next screen, which then has its backdrop.
class _OnBackdrop extends PageTransitionsBuilder {
  const _OnBackdrop(this.inner);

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
    Backdrop(child: child),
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
  ) => Backdrop(child: child);
}

/// Whatever is not named below is grey, except for errors.
ColorScheme _greys(Brightness brightness) => ColorScheme.fromSeed(
  seedColor: _accent(0.5),
  brightness: brightness,
  dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
).copyWith(surfaceTint: Colors.transparent);

final _light = _greys(Brightness.light).copyWith(
  primary: _accent(0.29),
  onPrimary: Colors.white,
  primaryContainer: _accent(0.88),
  onPrimaryContainer: _accent(0.18),
  inversePrimary: _accent(0.74),
  secondaryContainer: const Color(0xFFD5E0EB),
  onSecondaryContainer: const Color(0xFF1E2935),
  tertiary: _accent(0.38),
  surface: const Color(0xFFDCE7F2),
  onSurface: const Color(0xFF111A24),
  onSurfaceVariant: const Color(0xFF3F4C5A),
  surfaceContainerLowest: Colors.white,
  surfaceContainerLow: const Color(0xFFF5F9FC),
  surfaceContainer: const Color(0xFFF6F9FC),
  surfaceContainerHigh: const Color(0xFFF5F9FC),
  surfaceContainerHighest: const Color(0xFFD5E0EB),
  outline: const Color(0xFF5D6C7C),
  outlineVariant: const Color(0xFFB9C8D6),
);

final _dark = _greys(Brightness.dark).copyWith(
  primary: _accent(0.74),
  onPrimary: _accent(0.1),
  primaryContainer: _accent(0.2),
  onPrimaryContainer: _accent(0.9),
  inversePrimary: _accent(0.29),
  secondaryContainer: const Color(0xFF2B3644),
  onSecondaryContainer: const Color(0xFFDCE6F0),
  tertiary: _accent(0.86),
  surface: const Color(0xFF070B13),
  onSurface: const Color(0xFFEAF0F6),
  onSurfaceVariant: const Color(0xFFB7C3D0),
  surfaceContainerLowest: const Color(0xFF04070C),
  surfaceContainerLow: const Color(0xFF111822),
  surfaceContainer: const Color(0xFF1B222C),
  surfaceContainerHigh: const Color(0xFF17202B),
  surfaceContainerHighest: const Color(0xFF2B3644),
  outline: const Color(0xFF8C9BAC),
  outlineVariant: const Color(0xFF364352),
);
