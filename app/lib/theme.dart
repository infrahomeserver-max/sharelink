import 'dart:math';

import 'package:material_ui/material_ui.dart';

/// The whole look of the app, the same on every system: flat, solid surfaces
/// with thin borders, and one calm accent for the main button, progress and
/// what is selected. No gradients, glow or blur, and a shadow only below
/// dialogs. Colors, sizes, weights and animation times are only here.
/// `test/look_test.dart` fails if text would be hard to read, or if a screen
/// has numbers of its own.

const _tabular = [FontFeature.tabularFigures()];

/// Percentage and speed are large, and their digits keep their place.
const _text = TextTheme(
  displaySmall: TextStyle(
    fontSize: 40,
    height: 1.1,
    fontWeight: strong,
    letterSpacing: -1,
    fontFeatures: _tabular,
  ),
  headlineMedium: TextStyle(
    fontSize: 22,
    height: 1.2,
    fontWeight: strong,
    letterSpacing: -0.3,
    fontFeatures: _tabular,
  ),
  titleLarge: TextStyle(fontSize: 20, letterSpacing: -0.2),
  titleMedium: TextStyle(fontSize: 15, letterSpacing: 0),
  bodyLarge: TextStyle(fontSize: 15, letterSpacing: 0),
  bodyMedium: TextStyle(fontSize: 14, letterSpacing: 0),
  bodySmall: TextStyle(fontSize: 12.5, letterSpacing: 0.1),
  labelLarge: TextStyle(fontSize: 14, letterSpacing: 0, fontWeight: strong),
);

/// Fixed in both modes, so that it never looks like the accent. Only for a
/// device that is there.
const _onlineLight = Color(0xFF0B7A3B);
const _onlineDark = Color(0xFF58C48A);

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
  /// Of every button, field, chip and menu. Larger things are rounder.
  static const corner = 12.0;
  static const cardCorner = corner + 4;
  static const dialogCorner = corner + 8;

  /// Of bars and of text that can be tapped.
  static const smallCorner = 4.0;
  static const line = 1.0;

  static const smallIcon = 18.0;
  static const logo = 36.0;
  static const logoCorner = 8.0;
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
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: colors.surfaceContainer,
      margin: const EdgeInsets.symmetric(vertical: Gap.card),
      shape: box(Sizes.cardCorner),
    ),
    filledButtonTheme: const FilledButtonThemeData(
      style: ButtonStyle(
        elevation: flat,
        shape: WidgetStatePropertyAll(button),
      ),
    ),
    // Only the main button has the accent. All others have a border, since
    // plain text does not look like something to press.
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.onSurface,
        side: BorderSide(color: colors.outline),
        shape: button,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(button),
        // Without these two, they are higher than other buttons on computers.
        padding: const WidgetStatePropertyAll(EdgeInsets.all(Gap.tiny)),
        visualDensity: VisualDensity.adaptivePlatformDensity,
      ),
    ),
    badgeTheme: BadgeThemeData(backgroundColor: colors.primary),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surfaceContainerHigh,
      // The only shadow in the app.
      elevation: 3,
      shadowColor: Colors.black,
      shape: box(Sizes.dialogCorner),
      iconColor: colors.onSurfaceVariant,
      // Without space above them, buttons touch a row that is cut off.
      actionsPadding: const EdgeInsets.fromLTRB(
        Gap.huge,
        Gap.medium,
        Gap.huge,
        Gap.huge,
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
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 0,
      shape: button,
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

/// The color of a device that is there, for its dot and its status.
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

/// The second tone of the mark: a lighter tint of the accent.
Color markTint(ColorScheme colors) => Color.lerp(
  colors.primary,
  Colors.white,
  colors.brightness == Brightness.dark ? 0.65 : 0.25,
)!;

/// The artwork of the launcher icon, drawn flat in two tones: two arrows that
/// hold each other, waves, and a shield with a lock. Its tile has the color of
/// the header, so only a thin border shows it.
class Mark extends StatelessWidget {
  const Mark({super.key});

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: const Size.square(Sizes.logo),
    painter: _MarkPainter(Theme.of(context).colorScheme),
  );
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter(this.colors);

  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final tile = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(Sizes.line / 2),
      const Radius.circular(Sizes.logoCorner),
    );
    canvas
      ..drawRRect(tile, Paint()..color = colors.surface)
      ..drawRRect(
        tile,
        Paint()
          ..color = colors.outlineVariant
          ..style = PaintingStyle.stroke
          ..strokeWidth = Sizes.line,
      )
      ..save()
      // All numbers below are pixels of assets/icon, which is 1024 wide.
      ..scale(size.width / 1024)
      // A little larger than there, around its middle.
      ..translate(512, 512)
      ..scale(1.08)
      ..translate(-512, -517);

    final accent = colors.primary;
    final tint = markTint(colors);
    void line(
      Path path,
      Color color,
      double width, [
      StrokeCap cap = StrokeCap.butt,
    ]) => canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = cap,
    );
    void fill(Path path, Color color) =>
        canvas.drawPath(path, Paint()..color = color);
    Path shape(List<Offset> corners) => Path()..addPolygon(corners, true);

    // What is in front keeps its distance to what is behind it.
    const gap = 18.0;
    void apart(Path path, [double width = 0]) => canvas.drawPath(
      path,
      Paint()
        ..color = colors.surface
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = width + 2 * gap,
    );

    // The angle at which the straight parts meet the round ones.
    const turn = 0.65;
    const band = 100.0;

    // The arrow behind: from the middle around the right, and its tip, which
    // comes out on the left.
    fill(
      shape(const [Offset(300, 650), Offset(470, 584), Offset(316, 500)]),
      tint,
    );
    line(
      Path()
        ..moveTo(468, 397)
        ..arcTo(
          Rect.fromCircle(center: const Offset(686, 375), radius: 160),
          pi + turn,
          pi + 0.8,
          false,
        ),
      tint,
      band,
    );

    // The arrow in front: around the left, with a tip at both ends.
    final right = shape(const [
      Offset(370, 358),
      Offset(522, 470),
      Offset(370, 582),
    ]);
    final up = shape(const [
      Offset(552, 440),
      Offset(722, 378),
      Offset(714, 566),
    ]);
    final around = Path()
      ..moveTo(380, 468)
      ..lineTo(342, 468)
      ..arcTo(
        Rect.fromCircle(center: const Offset(342, 637), radius: 169),
        -pi / 2,
        -(3 * pi / 2 - turn),
        false,
      )
      ..lineTo(660, 488);
    apart(right);
    apart(up);
    line(around, accent, band);
    fill(right, accent);
    fill(up, accent);

    for (final radius in [97.0, 152.0, 208.0]) {
      line(
        Path()..addArc(
          Rect.fromCircle(center: const Offset(400, 395), radius: radius),
          pi * 1.06,
          pi * 0.49,
        ),
        tint,
        32,
        StrokeCap.round,
      );
    }

    final shield = Path()
      ..moveTo(738, 560)
      ..quadraticBezierTo(790, 604, 858, 608)
      ..quadraticBezierTo(868, 786, 738, 852)
      ..quadraticBezierTo(608, 786, 618, 608)
      ..quadraticBezierTo(686, 604, 738, 560)
      ..close();
    apart(shield, 34);
    fill(shield, colors.surface);
    line(shield, tint, 34);
    fill(
      Path()..addRRect(
        RRect.fromLTRBR(680, 690, 796, 778, const Radius.circular(14)),
      ),
      accent,
    );
    line(
      Path()
        ..moveTo(706, 698)
        ..lineTo(706, 668)
        ..arcToPoint(const Offset(770, 668), radius: const Radius.circular(32))
        ..lineTo(770, 698),
      accent,
      26,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter old) => old.colors != colors;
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
  seedColor: const Color(0xFF7DB8DC),
  brightness: brightness,
  dynamicSchemeVariant: DynamicSchemeVariant.monochrome,
).copyWith(surfaceTint: Colors.transparent);

/// Near white, with the same greys turned around and a deeper accent.
final _light = _greys(Brightness.light).copyWith(
  primary: const Color(0xFF1B6694),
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
  primary: const Color(0xFF7DB8DC),
  onPrimary: const Color(0xFF07131B),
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
