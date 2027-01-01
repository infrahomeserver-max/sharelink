import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'device_info.dart';
import 'device_list.dart';
import 'history_screen.dart';
import 'pair_screen.dart';
import 'refresh.dart';
import 'send_sheet.dart';
import 'settings_page.dart';
import 'src/rust/api/engine.dart';
import 'tabs.dart';
import 'theme.dart';
import 'transfer_table.dart';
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
        OutlinedButton(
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
  Widget build(BuildContext context) => IconButton.filledTonal(
    tooltip: 'Show in folder',
    icon: const Icon(Icons.folder_open),
    onPressed: () => attempt(context, () => state.showFile(path)),
  );
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({required this.state, super.key});

  final AppState state;

  void _pair(BuildContext context) {
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => PairScreen(state: state)));
  }

  bool get _isNew => state.devices.isEmpty && state.transfers.isEmpty;

  /// Whether devices and transfers fit side by side.
  static bool _isWide(BuildContext context) {
    final edges = MediaQuery.paddingOf(context).horizontal;
    return MediaQuery.sizeOf(context).width - edges >= Sizes.wideWindow;
  }

  /// Devices, transfers and the history, where there is no room for two panes.
  Widget _tabs(BuildContext context) {
    const padding = EdgeInsets.fromLTRB(
      Gap.large,
      Gap.small,
      Gap.large,
      Gap.huge,
    );
    return TabBarView(
      children: [
        PullToRefresh(
          state: state,
          child: ListView(
            key: const PageStorageKey('devices'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: padding,
            children: _devices(context, title: false),
          ),
        ),
        ListView(
          key: const PageStorageKey('transfers'),
          padding: padding,
          children: _transfers(context, title: false),
        ),
        HistoryScreen(state: state, isTab: true),
      ],
    );
  }

  /// Transfers run on while another tab is open, so their number is in sight.
  Widget _tabRow() {
    final active = state.transfers.where((t) => t.active).length;
    return TabRow(
      fill: true,
      tabs: [
        const ('Devices', null),
        (
          'Transfers',
          active == 0
              ? null
              : Semantics(
                  label: '$active active',
                  excludeSemantics: true,
                  child: Badge.count(count: active),
                ),
        ),
        const ('History', null),
      ],
    );
  }

  Widget _panes(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: Sizes.devices,
        child: PullToRefresh(
          state: state,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(
              Gap.huge,
              Gap.small,
              Gap.medium,
              Gap.huge,
            ),
            children: _devices(context, title: true),
          ),
        ),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            Gap.medium,
            Gap.small,
            Gap.huge,
            Gap.huge,
          ),
          children: _transfers(context, title: true),
        ),
      ),
    ],
  );

  /// Without a [title], the tab says it.
  List<Widget> _devices(BuildContext context, {required bool title}) => [
    _Heading(
      title ? 'Devices' : null,
      action: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: Gap.small,
        children: [
          RefreshButton(state: state),
          Flexible(
            // Sending is the main action here, so only that has the accent.
            child: FilledButton.tonalIcon(
              icon: const Icon(Icons.add),
              label: const Text('Pair a device'),
              onPressed: () => _pair(context),
            ),
          ),
        ],
      ),
    ),
    if (state.devices.isEmpty) const EmptyHint.devices(),
    DeviceList(
      devices: sortDevices(
        state.devices,
        isOnline: state.isOnline,
        lastSeen: state.lastSeen,
      ),
      builder: (device, onMenu) =>
          _DeviceTile(state: state, device: device, onMenu: onMenu),
    ),
    if (state.devices.length > 1)
      Padding(
        padding: const EdgeInsets.only(top: Gap.tiny),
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

  List<Widget> _transfers(BuildContext context, {required bool title}) {
    final transfers = state.transfers;
    final table = state.transferView.value == TransferView.table;
    return [
      _Heading(
        title ? 'Transfers' : null,
        action: OutlinedButton(
          onPressed: transfers.any((t) => !t.active)
              ? () => _clearFinished(context)
              : null,
          child: const Text('Clear finished'),
        ),
      ),
      if (transfers.isEmpty)
        const EmptyHint.transfers()
      else if (table)
        TransferTable(state: state, transfers: transfers.toList())
      else
        for (final transfer in transfers)
          TransferTile(
            key: ValueKey(transfer.number),
            state: state,
            transfer: transfer,
          ),
    ];
  }

  Widget _body(BuildContext context) {
    final tabs = !_isNew && !_isWide(context);
    final body = Column(
      children: [
        if (tabs) _tabRow(),
        UpdateBanner(
          state: state,
          onError: (action) => attempt(context, action),
        ),
        if (state.notice.isNotEmpty)
          MaterialBanner(
            leading: const Icon(Icons.info_outline),
            content: Text(state.notice),
            actions: [
              OutlinedButton(
                onPressed: state.dismissNotice,
                child: const Text('OK'),
              ),
            ],
          ),
        Expanded(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sizes.page),
              child: _isNew
                  ? _Welcome(onPair: () => _pair(context))
                  : tabs
                  ? _tabs(context)
                  : _panes(context),
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Gap.large,
            Gap.tiny,
            Gap.large,
            Gap.small,
          ),
          // One line, so that large text leaves room for the devices.
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              state.version,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
    // Around the panes too, so that the same tab is open after a phone was held
    // sideways.
    return _isNew ? body : Tabs(count: 3, child: body);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const _Title(),
        actions: [
          ListenableBuilder(
            listenable: state,
            // With tabs, the history is one of them.
            builder: (context, _) => !_isNew && !_isWide(context)
                ? const SizedBox.shrink()
                : IconButton(
                    tooltip: 'History',
                    icon: const Icon(Icons.history),
                    onPressed: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => HistoryScreen(state: state),
                      ),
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
                onPressed: () => openSettings(context, state),
              );
            },
          ),
          const SizedBox(width: Gap.small),
        ],
      ),
      body: SafeArea(
        child: ListenableBuilder(
          listenable: Listenable.merge([state, state.transferView]),
          builder: (context, _) => _body(context),
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title();

  @override
  Widget build(BuildContext context) => const Row(
    spacing: Gap.medium,
    children: [
      // The name next to it says the same.
      ExcludeSemantics(child: Mark()),
      Flexible(
        child: Text(
          'Sharelink',
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontWeight: strong),
        ),
      ),
    ],
  );
}

class _Welcome extends StatelessWidget {
  const _Welcome({required this.onPair});

  final VoidCallback onPair;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(Gap.huge),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        spacing: Gap.large,
        children: [
          CircleAvatar(
            radius: Sizes.bigIcon,
            backgroundColor: theme.colorScheme.primaryContainer,
            child: Icon(
              Icons.devices,
              size: Sizes.bigIcon,
              color: theme.colorScheme.onPrimaryContainer,
            ),
          ),
          Text(
            'Pair your first device',
            style: theme.textTheme.headlineSmall?.copyWith(fontWeight: strong),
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
            spacing: Gap.small,
            children: [
              Icon(
                Icons.lock_outline,
                size: Sizes.smallIcon,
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

/// What an empty list shows.
class EmptyHint extends StatelessWidget {
  const EmptyHint.transfers({super.key})
    : icon = Icons.swap_vert,
      text = 'No transfers yet. Send a file to get started.';

  const EmptyHint.devices({super.key})
    : icon = Icons.devices,
      text = 'No devices yet. Pair a device.';

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: Gap.empty,
        horizontal: Gap.huge,
      ),
      child: Column(
        spacing: Gap.large,
        children: [
          CircleAvatar(
            radius: Sizes.hintIcon,
            backgroundColor: colors.primaryContainer,
            child: Icon(
              icon,
              size: Sizes.hintIcon,
              color: colors.onPrimaryContainer,
            ),
          ),
          Text(
            text,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyLarge?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {required this.action});

  final String? text;
  final Widget action;

  @override
  Widget build(BuildContext context) {
    final text = this.text;
    if (text == null) {
      return Align(alignment: AlignmentDirectional.centerEnd, child: action);
    }
    // Wraps on narrow screens and with large text.
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          text,
          style: Theme.of(context).textTheme.titleLarge
              ?.copyWith(fontWeight: strong),
        ),
        action,
      ],
    );
  }
}

class _DeviceTile extends StatelessWidget {
  const _DeviceTile({
    required this.state,
    required this.device,
    required this.onMenu,
  });

  final AppState state;
  final Device device;
  final ValueChanged<bool> onMenu;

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

  Future<void> _removeOffline(BuildContext context) async {
    final offline = state.offline;
    final count = offline.length;
    final sure = await confirm(
      context,
      title: count == 1
          ? 'Remove 1 offline device?'
          : 'Remove $count offline devices?',
      text:
          '${offline.map((d) => d.name).join(', ')}\n\nThey are not nearby '
          'now. They can no longer send you files, transfers with them end, '
          'and you have to pair them again to use them.',
      action: 'Remove',
    );
    if (sure && context.mounted) {
      await attempt(context, () => state.removeOffline(offline));
    }
  }

  Widget _status(BuildContext context, ThemeData theme, bool online) {
    final colors = theme.colorScheme;
    final system = systemName(device.system);
    var status = presence(context, state, device);
    // Continues the line, as in "Linux · last seen yesterday".
    if (system != null && !online && !device.removedUs) {
      status = '${status[0].toLowerCase()}${status.substring(1)}';
    }
    return Text.rich(
      TextSpan(
        children: [
          // Not every system has an icon that everyone knows.
          if (system != null) TextSpan(text: '$system · '),
          TextSpan(
            text: status,
            // Only the dot is green, since green text looks like a button.
            style: online
                ? TextStyle(color: colors.onSurface, fontWeight: strong)
                : null,
          ),
        ],
      ),
      style: theme.textTheme.bodyMedium?.copyWith(
        color: colors.onSurfaceVariant,
      ),
    );
  }

  Widget _name(BuildContext context, ThemeData theme, bool online) => Row(
    spacing: Gap.medium,
    children: [
      DeviceIcon(system: device.system, reachable: online),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              device.name,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: strong),
            ),
            Tooltip(
              message: 'What does this mean?',
              child: InkWell(
                borderRadius: BorderRadius.circular(Sizes.smallCorner),
                onTap: () => showConnectionInfo(context),
                child: _status(context, theme, online),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  /// With the accent only for a device that is there. Both do the same.
  Widget _send(BuildContext context) {
    final onPressed = device.removedUs
        ? null
        : () => attempt(context, () => state.sendFiles([device]));
    const label = Text('Send files');
    return state.isOnline(device)
        ? FilledButton(onPressed: onPressed, child: label)
        : FilledButton.tonal(onPressed: onPressed, child: label);
  }

  Widget _actions(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Flexible(child: _send(context)),
      PopupMenuButton<void>(
        tooltip: 'More for ${device.name}',
        onOpened: () => onMenu(true),
        // Also after a choice, since the items have no values.
        onCanceled: () => onMenu(false),
        itemBuilder: (_) => [
          // Not a choice: it tells devices with the same name apart.
          PopupMenuItem(
            enabled: false,
            height: Sizes.menuLabel,
            child: Text(
              shortId(device),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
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
          PopupMenuItem(
            enabled: state.offline.isNotEmpty,
            onTap: () => _removeOffline(context),
            child: const Text('Remove all offline devices'),
          ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final name = _name(context, Theme.of(context), state.isOnline(device));
    final actions = _actions(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          Gap.large,
          Gap.medium,
          Gap.small,
          Gap.medium,
        ),
        child: LayoutBuilder(
          builder: (context, size) {
            // Below each other on very narrow screens and with large text.
            final needed = MediaQuery.textScalerOf(context).scale(320);
            if (size.maxWidth >= needed) {
              return Row(
                spacing: Gap.small,
                children: [
                  Expanded(child: name),
                  actions,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: Gap.small,
              children: [name, actions],
            );
          },
        ),
      ),
    );
  }
}
