import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'device_info.dart';
import 'history_screen.dart';
import 'pair_screen.dart';
import 'refresh.dart';
import 'send_sheet.dart';
import 'settings_dialog.dart';
import 'src/rust/api/engine.dart';
import 'transfer_tile.dart';
import 'updates.dart';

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

/// Asks before something that cannot be undone.
Future<bool> confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String action,
}) async {
  final sure = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, true),
          child: Text(action),
        ),
      ],
    ),
  );
  return sure ?? false;
}

/// Shows where a received file is, without opening it.
class ShowInFolder extends StatelessWidget {
  const ShowInFolder({required this.state, required this.path, super.key});

  final AppState state;
  final String path;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: 'Show in folder',
    icon: const Icon(Icons.folder_open),
    onPressed: () => attempt(context, () => state.showFile(path)),
  );
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({required this.state, super.key});

  final AppState state;

  /// From here on, devices and transfers are side by side.
  static const _wide = 840.0;

  void _pair(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => PairScreen(state: state)));
  }

  Widget _content(BuildContext context) {
    if (state.devices.isEmpty && state.transfers.isEmpty) {
      return _Welcome(onPair: () => _pair(context));
    }
    final devices = _devices(context);
    return LayoutBuilder(
      builder: (context, size) {
        if (size.maxWidth < _wide) {
          return PullToRefresh(
            state: state,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                ...devices,
                if (state.transfers.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  ..._transfers(context),
                ],
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 420,
              child: PullToRefresh(
                state: state,
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(24, 8, 12, 24),
                  children: devices,
                ),
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 8, 24, 24),
                children: _transfers(context),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _devices(BuildContext context) => [
    _Heading(
      'Devices',
      action: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          RefreshButton(state: state),
          Flexible(
            child: TextButton.icon(
              icon: const Icon(Icons.add),
              label: const Text('Pair a device'),
              onPressed: () => _pair(context),
            ),
          ),
        ],
      ),
    ),
    for (final device in state.devices)
      _DeviceTile(state: state, device: device),
    if (state.devices.length > 1)
      Padding(
        padding: const EdgeInsets.only(top: 4),
        child: OutlinedButton.icon(
          icon: const Icon(Icons.group_work_outlined),
          label: const Text('Send to several devices'),
          onPressed: () => showSendSheet(context, state),
        ),
      ),
  ];

  Future<void> _clearFinished(BuildContext context) async {
    final sure = await confirm(
      context,
      title: 'Clear finished transfers?',
      text: 'They stay in the history, and no files are deleted.',
      action: 'Clear',
    );
    if (sure) state.clearFinished();
  }

  List<Widget> _transfers(BuildContext context) {
    final transfers = state.transfers;
    return [
      _Heading(
        'Transfers',
        action: TextButton(
          onPressed: transfers.any((t) => !t.active)
              ? () => _clearFinished(context)
              : null,
          child: const Text('Clear finished'),
        ),
      ),
      for (final transfer in transfers)
        TransferTile(
          key: ValueKey(transfer.number),
          state: state,
          transfer: transfer,
        ),
      if (transfers.isEmpty)
        const _Hint(
          icon: Icons.swap_vert,
          text: 'Files you send or receive appear here.',
        ),
    ];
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
                builder: (_) => HistoryScreen(state: state),
              ),
            ),
          ),
          ListenableBuilder(
            listenable: state,
            builder: (context, _) {
              final newer = state.newVersion.isNotEmpty;
              return IconButton(
                tooltip: newer ? 'Settings, new version available' : 'Settings',
                icon: Badge(
                  isLabelVisible: newer,
                  child: const Icon(Icons.settings_outlined),
                ),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => SettingsDialog(state: state),
                ),
              );
            },
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: state,
          builder: (context, _) => Column(
            children: [
              UpdateBanner(
                state: state,
                onError: (action) => attempt(context, action),
              ),
              if (state.notice.isNotEmpty)
                MaterialBanner(
                  leading: const Icon(Icons.info_outline),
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
                    constraints: const BoxConstraints(maxWidth: 1200),
                    child: _content(context),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text(
                  state.version,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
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
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 16,
        children: [
          CircleAvatar(
            radius: 48,
            backgroundColor: theme.colorScheme.primaryContainer,
            child: Icon(
              Icons.devices,
              size: 48,
              color: theme.colorScheme.onPrimaryContainer,
            ),
          ),
          Text(
            'Pair your first device',
            style: theme.textTheme.headlineSmall,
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
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 8,
            children: [
              Icon(
                Icons.lock_outline,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              Flexible(
                child: Text(
                  'Files go straight to the other device, encrypted.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _Hint extends StatelessWidget {
  const _Hint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 64, horizontal: 24),
      child: Column(
        spacing: 12,
        children: [
          Icon(icon, size: 40, color: colors.outline),
          Text(
            text,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.onSurfaceVariant),
          ),
        ],
      ),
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
    final sure = await confirm(
      context,
      title: 'Remove "${device.name}"?',
      text:
          'It can no longer send you files, and transfers with it end. It is '
          'told now, or when it next connects.',
      action: 'Remove',
    );
    if (sure && context.mounted) {
      await attempt(context, () => state.unpair(device));
    }
  }

  Widget _name(BuildContext context, ThemeData theme) => Row(
    spacing: 12,
    children: [
      DeviceIcon(system: device.system, reachable: state.isOnline(device)),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              device.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
            Tooltip(
              message: 'What does this mean?',
              child: InkWell(
                borderRadius: BorderRadius.circular(4),
                onTap: () => showConnectionInfo(context),
                child: Text(
                  [
                    // Not every system has an icon that everyone knows.
                    ?systemName(device.system),
                    presence(context, state, device),
                  ].join(' · '),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _actions(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(
        child: FilledButton.tonal(
          onPressed: device.removedUs
              ? null
              : () => attempt(context, () => state.sendFiles([device])),
          child: const Text('Send files'),
        ),
      ),
      PopupMenuButton<void>(
        tooltip: 'More for ${device.name}',
        itemBuilder: (_) => [
          PopupMenuItem(
            enabled: !device.removedUs,
            onTap: () => attempt(context, () => state.sendFolder([device])),
            child: const Text('Send a folder'),
          ),
          PopupMenuItem(
            onTap: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HistoryScreen(state: state, device: device),
              ),
            ),
            child: const Text('History'),
          ),
          PopupMenuItem(
            onTap: () => showDeviceDetails(context, state, device),
            child: const Text('Details'),
          ),
          PopupMenuItem(
            onTap: () => _unpair(context),
            child: const Text('Remove device'),
          ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final name = _name(context, Theme.of(context));
    final actions = _actions(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
        child: LayoutBuilder(
          builder: (context, size) {
            // Below each other on very narrow screens and with large text.
            final needed = MediaQuery.textScalerOf(context).scale(290);
            if (size.maxWidth >= needed) {
              return Row(
                spacing: 8,
                children: [
                  Expanded(child: name),
                  actions,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 8,
              children: [name, actions],
            );
          },
        ),
      ),
    );
  }
}
