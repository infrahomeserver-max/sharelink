import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'diagnostics_screen.dart';

/// The settings that the dialog and the page share. Each only shows a value and
/// tells about a change. When that is saved is up to the dialog or the page.

class NameSetting extends StatelessWidget {
  const NameSetting({
    required this.controller,
    this.focus,
    this.onDone,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode? focus;

  /// Called for Enter.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    maxLength: 64,
    onSubmitted: onDone == null ? null : (_) => onDone!(),
    decoration: const InputDecoration(
      labelText: 'Name of this device',
      helperText: 'Paired devices see a new name with the next transfer',
      helperMaxLines: 2,
    ),
  );
}

class FolderSetting extends StatelessWidget {
  const FolderSetting({
    required this.state,
    required this.folder,
    required this.onChoose,
    super.key,
  });

  final AppState state;
  final String folder;
  final VoidCallback onChoose;

  @override
  Widget build(BuildContext context) {
    final large = Theme.of(context).textTheme.bodyLarge;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Save received files in'),
        if (!state.canChangeReceiveFolder)
          Text('Downloads/Sharelink', style: large)
        else ...[
          Text(folder, style: large),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: onChoose,
            child: const Text('Choose another folder'),
          ),
        ],
      ],
    );
  }
}

class AnimationSetting extends StatelessWidget {
  const AnimationSetting({
    required this.reduce,
    required this.onReduce,
    super.key,
  });

  final bool reduce;
  final ValueChanged<bool> onReduce;

  @override
  Widget build(BuildContext context) => SwitchListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('Reduce animations'),
    subtitle: const Text('Always on if your system is set to reduce them'),
    value: reduce,
    onChanged: onReduce,
  );
}

class DiagnosticsRow extends StatelessWidget {
  const DiagnosticsRow({required this.state, super.key});

  final AppState state;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('Diagnostics'),
    subtitle: const Text('How this device looks for others'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DiagnosticsScreen(state: state)),
    ),
  );
}
