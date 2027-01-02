import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// Gives the phone's status bar and navigation bar icons that can be seen on
/// the app's own theme, which can differ from the phone's.
class PhoneBars extends StatefulWidget {
  const PhoneBars({required this.child, this.tell, super.key});

  /// Tells Android too, which then keeps it by itself: some phones go back to
  /// their own choice when the app is shown again. Null on computers.
  final Future<void> Function({required bool dark})? tell;
  final Widget child;

  @override
  State<PhoneBars> createState() => _PhoneBarsState();
}

class _PhoneBarsState extends State<PhoneBars> {
  Brightness? _told;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = Theme.of(context).brightness;
    if (brightness == _told) return;
    _told = brightness;
    final told = widget.tell?.call(dark: brightness == Brightness.dark);
    // Only the icons would be wrong.
    if (told != null) unawaited(told.catchError((_) {}));
  }

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: barStyle(Theme.of(context).colorScheme),
    child: widget.child,
  );
}
