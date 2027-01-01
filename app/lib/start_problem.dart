import 'package:material_ui/material_ui.dart';

import 'src/rust/api/engine.dart';
import 'theme.dart';

/// Shown while the app takes long to start. The start goes on meanwhile, and
/// this goes away if it succeeds.
class SlowStart extends StatelessWidget {
  const SlowStart({required this.step, required this.onRetry, super.key});

  final String step;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Gap.huge),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Sizes.problem),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: Gap.large,
          children: [
            // Does not move: the system's screen reader waits for a still one.
            Icon(
              Icons.hourglass_empty,
              size: Sizes.bigIcon,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            Text(
              'Sharelink takes longer than usual to start',
              style: theme.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            const Text(
              'It is still trying. If trying again does not help, close '
              'Sharelink completely and open it again. Your paired devices and '
              'files stay.',
              textAlign: TextAlign.center,
            ),
            Text(
              'The slow step: $step',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            FilledButton(onPressed: onRetry, child: const Text('Try again')),
          ],
        ),
      ),
    );
  }
}

/// Shown when the app cannot start. If the reason is this device's key, the
/// user can start over with a new one, which nothing does by itself.
class StartProblem extends StatelessWidget {
  const StartProblem({
    required this.error,
    required this.onRetry,
    required this.onStartOver,
    super.key,
  });

  final Object error;
  final VoidCallback onRetry;
  final VoidCallback onStartOver;

  Future<void> _ask(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Start over with a new key?'),
        content: const Text(
          'All paired devices are removed, and you need to pair them again. '
          'On those devices, remove this one first. Your files, settings and '
          'history stay.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Start over'),
          ),
        ],
      ),
    );
    if (sure == true) onStartOver();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = this.error;
    final (message, keyUnreadable) = switch (error) {
      StartError() => (error.message, error.keyUnreadable),
      _ => ('$error', false),
    };
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Gap.huge),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: Sizes.problem),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          spacing: Gap.large,
          children: [
            Icon(
              keyUnreadable ? Icons.key_off_outlined : Icons.error_outline,
              size: Sizes.bigIcon,
              color: theme.colorScheme.error,
            ),
            Text(
              keyUnreadable
                  ? 'This device needs to be paired again'
                  : 'Sharelink could not start',
              style: theme.textTheme.headlineSmall,
              textAlign: TextAlign.center,
            ),
            if (keyUnreadable)
              const Text(
                'Your other devices recognise this one by a secret key, which '
                'cannot be used any more. Try again first. If that does not '
                'help, start over with a new key.',
                textAlign: TextAlign.center,
              ),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: Gap.small,
              runSpacing: Gap.small,
              children: [
                FilledButton(
                  onPressed: onRetry,
                  child: const Text('Try again'),
                ),
                if (keyUnreadable)
                  OutlinedButton(
                    onPressed: () => _ask(context),
                    child: const Text('Start over'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
