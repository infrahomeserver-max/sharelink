import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'home_screen.dart';

/// Asks which devices to send to, and then for the files.
Future<void> showSendSheet(BuildContext context, AppState state) async {
  final send = await showModalBottomSheet<Future<void> Function()>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _SendSheet(state: state),
  );
  // After the sheet has closed, so that errors are shown on the screen.
  if (send != null && context.mounted) await attempt(context, send);
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({required this.state});

  final AppState state;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  final _chosen = <String>{};

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return SafeArea(
      child: ListenableBuilder(
        listenable: state,
        builder: (context, _) {
          // A device can be removed while this is open.
          final to = state.devices
              .where((d) => _chosen.contains(d.id))
              .toList();
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Send to', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                for (final device in state.devices)
                  CheckboxListTile(
                    value: _chosen.contains(device.id),
                    onChanged: (yes) => setState(() {
                      yes! ? _chosen.add(device.id) : _chosen.remove(device.id);
                    }),
                    secondary: DeviceIcon(
                      reachable: state.reachable.contains(device.id),
                    ),
                    title: Text(device.name),
                    subtitle: Text(presence(state, device)),
                  ),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: to.isEmpty
                      ? null
                      : () => Navigator.pop(context, () => state.sendFiles(to)),
                  child: const Text('Choose files'),
                ),
                if (state.pickFolder != null)
                  TextButton(
                    onPressed: to.isEmpty
                        ? null
                        : () => Navigator.pop(
                            context,
                            () => state.sendFolder(to),
                          ),
                    child: const Text('Choose a folder'),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
