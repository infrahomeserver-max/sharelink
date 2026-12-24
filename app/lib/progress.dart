import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Glides to each new value instead of jumping. Rebuilds at most 30 times a
/// second, however often new values arrive. Jumps if animations are off.
class SmoothValue extends StatefulWidget {
  const SmoothValue({
    required this.value,
    required this.closeEnough,
    required this.builder,
    super.key,
  });

  final double value;

  /// A difference that nobody can see. The movement ends there.
  final double closeEnough;
  final Widget Function(BuildContext context, double shown) builder;

  static const frame = Duration(milliseconds: 33);

  @override
  State<SmoothValue> createState() => _SmoothValueState();
}

class _SmoothValueState extends State<SmoothValue>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;
  late double _shown = widget.value;
  Duration _last = Duration.zero;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker(_tick);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _follow();
  }

  @override
  void didUpdateWidget(SmoothValue old) {
    super.didUpdateWidget(old);
    _follow();
  }

  /// A build follows, so there is no need to ask for one.
  void _follow() {
    if (MediaQuery.disableAnimationsOf(context)) {
      _ticker.stop();
      _shown = widget.value;
    } else if (_shown != widget.value && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _tick(Duration elapsed) {
    final passed = elapsed - _last;
    if (passed < SmoothValue.frame) return;
    _last = elapsed;
    final left = widget.value - _shown;
    setState(() {
      if (left.abs() <= widget.closeEnough) {
        _shown = widget.value;
        _ticker.stop();
      } else {
        // Covers most of the way in the 100 ms until the next value.
        _shown += left * (1 - exp(-passed.inMilliseconds / 80));
      }
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _shown);
}

/// A share as tenths of a percent, rounded down, so that 100.0% means all.
int tenthsOfPercent(double fraction) =>
    (fraction.clamp(0, 1) * 1000 + 1e-6).floor();

/// A percentage with one decimal, whose digits roll like an odometer.
class RollingPercent extends StatelessWidget {
  const RollingPercent({required this.fraction, this.style, super.key});

  final double fraction;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) {
    final tenths = tenthsOfPercent(fraction);
    final style = DefaultTextStyle.of(context).style
        .merge(this.style)
        // All digits are equally wide, so that the number does not shake.
        .copyWith(fontFeatures: const [FontFeature.tabularFigures()]);
    return Semantics(
      container: true,
      label: '${tenths ~/ 10}.${tenths % 10}%',
      child: ExcludeSemantics(
        child: SmoothValue(
          value: tenths.toDouble(),
          closeEnough: 0.03,
          builder: (_, shown) => Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (place, position) in digitPositions(
                shown,
              ).indexed) ...[
                // Leading zeros are left out. "0.0" keeps its first one.
                if (place >= 2 || position > 0)
                  _Digit(
                    position: position,
                    blankZero: place < 2,
                    style: style,
                  ),
                if (place == 2) Text('.', style: style),
              ],
              Text('%', style: style),
            ],
          ),
        ),
      ),
    );
  }
}

/// Where the wheels for hundreds, tens, ones and tenths stand, for a number of
/// tenths. 3.25 is a quarter of the way from 3 to 4. A wheel moves only while
/// the one to its right goes from 9 to 0.
List<double> digitPositions(double tenths) {
  final whole = tenths.floor();
  final part = tenths - whole;
  final positions = <double>[];
  var divisor = 1;
  var carries = true;
  for (var i = 0; i < 4; i++) {
    final digit = whole ~/ divisor % 10;
    positions.insert(0, digit + (carries ? part : 0));
    carries = carries && digit == 9;
    divisor *= 10;
  }
  return positions;
}

class _Digit extends StatelessWidget {
  const _Digit({
    required this.position,
    required this.blankZero,
    required this.style,
  });

  final double position;
  final bool blankZero;
  final TextStyle style;

  @override
  Widget build(BuildContext context) {
    final digit = position.floor();
    final part = position - digit;
    Widget text(int digit, double offset) => FractionalTranslation(
      translation: Offset(0, offset),
      child: Text(
        blankZero && digit == 0 ? ' ' : '${digit % 10}',
        style: style,
      ),
    );
    return ClipRect(
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Gives the wheel its size.
          Visibility.maintain(visible: false, child: Text('0', style: style)),
          text(digit, -part),
          if (part > 0) text(digit + 1, 1 - part),
        ],
      ),
    );
  }
}

/// A progress bar with a gradient. Grey while nothing moves.
class GradientBar extends StatelessWidget {
  const GradientBar({
    required this.fraction,
    required this.label,
    this.moving = true,
    super.key,
  });

  final double fraction;
  final String label;
  final bool moving;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tenths = tenthsOfPercent(fraction);
    return Semantics(
      label: label,
      value: '${tenths ~/ 10}%',
      child: SmoothValue(
        value: fraction,
        closeEnough: 0.0005,
        builder: (_, shown) => CustomPaint(
          size: const Size(double.infinity, 8),
          painter: _BarPainter(
            fraction: shown,
            back: colors.surfaceContainerHighest,
            front: moving
                ? [colors.primary, colors.tertiary]
                : [colors.outline, colors.outline],
          ),
        ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  _BarPainter({
    required this.fraction,
    required this.back,
    required this.front,
  });

  final double fraction;
  final Color back;
  final List<Color> front;

  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    final round = Radius.circular(size.height / 2);
    canvas.drawRRect(
      RRect.fromRectAndRadius(all, round),
      Paint()..color = back,
    );
    if (fraction <= 0) return;
    // Never narrower than its round ends.
    final width = max(size.height, size.width * fraction.clamp(0, 1));
    final filled = Offset.zero & Size(width, size.height);
    canvas.drawRRect(
      RRect.fromRectAndRadius(filled, round),
      Paint()..shader = LinearGradient(colors: front).createShader(filled),
    );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.fraction != fraction ||
      old.back != back ||
      old.front.first != front.first ||
      old.front.last != front.last;
}
