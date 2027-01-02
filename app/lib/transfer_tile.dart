import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'compact.dart';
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
  final skipped = _skipped(transfer);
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

String _skipped(Transfer transfer) => transfer.skipped == 0
    ? ''
    : '. ${transfer.skipped} links or special files were left out';

/// The same for the last line of a card, which also has a percentage and says
/// "Paused" already. With the other device.
String transferDetails(Transfer transfer) {
  // Names the sender already.
  if (transfer.status == TransferStatus.paused &&
      transfer.incoming &&
      transfer.message.isNotEmpty) {
    return transfer.message;
  }
  final size = formatBytes(transfer.total);
  final done = '${formatBytes(transfer.done)} of $size';
  final how = switch (transfer.status) {
    TransferStatus.running => '$done${_skipped(transfer)}',
    TransferStatus.paused when transfer.message.isNotEmpty => transfer.message,
    TransferStatus.paused when transfer.incoming && !transfer.canResume =>
      'continues when it is sent again',
    TransferStatus.waiting || TransferStatus.paused => done,
    TransferStatus.saving => 'saving in Downloads/Sharelink',
    TransferStatus.finished => '$size${transfer.message}${_skipped(transfer)}',
    TransferStatus.failed => 'stopped: ${transfer.message}',
  };
  return '${transfer.incoming ? 'From' : 'To'} ${transfer.peer} · $how';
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

/// One transfer as a card of at most three short lines: its name, then the
/// percentage with the speed or what it waits for, and then the details.
class TransferTile extends StatelessWidget {
  const TransferTile({required this.state, required this.transfer, super.key});

  final AppState state;
  final Transfer transfer;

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
        radius: Sizes.stateCircle,
        backgroundColor: back,
        child: Icon(icon, size: Sizes.stateIcon, color: front),
      ),
    );
  }

  /// The percentage, which stands out most, and what it does now.
  Widget _pace(BuildContext context, TextStyle? quiet) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final running = transfer.status == TransferStatus.running;
    final percent = Percent(
      fraction: transfer.fraction,
      style: theme.textTheme.displaySmall?.copyWith(
        color: running ? colors.onSurface : colors.onSurfaceVariant,
      ),
    );
    final speed = transfer.speed;
    final next = switch (transfer.status) {
      TransferStatus.running when speed == null => null,
      TransferStatus.running => Text(
        '${formatBytes(speed!.round())}/s',
        style: theme.textTheme.headlineMedium,
      ),
      _ => Text(
        transfer.status == TransferStatus.waiting
            ? 'Waiting for ${transfer.peer}'
            : 'Paused',
        maxLines: shortLines(context),
        overflow: TextOverflow.ellipsis,
        style: quiet,
      ),
    };
    return LayoutBuilder(
      builder: (context, size) {
        // Below each other rather than cut off.
        if (shortLines(context) == null || size.maxWidth < Sizes.pace) {
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: Gap.small,
            children: [percent, ?next],
          );
        }
        return Row(
          spacing: Gap.small,
          children: [
            percent,
            if (next != null) Flexible(child: next),
          ],
        );
      },
    );
  }

  /// At the end of the last line: the time left, and how the devices are
  /// connected if there is room for it.
  String _end(double width) => [
    if (transfer.status == TransferStatus.running)
      if (transfer.timeLeft case final left?) '${formatDuration(left)} left',
    if (width >= Sizes.roomy) ?connectionOf(transfer),
  ].join(' · ');

  Widget _details(BuildContext context, TextStyle? quiet, {int lines = 1}) =>
      Tooltip(
        message: transferStatus(transfer),
        child: Text(
          transferDetails(transfer),
          maxLines: shortLines(context, lines),
          overflow: TextOverflow.ellipsis,
          style: transfer.status == TransferStatus.failed
              ? quiet?.copyWith(color: Theme.of(context).colorScheme.error)
              : quiet,
        ),
      );

  @override
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: transfer.moved, builder: _card);

  Widget _card(BuildContext context, Widget? _) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final quiet = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    final started = transfer.canCancel;
    return CompactCard(
      main: Row(
        spacing: Gap.small,
        children: [
          _icon(context, colors),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  transfer.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                if (started)
                  _pace(context, quiet)
                else
                  _details(context, quiet, lines: 2),
              ],
            ),
          ),
        ],
      ),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Gap.tiny,
        children: transferActions(context, state, transfer),
      ),
      below: [
        if (started) ...[
          Padding(
            padding: const EdgeInsets.symmetric(vertical: Gap.tiny),
            child: ProgressBar(
              fraction: transfer.fraction,
              label: transfer.label,
              moving: transfer.status == TransferStatus.running,
            ),
          ),
          LayoutBuilder(
            builder: (context, size) {
              final end = _end(size.maxWidth);
              return Row(
                spacing: Gap.small,
                children: [
                  Expanded(child: _details(context, quiet)),
                  if (end.isNotEmpty)
                    Text(
                      end,
                      style: quiet?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                ],
              );
            },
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
        if (started || transfer.status == TransferStatus.saving)
          const SizedBox(height: Gap.tiny),
      ],
    );
  }
}
