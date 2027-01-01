import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'app_update.dart';
import 'theme.dart';

/// Only where the app cannot install it, so that the user has to check it.
const _checkFile = 'Check the SHA256SUMS on the release page.';
const _whatGitHubSees =
    'GitHub sees your IP address and the time, but nothing about this device.';

bool _canInstall(AppState state) => state.updates?.canInstall ?? false;

String _isAvailable(AppState state) {
  final text = 'Version ${state.newVersion} is available.';
  return _canInstall(state) ? text : '$text $_checkFile';
}

/// Starts the update. On Android, the first one needs a permission, which is
/// explained before.
Future<void> _update(BuildContext context, AppState state) async {
  final installer = state.installer;
  try {
    if (installer != null && await installer.mustAllow()) {
      if (!context.mounted) return;
      final agreed = await showDialog<bool>(
        context: context,
        builder: (context) => const _AllowInstalling(),
      );
      if (agreed != true) return;
      if (!await installer.allow()) {
        throw 'Sharelink may not install updates. You can still use Download';
      }
    }
  } catch (e) {
    state.update.failed('$e');
    return;
  }
  await state.startUpdate();
}

class _AllowInstalling extends StatelessWidget {
  const _AllowInstalling();

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: const Text('Allow Sharelink to install its updates'),
    content: const Text(
      'Android needs your permission for this once. On the next page, turn on '
      '"Allow from this source" and go back. If Sharelink closes, open it '
      'again and tap Update again.\n\n'
      'Sharelink uses this only for its own updates, and only after you tap '
      'Update. Android also asks you before each one.',
    ),
    actions: [
      OutlinedButton(
        onPressed: () => Navigator.pop(context, false),
        child: const Text('Not now'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, true),
        child: const Text('Continue'),
      ),
    ],
  );
}

/// What the update does, or why the last one failed. Nothing if there is
/// neither.
class _Progress extends StatelessWidget {
  const _Progress({required this.state});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    final update = state.update;
    final (done, total) = (update.done, update.total);
    final text = switch (update.step) {
      null when update.problem.isEmpty => '',
      null => 'Not updated: ${update.problem}.',
      UpdateStep.waiting => 'The update waits until the transfers have ended',
      UpdateStep.downloading when total == 0 => 'Starting the download…',
      UpdateStep.downloading =>
        'Downloading ${formatBytes(done)} of ${formatBytes(total)}',
      UpdateStep.reconnecting => 'The connection was lost. Trying again…',
      UpdateStep.checking => 'Checking the download…',
      UpdateStep.installing =>
        state.installer == null
            ? 'Sharelink closes now, and opens again with the new version'
            : 'Android asks you next',
    };
    if (text.isEmpty) return const SizedBox.shrink();
    final downloads =
        update.step == UpdateStep.downloading ||
        update.step == UpdateStep.reconnecting;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      spacing: Gap.small,
      children: [
        Text(text),
        if (downloads && total > 0)
          LinearProgressIndicator(
            value: done / total,
            semanticsLabel: 'Download of the update',
          ),
      ],
    );
  }
}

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
        content: const Text(
          'Sharelink asks GitHub once a day whether there is a new version. '
          '$_whatGitHubSees You can change this in Settings.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => onError(() => state.answerAboutUpdates(false)),
            child: const Text('Turn off'),
          ),
          OutlinedButton(
            onPressed: () => onError(() => state.answerAboutUpdates(true)),
            child: const Text('OK'),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: state.update,
      builder: (context, _) => _newVersion(context),
    );
  }

  Widget _newVersion(BuildContext context) {
    final step = state.update.step;
    if (step == null && !state.showsNewVersion) return const SizedBox.shrink();
    return _Banner(
      icon: Icons.new_releases_outlined,
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.small,
        children: [
          Text(_isAvailable(state)),
          _Progress(state: state),
        ],
      ),
      actions: step != null
          ? [
              OutlinedButton(
                onPressed: step.canCancel
                    ? () => onError(state.update.cancel)
                    : null,
                child: const Text('Cancel'),
              ),
            ]
          : [
              OutlinedButton(
                onPressed: state.hideNewVersion,
                child: const Text('Later'),
              ),
              OutlinedButton(
                onPressed: () => onError(state.showNewVersion),
                child: const Text('Download'),
              ),
              if (_canInstall(state))
                FilledButton(
                  onPressed: () => _update(context, state),
                  child: const Text('Update'),
                ),
            ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.icon,
    required this.content,
    required this.actions,
  });

  final IconData icon;
  final Widget content;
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
        content: content,
        actions: actions,
      ),
    ),
  );
}

/// The part of Settings about new versions.
class UpdateSettings extends StatefulWidget {
  const UpdateSettings({
    required this.state,
    required this.onAutomatic,
    super.key,
  });

  final AppState state;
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
      if (widget.state.newVersion.isEmpty) {
        result = 'You have the latest version';
      }
    } catch (e) {
      result = 'Could not check: $e';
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

  Future<void> _copy() async {
    final command = widget.state.updates?.installCommand ?? '';
    await Clipboard.setData(ClipboardData(text: command));
    if (!mounted) return;
    setState(
      () => _result =
          'Copied. Close Sharelink, then paste the command into a terminal.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return ListenableBuilder(
      listenable: Listenable.merge([state, state.update]),
      builder: (context, _) {
        final newer = state.newVersion;
        final step = state.update.step;
        final canInstall = _canInstall(state);
        // Only on computers.
        final command = state.updates?.installCommand ?? '';
        final offersCommand =
            newer.isNotEmpty &&
            command.isNotEmpty &&
            (!canInstall || state.update.problem.isNotEmpty);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: Gap.small,
          children: [
            Text('Installed: ${state.engine.version()}'),
            if (newer.isNotEmpty) Text(_isAvailable(state)),
            _Progress(state: state),
            if (_result.isNotEmpty) Text(_result),
            Wrap(
              spacing: Gap.small,
              runSpacing: Gap.small,
              children: [
                if (step != null)
                  OutlinedButton(
                    onPressed: step.canCancel ? state.update.cancel : null,
                    child: const Text('Cancel'),
                  )
                else ...[
                  if (canInstall)
                    FilledButton(
                      onPressed: () => _update(context, state),
                      child: const Text('Update'),
                    ),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.refresh, size: Sizes.smallIcon),
                    label: Text(_busy ? 'Checking…' : 'Check for updates'),
                    onPressed: _busy ? null : _check,
                  ),
                  if (newer.isNotEmpty)
                    OutlinedButton.icon(
                      icon: const Icon(
                        Icons.open_in_new,
                        size: Sizes.smallIcon,
                      ),
                      label: const Text('Download'),
                      onPressed: _download,
                    ),
                  if (offersCommand)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: Sizes.smallIcon),
                      label: const Text('Copy install command'),
                      onPressed: _copy,
                    ),
                ],
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Check automatically, once a day at most'),
              value: state.updates?.automatic ?? false,
              onChanged: widget.onAutomatic,
            ),
          ],
        );
      },
    );
  }
}
