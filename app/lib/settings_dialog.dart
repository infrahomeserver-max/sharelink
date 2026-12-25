import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'diagnostics_screen.dart';
import 'lan.dart';
import 'src/rust/api/engine.dart';
import 'updates.dart';

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({required this.state, super.key});

  final AppState state;

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final AppSettings _saved = widget.state.engine.settings();
  late final _name = TextEditingController(text: _saved.name);
  late String _folder = _saved.folder;
  late bool _reduceAnimations = _saved.reduceAnimations;
  late bool _lanAccess = _saved.lanAccess;
  late final bool _savedUpdates = widget.state.updates?.automatic ?? false;
  late bool _automaticUpdates = _savedUpdates;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: const Text('Settings'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            About(state: widget.state),
            const Divider(height: 24),
            UpdateSettings(
              state: widget.state,
              automatic: _automaticUpdates,
              onAutomatic: (on) => setState(() => _automaticUpdates = on),
            ),
            const Divider(height: 24),
            TextField(
              controller: _name,
              maxLength: 64,
              decoration: const InputDecoration(
                labelText: 'Name of this device',
                helperText:
                    'Paired devices see a new name with the next transfer',
                helperMaxLines: 2,
              ),
            ),
            const SizedBox(height: 16),
            const Text('Save received files in'),
            if (!widget.state.canChangeReceiveFolder)
              Text('Downloads/Sharelink', style: theme.textTheme.bodyLarge)
            else ...[
              Text(_folder, style: theme.textTheme.bodyLarge),
              const SizedBox(height: 8),
              OutlinedButton(
                onPressed: _chooseFolder,
                child: const Text('Choose another folder'),
              ),
            ],
            const SizedBox(height: 16),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Reduce animations'),
              subtitle: const Text(
                'Always on if your system is set to reduce them',
              ),
              value: _reduceAnimations,
              onChanged: (on) => setState(() => _reduceAnimations = on),
            ),
            LanSettings(
              state: widget.state,
              enabled: _lanAccess,
              onEnabled: (on) => setState(() => _lanAccess = on),
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Diagnostics'),
              subtitle: const Text('How this device looks for others'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => DiagnosticsScreen(state: widget.state),
                ),
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
