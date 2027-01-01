import 'dart:math';

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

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

/// For example "19.90%". Rounded down, so that 100.00% means all.
String formatPercent(double fraction) {
  final hundredths = (fraction.clamp(0, 1) * 10000 + 1e-6).floor();
  return '${hundredths ~/ 100}.${'${hundredths % 100}'.padLeft(2, '0')}%';
}

/// A percentage whose digits are all equally wide, so that it does not shake.
class Percent extends StatelessWidget {
  const Percent({required this.fraction, this.style, super.key});

  final double fraction;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => Text(
    formatPercent(fraction),
    style: (style ?? const TextStyle()).copyWith(
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  );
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
    return Semantics(
      label: label,
      value: '${(fraction.clamp(0, 1) * 100 + 1e-6).floor()}%',
      child: SmoothValue(
        value: fraction,
        closeEnough: 0.0005,
        builder: (_, shown) => CustomPaint(
          size: const Size(double.infinity, Sizes.bar),
          painter: _BarPainter(
            fraction: shown,
            back: colors.surfaceContainerHighest,
            front: moving
                ? [colors.primary, colors.tertiary]
                : [colors.outline, colors.outline],
            glows: moving,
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
    required this.glows,
  });

  final double fraction;
  final Color back;
  final List<Color> front;
  final bool glows;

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
    if (glows) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(filled, round),
        barGlow(front.first),
      );
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(filled, round),
      Paint()..shader = LinearGradient(colors: front).createShader(filled),
    );
  }

  @override
  bool shouldRepaint(_BarPainter old) =>
      old.fraction != fraction ||
      old.back != back ||
      old.glows != glows ||
      old.front.first != front.first ||
      old.front.last != front.last;
}
