import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'theme.dart';

/// Phones pull the list down. Computers have a button, since a mouse cannot
/// pull.
bool _pulls(BuildContext context) =>
    Theme.of(context).platform == TargetPlatform.android;

/// Looks for devices when the list in it is pulled down, on Android only. The
/// list needs [AlwaysScrollableScrollPhysics], or a short one cannot be pulled.
class PullToRefresh extends StatelessWidget {
  const PullToRefresh({required this.state, required this.child, super.key});

  final AppState state;
  final Widget child;

  @override
  Widget build(BuildContext context) => _pulls(context)
      ? RefreshIndicator(onRefresh: state.refreshNearby, child: child)
      : child;
}

/// Looks for devices at once. Shows nothing on Android.
class RefreshButton extends StatefulWidget {
  const RefreshButton({required this.state, super.key});

  final AppState state;

  @override
  State<RefreshButton> createState() => _RefreshButtonState();
}

class _RefreshButtonState extends State<RefreshButton> {
  bool _busy = false;

  Future<void> _refresh() async {
    setState(() => _busy = true);
    try {
      await widget.state.refreshNearby();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_pulls(context)) return const SizedBox.shrink();
    return IconButton.filledTonal(
      tooltip: 'Look for devices again',
      onPressed: _busy ? null : _refresh,
      icon: _busy
          ? const SizedBox.square(
              dimension: Sizes.spinner,
              child: CircularProgressIndicator(strokeWidth: Sizes.spinnerLine),
            )
          : const Icon(Icons.refresh),
    );
  }
}
