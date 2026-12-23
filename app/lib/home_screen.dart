import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'history_screen.dart';
import 'pair_screen.dart';
import 'settings_dialog.dart';
import 'src/rust/api/engine.dart';

/// Runs an action, and shows the error if it fails.
Future<void> attempt(
  BuildContext context,
  Future<void> Function() action,
) async {
  final messenger = ScaffoldMessenger.of(context);
  try {
    await action();
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('$e')));
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({required this.state, super.key});

  final AppState state;

  void _pair(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => PairScreen(state: state)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Sharelink'),
        actions: [
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HistoryScreen(engine: state.engine),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => SettingsDialog(state: state),
            ),
          ),
        ],
      ),
      body: ListenableBuilder(
        listenable: state,
        builder: (context, _) => Column(
          children: [
            if (state.notice.isNotEmpty)
              MaterialBanner(
                content: Text(state.notice),
                actions: [
                  TextButton(
                    onPressed: state.dismissNotice,
                    child: const Text('OK'),
                  ),
                ],
              ),
            Expanded(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: state.devices.isEmpty && state.transfers.isEmpty
                      ? _Welcome(onPair: () => _pair(context))
                      : _Lists(state: state, onPair: () => _pair(context)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.onPair});

  final VoidCallback onPair;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          Text(
            'Pair your first device',
            style: Theme.of(context).textTheme.headlineSmall,
            textAlign: TextAlign.center,
          ),
          const Text(
            'Open Sharelink on another device on the same network. You only '
            'need to pair once.',
            textAlign: TextAlign.center,
          ),
          FilledButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('Pair a device'),
            onPressed: onPair,
          ),
        ],
      ),
    );
  }
}

class _Lists extends StatelessWidget {
  const _Lists({required this.state, required this.onPair});

  final AppState state;
  final VoidCallback onPair;

  @override
  Widget build(BuildContext context) {
    final transfers = state.transfers;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _Heading(
          'Devices',
          action: TextButton.icon(
            icon: const Icon(Icons.add),
            label: const Text('Pair a device'),
            onPressed: onPair,
          ),
        ),
        for (final device in state.devices)
          _DeviceTile(state: state, device: device),
        if (transfers.isNotEmpty) ...[
          const SizedBox(height: 16),
          _Heading(
            'Transfers',
            action: TextButton(
              onPressed: transfers.any((t) => !t.active)
                  ? state.clearFinished
                  : null,
              child: const Text('Clear finished'),
            ),
          ),
          for (final transfer in transfers)
            _TransferTile(state: state, transfer: transfer),
        ],
      ],
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {required this.action});

  final String text;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    // Wraps on narrow screens and with large text.
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(text, style: Theme.of(context).textTheme.titleLarge),
        action,
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({required this.state, required this.device});

  final AppState state;
  final Device device;

  Future<void> _unpair(BuildContext context) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Remove "${device.name}"?'),
        content: const Text(
          'It can no longer send you files. Remove this device there too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (sure == true && context.mounted) {
      await attempt(context, () => state.unpair(device));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        // The buttons move below the name if there is no room beside it.
        child: Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              spacing: 12,
              children: [
                const Icon(Icons.devices),
                Flexible(child: Text(device.name)),
              ],
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: FilledButton.tonal(
                    onPressed: () =>
                        attempt(context, () => state.sendFiles(device)),
                    child: const Text('Send files'),
                  ),
                ),
                PopupMenuButton<void>(
                  tooltip: 'More for ${device.name}',
                  itemBuilder: (_) => [
                    if (state.pickFolder != null)
                      PopupMenuItem(
                        onTap: () =>
                            attempt(context, () => state.sendFolder(device)),
                        child: const Text('Send a folder'),
                      ),
                    PopupMenuItem(
                      onTap: () => _unpair(context),
                      child: const Text('Remove device'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _TransferTile extends StatelessWidget {
  const _TransferTile({required this.state, required this.transfer});

  final AppState state;
  final Transfer transfer;

  String get _status {
    final size = formatBytes(transfer.total);
    final skipped = transfer.skipped == 0
        ? ''
        : '. ${transfer.skipped} links or special files were left out';
    return switch (transfer.status) {
      TransferStatus.running =>
        '${formatBytes(transfer.done)} of $size$skipped',
      TransferStatus.waiting =>
        'Connection lost. Continues when ${transfer.peer} is back',
      TransferStatus.paused =>
        transfer.incoming
            ? 'Paused at ${formatBytes(transfer.done)} of $size. Continues '
                  'when ${transfer.peer} sends it again'
            : 'Paused at ${formatBytes(transfer.done)} of $size',
      TransferStatus.finished =>
        transfer.incoming
            ? '$size received${transfer.message}'
            : '$size sent$skipped',
      TransferStatus.failed => 'Stopped: ${transfer.message}',
    };
  }

  Widget _icon(ColorScheme colors) => switch (transfer.status) {
    TransferStatus.finished => Icon(
      Icons.check_circle_outline,
      color: colors.primary,
    ),
    TransferStatus.failed => Icon(Icons.error_outline, color: colors.error),
    _ => Icon(transfer.incoming ? Icons.download : Icons.upload),
  };

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        leading: _icon(Theme.of(context).colorScheme),
        title: Text(
          transfer.label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 6,
          children: [
            Text('${transfer.incoming ? 'From' : 'To'} ${transfer.peer}'),
            if (transfer.active)
              LinearProgressIndicator(
                value: transfer.fraction,
                semanticsLabel: transfer.label,
              ),
            Text(_status),
          ],
        ),
        trailing: transfer.active
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (transfer.canPause)
                    IconButton(
                      tooltip: 'Pause ${transfer.label}',
                      icon: const Icon(Icons.pause),
                      onPressed: () => attempt(
                        context,
                        () => state.engine.pause(transfer: transfer.number),
                      ),
                    ),
                  if (transfer.canResume)
                    IconButton(
                      tooltip: 'Continue ${transfer.label}',
                      icon: const Icon(Icons.play_arrow),
                      onPressed: () => attempt(
                        context,
                        () => state.engine.resume(transfer: transfer.number),
                      ),
                    ),
                  IconButton(
                    tooltip: 'Cancel ${transfer.label}',
                    icon: const Icon(Icons.close),
                    onPressed: () => attempt(
                      context,
                      () => state.engine.cancel(transfer: transfer.number),
                    ),
                  ),
                ],
              )
            : null,
      ),
    );
  }
}
