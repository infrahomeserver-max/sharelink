import 'dart:math';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'help_screen.dart';
import 'lan.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

/// Tells devices with the same name apart. Too short to prove anything.
String shortId(Device device) =>
    'ID ${device.id.substring(0, min(8, device.id.length))}';

/// Null for a device that has not said what it runs.
String? systemName(DeviceSystem? system) => switch (system) {
  DeviceSystem.linux => 'Linux',
  DeviceSystem.windows => 'Windows',
  DeviceSystem.macOs => 'macOS',
  DeviceSystem.android => 'Android',
  null => null,
};

IconData systemIcon(DeviceSystem? system) => switch (system) {
  DeviceSystem.linux => Icons.terminal,
  DeviceSystem.windows => Icons.window,
  DeviceSystem.macOs => Icons.laptop_mac,
  DeviceSystem.android => Icons.android,
  null => Icons.devices,
};

/// The system of a device and whether it is there, in one short line such as
/// "Linux · yesterday". A screen reader says it in full.
class DeviceStatus extends StatelessWidget {
  const DeviceStatus({required this.state, required this.device, super.key});

  final AppState state;
  final Device device;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final system = systemName(device.system);
    final online = state.isOnline(device);
    var status = shortPresence(context, state, device);
    if (system == null) {
      status = '${status[0].toUpperCase()}${status.substring(1)}';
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
      semanticsLabel: [?system, presence(context, state, device)].join(', '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodySmall?.copyWith(
        color: colors.onSurfaceVariant,
      ),
    );
  }
}

/// Shows the system a device runs, with a full green dot while it is on this
/// network, and an empty grey ring otherwise. The text next to it says the
/// same, for those who cannot see the difference.
class DeviceIcon extends StatelessWidget {
  const DeviceIcon({required this.system, required this.reachable, super.key});

  final DeviceSystem? system;
  final bool reachable;

  static const dot = ValueKey('dot');

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: Sizes.deviceIcon,
      child: Stack(
        children: [
          _icon(colors),
          Positioned(
            right: 0,
            bottom: 0,
            // Keeps the dot apart from the icon.
            child: Container(
              width: Sizes.dot,
              height: Sizes.dot,
              padding: const EdgeInsets.all(Sizes.dotGap),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                // Like the card below it.
                color: colors.surfaceContainer,
              ),
              child: DecoratedBox(
                key: dot,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: reachable ? onlineColor(colors) : null,
                  border: reachable
                      ? null
                      : Border.all(color: colors.outline, width: Sizes.dotRing),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _icon(ColorScheme colors) {
    return CircleAvatar(
      radius: Sizes.deviceCircle,
      backgroundColor: reachable
          ? colors.primaryContainer
          : colors.surfaceContainerHighest,
      child: Icon(
        systemIcon(system),
        size: Sizes.smallIcon,
        color: reachable ? colors.onPrimaryContainer : colors.onSurfaceVariant,
      ),
    );
  }
}

/// What is known about a paired device.
Future<void> showDeviceDetails(
  BuildContext context,
  AppState state,
  Device device,
) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    icon: Icon(systemIcon(device.system)),
    title: Text(device.name),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.medium,
        children: [
          _Detail('System', systemName(device.system) ?? 'Not known yet'),
          _Detail('Sharelink version', device.version ?? 'Not known yet'),
          _Detail('Connection', presenceDetails(context, state, device)),
          _Detail('Device ID', device.id),
          if (device.system == null || device.version == null)
            Text(
              'Devices tell each other this with every transfer. Older '
              'versions of Sharelink do not say which system they run on.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (state.engine.settings().lanAccess && !device.removedUs)
            AddressField(state: state, device: device),
          if (!state.reachable.contains(device.id) && !device.removedUs)
            HelpButton(state: state),
        ],
      ),
    ),
    actions: [
      OutlinedButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Close'),
      ),
    ],
  ),
);

class _Detail extends StatelessWidget {
  const _Detail(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(label, style: Theme.of(context).textTheme.labelMedium),
      SelectableText(value),
    ],
  );
}
