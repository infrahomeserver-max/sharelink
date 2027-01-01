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
                // A card itself lets the icon through.
                color: colors.surfaceContainer,
              ),
              child: DecoratedBox(
                key: dot,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: reachable ? onlineColor(colors) : null,
                  boxShadow: reachable ? glowOf(onlineColor(colors)) : null,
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
        semanticLabel: systemName(system),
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
      TextButton(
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
