import 'package:material_ui/material_ui.dart';

import 'app_state.dart';

/// The app never installs anything itself, so the user has to check the file.
const _checkFile = 'Check the SHA256SUMS on the release page.';
const _whatGitHubSees =
    'GitHub sees your IP address and the time, but nothing about this device.';

/// Tells about the automatic check before the first one, and about a new
/// version. Shows nothing if there is nothing to tell.
class UpdateBanner extends StatelessWidget {
  const UpdateBanner({required this.state, required this.onError, super.key});

  final AppState state;

  /// Runs an action, and shows the error if it fails.
  final void Function(Future<void> Function() action) onError;

  @override
  Widget build(BuildContext context) {
    if (state.asksAboutUpdates) {
      return _Banner(
        icon: Icons.update,
        text:
            'Sharelink asks GitHub once a day whether there is a new version. '
            '$_whatGitHubSees You can change this in Settings.',
        actions: [
          TextButton(
            onPressed: () => onError(() => state.answerAboutUpdates(false)),
            child: const Text('Turn off'),
          ),
          TextButton(
            onPressed: () => onError(() => state.answerAboutUpdates(true)),
            child: const Text('OK'),
          ),
        ],
      );
    }
    if (state.showsNewVersion) {
      return _Banner(
        icon: Icons.new_releases_outlined,
        text: 'Version ${state.newVersion} is available. $_checkFile',
        actions: [
          TextButton(
            onPressed: state.hideNewVersion,
            child: const Text('Later'),
          ),
          TextButton(
            onPressed: () => onError(state.showNewVersion),
            child: const Text('Download'),
          ),
        ],
      );
    }
    return const SizedBox.shrink();
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.text,
    required this.actions,
  });

  final IconData icon;
  final String text;
  final List<Widget> actions;

  /// With large text on a small screen, it scrolls and leaves room for the
  /// devices.
  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height / 2,
    ),
    child: SingleChildScrollView(
      child: MaterialBanner(
        leading: Icon(icon),
        content: Text(text),
        actions: actions,
      ),
    ),
  );
}

/// The part of Settings about new versions. The switch is saved together with
/// the other settings.
class UpdateSettings extends StatefulWidget {
  const UpdateSettings({
    required this.state,
    required this.automatic,
    required this.onAutomatic,
    super.key,
  });

  final AppState state;
  final bool automatic;
  final ValueChanged<bool> onAutomatic;

  @override
  State<UpdateSettings> createState() => _UpdateSettingsState();
}

class _UpdateSettingsState extends State<UpdateSettings> {
  bool _busy = false;
  String _result = '';

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _result = '';
    });
    var result = '';
    try {
      await widget.state.checkForUpdate();
      if (widget.state.newVersion.isEmpty) result = "You're up to date";
    } catch (e) {
      result = "Couldn't check: $e";
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  Future<void> _download() async {
    try {
      await widget.state.showNewVersion();
    } catch (e) {
      if (mounted) setState(() => _result = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: widget.state,
      builder: (context, _) {
        final newer = widget.state.newVersion;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            Text('Updates', style: theme.textTheme.titleMedium),
            Text('Installed: ${widget.state.engine.version()}'),
            if (newer.isNotEmpty)
              Text('Version $newer is available. $_checkFile'),
            if (_result.isNotEmpty) Text(_result),
            Wrap(
              spacing: 8,
              children: [
                TextButton.icon(
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(_busy ? 'Checking' : 'Check now'),
                  onPressed: _busy ? null : _check,
                ),
                if (newer.isNotEmpty)
                  TextButton.icon(
                    icon: const Icon(Icons.open_in_new, size: 18),
                    label: const Text('Download'),
                    onPressed: _download,
                  ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Check for updates automatically'),
              subtitle: const Text('Once a day at most. $_whatGitHubSees'),
              value: widget.automatic,
              onChanged: widget.onAutomatic,
            ),
          ],
        );
      },
    );
  }
}
