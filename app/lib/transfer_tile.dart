import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'home_screen.dart';
import 'progress.dart';
import 'theme.dart';

/// How a transfer is going, in a sentence.
String transferStatus(Transfer transfer) {
  final size = formatBytes(transfer.total);
  final done = '${formatBytes(transfer.done)} of $size';
  // Without a number if it is not known, as after a restart of the app.
  final interrupted = transfer.done == 0
      ? 'Interrupted'
      : 'Interrupted at $done';
  final skipped = transfer.skipped == 0
      ? ''
      : '. ${transfer.skipped} links or special files were left out';
  return switch (transfer.status) {
    TransferStatus.running => '$done$skipped',
    TransferStatus.waiting => '$interrupted. Waiting for ${transfer.peer}',
    // Says what the sender answered, or that its user paused it.
    TransferStatus.paused
        when transfer.incoming && transfer.message.isNotEmpty =>
      '$done. ${transfer.message}',
    TransferStatus.paused when transfer.incoming && !transfer.canResume =>
      'Paused at $done. Continues when ${transfer.peer} sends it again',
    TransferStatus.paused when transfer.message.isNotEmpty =>
      '$interrupted, since ${transfer.message}',
    TransferStatus.paused => 'Paused at $done',
    TransferStatus.saving => '$size received. Saving in Downloads/Sharelink',
    TransferStatus.finished =>
      transfer.incoming
          ? '$size received${transfer.message}'
          : '$size sent$skipped',
    TransferStatus.failed => 'Stopped: ${transfer.message}',
  };
}

/// The buttons for what can be done with a transfer now.
List<Widget> transferActions(
  BuildContext context,
  AppState state,
  Transfer transfer,
) {
  final engine = state.engine;
  final number = transfer.number;
  return [
    if (transfer.canPause)
      IconButton.filledTonal(
        tooltip: 'Pause ${transfer.label}',
        icon: const Icon(Icons.pause),
        onPressed: () => attempt(context, () => engine.pause(transfer: number)),
      ),
    if (transfer.canResume)
      IconButton.filledTonal(
        tooltip: 'Continue ${transfer.label}',
        icon: const Icon(Icons.play_arrow),
        onPressed: () =>
            attempt(context, () => engine.resume(transfer: number)),
      ),
    if (transfer.canCancel)
      IconButton.filledTonal(
        tooltip: 'Cancel ${transfer.label}',
        icon: const Icon(Icons.close),
        onPressed: () =>
            attempt(context, () => engine.cancel(transfer: number)),
      ),
    if (transfer.status == TransferStatus.finished &&
        transfer.savedAt.isNotEmpty)
      ShowInFolder(state: state, path: transfer.savedAt),
  ];
}

/// One transfer as a card, with its progress and what can be done with it.
class TransferTile extends StatelessWidget {
  const TransferTile({required this.state, required this.transfer, super.key});

  final AppState state;
  final Transfer transfer;

  /// Speed and time left, as far as they are known. The speed stands out.
  Widget? _pace(ThemeData theme, TextStyle? quiet) {
    final speed = transfer.speed;
    final left = transfer.timeLeft;
    if (speed == null && left == null) return null;
    return Text.rich(
      TextSpan(
        children: [
          if (speed != null)
            TextSpan(
              text: '${formatBytes(speed.round())}/s',
              style: theme.textTheme.headlineMedium,
            ),
          if (speed != null && left != null) const TextSpan(text: ' · '),
          if (left != null) TextSpan(text: '${formatDuration(left)} left'),
        ],
      ),
      style: quiet,
    );
  }

  Widget _icon(BuildContext context, ColorScheme colors) {
    final (icon, back, front) = switch (transfer.status) {
      TransferStatus.finished => (
        Icons.check,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      TransferStatus.failed => (
        Icons.priority_high,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      TransferStatus.paused => (
        Icons.pause,
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      TransferStatus.waiting => (
        Icons.wifi_off,
        colors.surfaceContainerHighest,
        colors.onSurfaceVariant,
      ),
      TransferStatus.saving => (
        Icons.save_alt,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
      TransferStatus.running => (
        transfer.incoming ? Icons.arrow_downward : Icons.arrow_upward,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
    };
    return AnimatedSwitcher(
      duration: Motion.of(context, Motion.change),
      child: CircleAvatar(
        key: ValueKey(transfer.status),
        backgroundColor: back,
        child: Icon(icon, color: front),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: transfer.moved, builder: _card);

  Widget _card(BuildContext context, Widget? _) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final running = transfer.status == TransferStatus.running;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Gap.large,
          Gap.medium,
          Gap.small,
          Gap.medium,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Gap.small,
          children: [
            Row(
              spacing: Gap.medium,
              children: [
                _icon(context, colors),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        transfer.label,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium,
                      ),
                      Text(
                        '${transfer.incoming ? 'From' : 'To'} ${transfer.peer}',
                        style: quiet,
                      ),
                    ],
                  ),
                ),
                Padding(
                  // Ends where the bar ends. On phones, there is already some
                  // space around each button, to make it easier to hit.
                  padding: EdgeInsets.only(
                    right:
                        theme.materialTapTargetSize ==
                            MaterialTapTargetSize.padded
                        ? Gap.tiny
                        : Gap.small,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: Gap.tiny,
                    children: transferActions(context, state, transfer),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(right: Gap.small),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: Gap.small,
                children: [
                  if (transfer.canCancel) ...[
                    Wrap(
                      alignment: WrapAlignment.spaceBetween,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: Gap.medium,
                      children: [
                        Percent(
                          fraction: transfer.fraction,
                          style: theme.textTheme.displaySmall?.copyWith(
                            color: running
                                ? colors.onSurface
                                : colors.onSurfaceVariant,
                          ),
                        ),
                        if (running) ?_pace(theme, quiet),
                      ],
                    ),
                    ProgressBar(
                      fraction: transfer.fraction,
                      label: transfer.label,
                      moving: running,
                    ),
                  ],
                  // How far saving is, is not known. The text says it too.
                  if (transfer.status == TransferStatus.saving &&
                      !MediaQuery.disableAnimationsOf(context))
                    LinearProgressIndicator(
                      minHeight: Sizes.bar,
                      borderRadius: BorderRadius.circular(Sizes.smallCorner),
                      semanticsLabel: transfer.label,
                    ),
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    spacing: Gap.medium,
                    children: [
                      Text(
                        transferStatus(transfer),
                        style: transfer.status == TransferStatus.failed
                            ? quiet?.copyWith(color: colors.error)
                            : quiet,
                      ),
                      if (connectionOf(transfer) case final connection?)
                        Tooltip(
                          message: 'What does this mean?',
                          child: InkWell(
                            borderRadius: BorderRadius.circular(
                              Sizes.smallCorner,
                            ),
                            onTap: () => showConnectionInfo(context),
                            child: Text(connection, style: quiet),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
