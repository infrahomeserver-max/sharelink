import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'diagnostics_screen.dart';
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
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: Gap.small, bottom: Gap.tiny),
    child: TextField(
      controller: controller,
      focusNode: focus,
      maxLength: 64,
      onSubmitted: (_) => onDone(),
      decoration: const InputDecoration(
        labelText: 'Name of this device',
        border: fieldBorder,
        isDense: true,
        // Nobody needs to count letters here.
        counterText: '',
      ),
    ),
  );
}

/// A name with something next to it, which moves below if there is no room.
class SettingRow extends StatelessWidget {
  const SettingRow({
    required this.title,
    required this.child,
    this.details,
    super.key,
  });

  final String title;

  /// In small letters below the title.
  final String? details;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: Sizes.row),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        runAlignment: WrapAlignment.center,
        spacing: Gap.medium,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title, style: theme.textTheme.bodyLarge),
              if (details case final details?)
                Text(
                  details,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
            ],
          ),
          child,
        ],
      ),
    );
  }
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
  Widget build(BuildContext context) => SettingRow(
    title: 'Save received files in',
    details: state.canChangeReceiveFolder ? folder : 'Downloads/Sharelink',
    child: state.canChangeReceiveFolder
        ? OutlinedButton(onPressed: onChoose, child: const Text('Change'))
        : const SizedBox.shrink(),
  );
}

/// One of a few choices.
class ChoiceSetting<T> extends StatelessWidget {
  const ChoiceSetting({
    required this.title,
    required this.choices,
    required this.chosen,
    required this.onChanged,
    super.key,
  });

  final String title;

  /// Each with its name.
  final Map<T, String> choices;
  final T chosen;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) => SettingRow(
    title: title,
    child: Semantics(
      label: title,
      explicitChildNodes: true,
      // Chips instead of one bar, since they wrap with large text.
      child: Wrap(
        spacing: Gap.small,
        children: [
          for (final MapEntry(key: choice, value: name) in choices.entries)
            ChoiceChip(
              label: Text(name),
              // The color and the border say it too, and nothing moves.
              showCheckmark: false,
              selected: choice == chosen,
              onSelected: (_) => onChanged(choice),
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
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => DiagnosticsScreen(state: state)),
    ),
  );
}
