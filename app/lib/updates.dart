import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'app_update.dart';
import 'notice.dart';
import 'theme.dart';

bool _canInstall(AppState state) => state.updates?.canInstall ?? false;

/// A new version, and everything that happens from the tap on "Update" to the
/// restart, in the same line. Nothing if there is nothing to tell.
class UpdateLine extends StatelessWidget {
  const UpdateLine({
    required this.state,
    required this.onError,
    this.bare = false,
    super.key,
  });

  final AppState state;

  /// Runs an action, and shows the error if it fails.
  final void Function(Future<void> Function() action) onError;

  /// On the card in Settings, where a new version cannot be hidden.
  final bool bare;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state, state.update]),
    builder: (context, _) {
      final step = state.update.step;
      if (step != null) return _running(step);
      if (state.update.problem.isNotEmpty) return _failed();
      final shown = bare ? state.newVersion.isNotEmpty : state.showsNewVersion;
      return shown ? _offer() : const SizedBox.shrink();
    },
  );

  Widget _offer() => NoticeLine(
    bare: bare,
    text: 'Version ${state.newVersion} is available',
    actions: [
      if (_canInstall(state))
        FilledButton(
          onPressed: () => unawaited(state.startUpdate()),
          child: const Text('Update'),
        )
      else
        OutlinedButton(
          onPressed: () => onError(state.showNewVersion),
          child: const Text('Download'),
        ),
    ],
    closeLabel: 'Later',
    onClose: bare ? null : state.hideNewVersion,
  );

  Widget _failed() => NoticeLine(
    bare: bare,
    text: 'Not updated: ${state.update.problem}',
    isError: true,
    actions: [
      OutlinedButton(
        onPressed: () => unawaited(state.startUpdate()),
        child: const Text('Try again'),
      ),
    ],
    onClose: () {
      state.update.forgetProblem();
      if (!bare) state.hideNewVersion();
    },
  );

  Widget _running(UpdateStep step) {
    final update = state.update;
    final (done, total) = (update.done, update.total);
    final downloads =
        step == UpdateStep.downloading || step == UpdateStep.reconnecting;
    return NoticeLine(
      bare: bare,
      text: switch (step) {
        UpdateStep.allowing => 'Android asks for your permission',
        UpdateStep.waiting => 'The update waits for the transfers to end',
        UpdateStep.downloading when total == 0 => 'Starting the download…',
        UpdateStep.downloading =>
          'Downloading ${formatBytes(done)} of ${formatBytes(total)}',
        UpdateStep.reconnecting => 'Connection lost. Trying again…',
        UpdateStep.checking => 'Checking the download…',
        UpdateStep.ready => 'Version ${state.newVersion} is ready',
        UpdateStep.installing =>
          state.installer == null ? 'Restarting…' : 'Android asks you next',
      },
      // The numbers would be read out again and again.
      announce: step != UpdateStep.downloading,
      progress: downloads && total > 0 ? done / total : null,
      progressLabel: 'Download of the update',
      actions: [
        if (step == UpdateStep.ready)
          FilledButton(onPressed: update.restart, child: const Text('Restart')),
      ],
      closeLabel: step == UpdateStep.ready ? 'Later' : 'Cancel the update',
      onClose: !step.canCancel
          ? null
          : () {
              onError(update.cancel);
              if (step == UpdateStep.ready) state.hideNewVersion();
            },
    );
  }
}

/// Everything that the main screen tells above its lists.
class Notices extends StatelessWidget {
  const Notices({required this.state, required this.onError, super.key});

  final AppState state;
  final void Function(Future<void> Function() action) onError;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (state.asksAboutUpdates)
        NoticeLine(
          text:
              'Sharelink asks GitHub once a day for a new version. GitHub sees '
              'your IP address, but nothing about this device.',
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
        )
      else
        UpdateLine(state: state, onError: onError),
      if (state.notice.isNotEmpty)
        NoticeLine(text: state.notice, onClose: state.dismissNotice),
    ],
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

  Future<void> _try(Future<void> Function() action) async {
    try {
      await action();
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
        // Only on computers.
        final command = state.updates?.installCommand ?? '';
        final offersCommand =
            state.newVersion.isNotEmpty &&
            command.isNotEmpty &&
            (!_canInstall(state) || state.update.problem.isNotEmpty);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            UpdateLine(
              state: state,
              bare: true,
              onError: (action) => unawaited(_try(action)),
            ),
            if (_result.isNotEmpty) Text(_result),
            if (state.update.step == null)
              Wrap(
                spacing: Gap.small,
                children: [
                  OutlinedButton.icon(
                    icon: const Icon(Icons.refresh, size: Sizes.smallIcon),
                    label: Text(_busy ? 'Checking…' : 'Check for updates'),
                    onPressed: _busy ? null : _check,
                  ),
                  if (offersCommand)
                    OutlinedButton.icon(
                      icon: const Icon(Icons.copy, size: Sizes.smallIcon),
                      label: const Text('Copy install command'),
                      onPressed: _copy,
                    ),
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
