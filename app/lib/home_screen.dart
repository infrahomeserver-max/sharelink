import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'compact.dart';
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

  /// Devices and transfers, where there is no room for two panes.
  Widget _tabs(BuildContext context) {
    const padding = EdgeInsets.fromLTRB(
      Gap.medium,
      Gap.tiny,
      Gap.medium,
      Gap.large,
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
      ],
    );
  }

  /// Transfers run on while another tab is open, so their number is in sight.
  Widget _tabRow() {
    final active = state.transfers.where((t) => t.active).length;
    return TabRow(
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
              Gap.large,
              0,
              Gap.small,
              Gap.large,
            ),
            children: _devices(context, title: true),
          ),
        ),
      ),
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(
            Gap.small,
            0,
            Gap.large,
            Gap.large,
          ),
          children: _transfers(context, title: true),
        ),
      ),
    ],
  );

  /// Without a [title], the tab says it, and there is room for another button
  /// in the same row.
  List<Widget> _devices(BuildContext context, {required bool title}) {
    final several = state.devices.length > 1
        ? OutlinedButton(
            child: const Text('Send to several'),
            onPressed: () => showSendSheet(context, state),
          )
        : null;
    return [
      _Heading(
        title ? const _HeadingText('Devices') : several,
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
      if (title && several != null)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.only(top: Gap.tiny),
            child: several,
          ),
        ),
    ];
  }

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
    final ended = transfers.any((t) => !t.active);
    return [
      // On a tab, there is no empty row above the transfers.
      if (title || ended)
        _Heading(
          title ? const _HeadingText('Transfers') : null,
          action: ended
              ? OutlinedButton(
                  onPressed: () => _clearFinished(context),
                  child: const Text('Clear finished'),
                )
              : null,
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
      ],
    );
    // Around the panes too, so that the same tab is open after a phone was held
    // sideways.
    return _isNew ? body : Tabs(count: 2, child: body);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const _Title(),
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
    spacing: Gap.small,
    children: [
      Mark(),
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
          const Mark.large(),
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
    : text = 'No transfers yet. Send a file to start.';

  const EmptyHint.devices({super.key})
    : text = 'No devices yet. Pair a device.';

  final String text;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: const EdgeInsets.all(Gap.medium),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: Gap.medium,
        children: [
          const Mark(),
          Flexible(
            child: Text(text, style: TextStyle(color: color)),
          ),
        ],
      ),
    );
  }
}

/// A small row above a list.
class _Heading extends StatelessWidget {
  const _Heading(this.first, {required this.action});

  final Widget? first;
  final Widget? action;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: Sizes.touch),
    // Wraps on narrow screens and with large text.
    child: Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      runAlignment: WrapAlignment.center,
      spacing: Gap.small,
      // Something at the start keeps the action at the end.
      children: [first ?? const SizedBox.shrink(), ?action],
    ),
  );
}

class _HeadingText extends StatelessWidget {
  const _HeadingText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(context).textTheme.titleMedium
        ?.copyWith(fontWeight: strong),
  );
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

  /// All of it explains the status, so that it is easy to hit.
  Widget _name(BuildContext context) => Tooltip(
    message: 'What does this mean?',
    child: InkWell(
      borderRadius: BorderRadius.circular(Sizes.smallCorner),
      onTap: () => showConnectionInfo(context),
      child: Row(
        spacing: Gap.small,
        children: [
          DeviceIcon(system: device.system, reachable: state.isOnline(device)),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  device.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium
                      ?.copyWith(fontWeight: strong),
                ),
                DeviceStatus(state: state, device: device),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  /// With the accent only for a device that is there. Both do the same.
  Widget _send(BuildContext context) {
    final onPressed = device.removedUs
        ? null
        : () => attempt(context, () => state.sendFiles([device]));
    final label = Text('Send', semanticsLabel: 'Send files to ${device.name}');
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
  Widget build(BuildContext context) =>
      CompactCard(main: _name(context), actions: _actions(context));
}
