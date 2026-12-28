import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'lan.dart';
import 'settings_dialog.dart';
import 'settings_rows.dart';
import 'src/rust/api/engine.dart';
import 'updates.dart';

/// Shows the settings the way that fits the system: a dialog on Android, and a
/// page everywhere else.
Future<void> openSettings(BuildContext context, AppState state) =>
    defaultTargetPlatform == TargetPlatform.android
    ? showDialog<void>(
        context: context,
        builder: (_) => SettingsDialog(state: state),
      )
    : Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SettingsPage(state: state)),
      );

/// The settings in groups. Each change is saved at once. Nothing here depends
/// on the system it runs on.
class SettingsPage extends StatefulWidget {
  const SettingsPage({required this.state, super.key});

  final AppState state;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  /// What is saved, and so what the page shows.
  late AppSettings _saved = widget.state.engine.settings();
  late final _name = TextEditingController(text: _saved.name);
  final _nameFocus = FocusNode();
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) unawaited(_saveName());
    });
  }

  @override
  void dispose() {
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  /// One after the other, since each saves all settings. Otherwise, one could
  /// undo the change of another.
  Future<void> _last = Future.value();

  Future<void> _try(Future<void> Function() save) =>
      _last = _last.then((_) async {
        String? error;
        try {
          await save();
        } catch (e) {
          error = 'This could not be saved: $e';
        }
        if (mounted) setState(() => _error = error);
      });

  Future<void> _save({
    String? name,
    String? folder,
    bool? reduceAnimations,
    bool? lanAccess,
    Appearance? appearance,
  }) => _try(() async {
    final settings = AppSettings(
      name: name ?? _saved.name,
      folder: folder ?? _saved.folder,
      reduceAnimations: reduceAnimations ?? _saved.reduceAnimations,
      lanAccess: lanAccess ?? _saved.lanAccess,
      appearance: appearance ?? _saved.appearance,
    );
    // Enter also takes the focus away, which asks twice to save a name.
    if (settings == _saved) return;
    await widget.state.saveSettings(settings);
    _saved = settings;
  });

  /// Not with every letter, since other devices would see half a name.
  Future<void> _saveName() async {
    final name = _name.text.trim();
    if (name != _saved.name) await _save(name: name);
  }

  Future<void> _chooseFolder() async {
    final folder = await widget.state.pickFolder();
    if (folder != null && mounted) await _save(folder: folder);
  }

  List<Widget> _groups() {
    final state = widget.state;
    return [
      _Group(
        title: 'General',
        children: [
          NameSetting(controller: _name, focus: _nameFocus, onDone: _saveName),
          ThemeSetting(
            appearance: _saved.appearance,
            onChanged: (choice) => _save(appearance: choice),
          ),
          AnimationSetting(
            reduce: _saved.reduceAnimations,
            onReduce: (on) => _save(reduceAnimations: on),
          ),
        ],
      ),
      _Group(
        title: 'Network and LAN',
        children: [
          LanSettings(
            state: state,
            enabled: _saved.lanAccess,
            savesAtOnce: true,
            onEnabled: (on) => _save(lanAccess: on),
          ),
          DiagnosticsRow(state: state),
        ],
      ),
      // The next one and the last one have their titles inside.
      _Group(
        children: [
          ListenableBuilder(
            listenable: state,
            builder: (_, _) => UpdateSettings(
              state: state,
              automatic: state.updates?.automatic ?? false,
              onAutomatic: (on) => _try(() => state.setAutomaticUpdates(on)),
            ),
          ),
        ],
      ),
      _Group(
        title: 'Storage',
        children: [
          FolderSetting(
            state: state,
            folder: _saved.folder,
            onChoose: _chooseFolder,
          ),
        ],
      ),
      _Group(children: [About(state: state)]),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      onPopInvokedWithResult: (_, _) => unawaited(_saveName()),
      child: Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: Column(
          children: [
            // Above the groups, where it is always in sight.
            if (_error case final error?)
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Text(error, style: TextStyle(color: colors.error)),
                ),
              ),
            Expanded(
              flex: 3,
              child: Scrollbar(
                child: SingleChildScrollView(
                  primary: true,
                  padding: const EdgeInsets.all(16),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 640),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 16,
                        children: _groups(),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({required this.children, this.title});

  final String? title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Card(
    margin: EdgeInsets.zero,
    // Taps on the rows inside are drawn on the card.
    clipBehavior: Clip.antiAlias,
    // Otherwise, a screen reader takes the title and the rows for one thing.
    semanticContainer: false,
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 8,
        children: [
          if (title case final title?)
            Text(title, style: Theme.of(context).textTheme.titleMedium),
          ...children,
        ],
      ),
    ),
  );
}
