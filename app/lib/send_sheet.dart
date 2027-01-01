import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'device_info.dart';
import 'home_screen.dart';
import 'theme.dart';

/// Asks which devices to send to, and then for the files, unless another app
/// has [shared] them already.
Future<void> showSendSheet(
  BuildContext context,
  AppState state, {
  bool shared = false,
}) async {
  final send = await showModalBottomSheet<Future<void> Function()>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => _SendSheet(state: state, shared: shared),
  );
  // After the sheet has closed, so that errors are shown on the screen.
  if (send != null && context.mounted) {
    await attempt(context, send);
  } else if (shared) {
    state.discardShared();
  }
}

/// Opens the sheet above any screen when another app shares files.
class SharedFilesLayer extends StatefulWidget {
  const SharedFilesLayer({required this.state, required this.child, super.key});

  final AppState state;
  final Widget child;

  @override
  State<SharedFilesLayer> createState() => _SharedFilesLayerState();
}

class _SharedFilesLayerState extends State<SharedFilesLayer> {
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_check);
    // Files may have arrived before the first screen.
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  @override
  void dispose() {
    widget.state.removeListener(_check);
    super.dispose();
  }

  Future<void> _check() async {
    final state = widget.state;
    if (!mounted || _asking || state.shared.isEmpty) return;
    _asking = true;
    try {
      if (state.devices.isEmpty) {
        state.discardShared(
          reason: 'Pair a device first, and then share the files again.',
        );
      } else {
        await showSendSheet(context, state, shared: true);
      }
    } finally {
      _asking = false;
    }
    // More may have been shared while the last ones were sent.
    await _check();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({required this.state, required this.shared});

  final AppState state;
  final bool shared;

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
          // A device can be removed while this is open, here or there.
          final to = state.devices
              .where((d) => _chosen.contains(d.id) && !d.removedUs)
              .toList();
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(
              Gap.large,
              0,
              Gap.large,
              Gap.large,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Send to', style: Theme.of(context).textTheme.titleLarge),
                if (widget.shared)
                  Text(
                    switch (state.shared) {
                      [final path] => path.split('/').last,
                      final paths => '${paths.length} files',
                    },
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                const SizedBox(height: Gap.small),
                for (final device in state.devices)
                  CheckboxListTile(
                    enabled: !device.removedUs,
                    value: to.contains(device),
                    onChanged: (yes) => setState(() {
                      yes! ? _chosen.add(device.id) : _chosen.remove(device.id);
                    }),
                    secondary: DeviceIcon(
                      system: device.system,
                      reachable: state.isOnline(device),
                    ),
                    title: Text(device.name),
                    subtitle: Text(presence(context, state, device)),
                  ),
                const SizedBox(height: Gap.medium),
                FilledButton(
                  onPressed: to.isEmpty
                      ? null
                      : () => Navigator.pop(
                          context,
                          () => widget.shared
                              ? state.sendShared(to)
                              : state.sendFiles(to),
                        ),
                  child: Text(widget.shared ? 'Send' : 'Choose files'),
                ),
                if (!widget.shared) ...[
                  const SizedBox(height: Gap.small),
                  OutlinedButton(
                    onPressed: to.isEmpty
                        ? null
                        : () => Navigator.pop(
                            context,
                            () => state.sendFolder(to),
                          ),
                    child: const Text('Choose a folder'),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}
