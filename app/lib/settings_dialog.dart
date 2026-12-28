import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'lan.dart';
import 'settings_rows.dart';
import 'src/rust/api/engine.dart';
import 'updates.dart';

/// The settings on phones. Nothing counts until it is saved.
class SettingsDialog extends StatefulWidget {
  const SettingsDialog({required this.state, super.key});

  final AppState state;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final AppSettings _saved = widget.state.engine.settings();
  late final _name = TextEditingController(text: _saved.name);
  final _scroll = ScrollController();
  late String _folder = _saved.folder;
  late bool _reduceAnimations = _saved.reduceAnimations;
  late bool _lanAccess = _saved.lanAccess;
  late Appearance _appearance = _saved.appearance;
  late final bool _savedUpdates = widget.state.updates?.automatic ?? false;
  late bool _automaticUpdates = _savedUpdates;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _chooseFolder() async {
    final folder = await widget.state.pickFolder();
    if (folder != null && mounted) setState(() => _folder = folder);
  }

  Future<void> _save() async {
    final settings = AppSettings(
      name: _name.text.trim(),
      folder: _folder,
      reduceAnimations: _reduceAnimations,
      lanAccess: _lanAccess,
      appearance: _appearance,
    );
    try {
      await widget.state.saveSettings(settings);
      if (_automaticUpdates != _savedUpdates) {
        await widget.state.setAutomaticUpdates(_automaticUpdates);
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  List<Widget> _rows(ThemeData theme) => [
    Text('Settings', style: theme.textTheme.headlineSmall),
    const SizedBox(height: 16),
    About(state: widget.state),
    const Divider(height: 24),
    UpdateSettings(
      state: widget.state,
      automatic: _automaticUpdates,
      onAutomatic: (on) => setState(() => _automaticUpdates = on),
    ),
    const Divider(height: 24),
    NameSetting(controller: _name),
    const SizedBox(height: 16),
    FolderSetting(
      state: widget.state,
      folder: _folder,
      onChoose: _chooseFolder,
    ),
    const SizedBox(height: 16),
    ThemeSetting(
      appearance: _appearance,
      onChanged: (choice) => setState(() => _appearance = choice),
    ),
    AnimationSetting(
      reduce: _reduceAnimations,
      onReduce: (on) => setState(() => _reduceAnimations = on),
    ),
    LanSettings(
      state: widget.state,
      enabled: _lanAccess,
      onEnabled: (on) => setState(() => _lanAccess = on),
    ),
    DiagnosticsRow(state: widget.state),
  ];

  /// Always below the rows. Smaller only if they would otherwise take more
  /// than half of the dialog, as with huge text in a tiny window.
  Widget _buttons(ThemeData theme, BoxConstraints size, double space) {
    final width = size.maxWidth - 2 * space;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: space, vertical: space / 2),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: size.maxHeight / 2),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              overflowAlignment: OverflowBarAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(onPressed: _save, child: const Text('Save')),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screen = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    // Small windows need the space for the settings.
    final small = screen.width < 500 || screen.height - keyboard < 500;
    final space = small ? 16.0 : 24.0;
    return Dialog(
      insetPadding: small
          ? const EdgeInsets.all(8)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      // Rows end at the round corners.
      clipBehavior: Clip.antiAlias,
      constraints: const BoxConstraints(maxWidth: 480),
      child: Semantics(
        scopesRoute: true,
        namesRoute: true,
        explicitChildNodes: true,
        label: 'Settings',
        child: LayoutBuilder(
          builder: (context, size) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                // Always there, since nothing else shows that more follows.
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context)
                        .copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      controller: _scroll,
                      padding: EdgeInsets.fromLTRB(space, space, space, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _rows(theme),
                      ),
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              // Not among the rows, where it could be out of sight.
              if (_error != null)
                Flexible(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.fromLTRB(space, 8, space, 0),
                    child: Text(
                      _error!,
                      style: TextStyle(color: theme.colorScheme.error),
                    ),
                  ),
                ),
              _buttons(theme, size, space),
            ],
          ),
        ),
      ),
    );
  }
}
