import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'lan.dart';
import 'settings_rows.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';
import 'updates.dart';

Future<void> openSettings(BuildContext context, AppState state) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => SettingsPage(state: state)));

/// The settings on one page. Each change is saved at once. Nothing here depends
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
  final _scroll = ScrollController();
  late final AppLifecycleListener _visible;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) unawaited(_saveName());
    });
    // Android can end a hidden app at any time, also with the cursor still in
    // the name.
    _visible = AppLifecycleListener(onHide: () => unawaited(_saveName()));
  }

  @override
  void dispose() {
    _visible.dispose();
    _name.dispose();
    _nameFocus.dispose();
    _scroll.dispose();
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
    TransferView? transferView,
  }) => _try(() async {
    final settings = AppSettings(
      name: name ?? _saved.name,
      folder: folder ?? _saved.folder,
      reduceAnimations: reduceAnimations ?? _saved.reduceAnimations,
      lanAccess: lanAccess ?? _saved.lanAccess,
      appearance: appearance ?? _saved.appearance,
      transferView: transferView ?? _saved.transferView,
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
        title: 'Device',
        children: [
          NameSetting(controller: _name, focus: _nameFocus, onDone: _saveName),
          FolderSetting(
            state: state,
            folder: _saved.folder,
            onChoose: _chooseFolder,
          ),
        ],
      ),
      _Group(
        title: 'Look',
        children: [
          ChoiceSetting(
            title: 'Theme',
            choices: const {
              Appearance.system: 'System',
              Appearance.light: 'Light',
              Appearance.dark: 'Dark',
            },
            chosen: _saved.appearance,
            onChanged: (choice) => _save(appearance: choice),
          ),
          ChoiceSetting(
            title: 'Show transfers as',
            choices: const {
              TransferView.cards: 'Cards',
              TransferView.table: 'Table',
            },
            chosen: _saved.transferView,
            onChanged: (choice) => _save(transferView: choice),
          ),
          AnimationSetting(
            reduce: _saved.reduceAnimations,
            onReduce: (on) => _save(reduceAnimations: on),
          ),
        ],
      ),
      _Group(
        title: 'Network',
        children: [
          LanSettings(
            state: state,
            enabled: _saved.lanAccess,
            onEnabled: (on) => _save(lanAccess: on),
          ),
          DiagnosticsRow(state: state),
        ],
      ),
      _Group(
        title: 'Updates and About',
        children: [
          About(state: state),
          UpdateSettings(
            state: state,
            onAutomatic: (on) => _try(() => state.setAutomaticUpdates(on)),
          ),
        ],
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      onPopInvokedWithResult: (_, _) => unawaited(_saveName()),
      child: Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: SafeArea(
          top: false,
          child: Column(
            children: [
              // Above the groups, where it is always in sight.
              if (_error case final error?)
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(Gap.medium),
                    child: Text(error, style: TextStyle(color: colors.error)),
                  ),
                ),
              Expanded(
                flex: 3,
                child: Scrollbar(
                  controller: _scroll,
                  child: SingleChildScrollView(
                    controller: _scroll,
                    padding: const EdgeInsets.fromLTRB(
                      Gap.medium,
                      0,
                      Gap.medium,
                      Gap.large,
                    ),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxWidth: Sizes.settings,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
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
      ),
    );
  }
}

/// A few rows on a card, with what they are about above it.
class _Group extends StatelessWidget {
  const _Group({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            Gap.tiny,
            Gap.medium,
            Gap.tiny,
            Gap.tiny,
          ),
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
        Card(
          margin: EdgeInsets.zero,
          // Taps on the rows inside are drawn on the card.
          clipBehavior: Clip.antiAlias,
          // Otherwise, a screen reader takes the rows for one thing.
          semanticContainer: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.medium,
              vertical: Gap.tiny,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}
