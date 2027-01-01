import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'diagnostics_screen.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

/// The rows of the settings page. Each only shows a value and tells about a
/// change. The page saves it.

class NameSetting extends StatelessWidget {
  const NameSetting({
    required this.controller,
    required this.focus,
    required this.onDone,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode focus;

  /// Called for Enter.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    maxLength: 64,
    onSubmitted: (_) => onDone(),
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
          const SizedBox(height: Gap.small),
          OutlinedButton(
            onPressed: onChoose,
            child: const Text('Choose another folder'),
          ),
        ],
      ],
    );
  }
}

class ThemeSetting extends StatelessWidget {
  const ThemeSetting({
    required this.appearance,
    required this.onChanged,
    super.key,
  });

  final Appearance appearance;
  final ValueChanged<Appearance> onChanged;

  static String name(Appearance appearance) => switch (appearance) {
    Appearance.system => 'System',
    Appearance.light => 'Light',
    Appearance.dark => 'Dark',
  };

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Gap.small),
    // The choices move below the title if there is no room next to it.
    child: SizedBox(
      width: double.infinity,
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: Gap.large,
        runSpacing: Gap.small,
        children: [
          Text('Theme', style: Theme.of(context).textTheme.bodyLarge),
          Semantics(
            label: 'Theme',
            explicitChildNodes: true,
            // Chips instead of one bar, since they wrap with large text.
            child: Wrap(
              spacing: Gap.small,
              runSpacing: Gap.small,
              children: [
                for (final choice in Appearance.values)
                  ChoiceChip(
                    label: Text(name(choice)),
                    selected: choice == appearance,
                    onSelected: (_) => onChanged(choice),
                  ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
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
