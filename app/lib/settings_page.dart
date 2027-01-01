import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'lan.dart';
import 'settings_rows.dart';
import 'src/rust/api/engine.dart';
import 'tabs.dart';
import 'theme.dart';
import 'updates.dart';

Future<void> openSettings(BuildContext context, AppState state) => Navigator.of(
  context,
).push(MaterialPageRoute<void>(builder: (_) => SettingsPage(state: state)));

/// The settings on a few tabs. Each change is saved at once. Nothing here depends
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

  /// The name of each tab, and the groups on it.
  Map<String, List<Widget>> _tabs() {
    final state = widget.state;
    final general = [
      _Group(
        title: 'Device',
        children: [
          NameSetting(controller: _name, focus: _nameFocus, onDone: _saveName),
        ],
      ),
      _Group(
        title: 'Receiving',
        children: [
          FolderSetting(
            state: state,
            folder: _saved.folder,
            onChoose: _chooseFolder,
          ),
        ],
      ),
    ];
    // The tab is the title of a single group.
    final transfers = _Group(
      children: [
        ChoiceSetting(
          title: 'Show transfers as',
          choices: const {
            TransferView.cards: 'Cards',
            TransferView.table: 'Table',
          },
          chosen: _saved.transferView,
          onChanged: (choice) => _save(transferView: choice),
        ),
      ],
    );
    final network = _Group(
      children: [
        LanSettings(
          state: state,
          enabled: _saved.lanAccess,
          onEnabled: (on) => _save(lanAccess: on),
        ),
        DiagnosticsRow(state: state),
      ],
    );
    final appearance = _Group(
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
        AnimationSetting(
          reduce: _saved.reduceAnimations,
          onReduce: (on) => _save(reduceAnimations: on),
        ),
      ],
    );
    final about = [
      _Group(
        title: 'Updates',
        children: [
          UpdateSettings(
            state: state,
            onAutomatic: (on) => _try(() => state.setAutomaticUpdates(on)),
          ),
        ],
      ),
      _Group(
        title: 'About',
        children: [About(state: state)],
      ),
    ];
    return {
      'General': general,
      'Transfers': [transfers],
      'Network': [network],
      'Appearance': [appearance],
      _updates: about,
    };
  }

  static const _updates = 'Updates and About';

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final tabs = _tabs();
    return PopScope(
      onPopInvokedWithResult: (_, _) => unawaited(_saveName()),
      child: Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: SafeArea(
          top: false,
          child: Tabs(
            count: tabs.length,
            child: Column(
              children: [
                ListenableBuilder(
                  listenable: widget.state,
                  builder: (context, _) => TabRow(
                    tabs: [
                      for (final name in tabs.keys)
                        (
                          name,
                          // Leads on from the one on the settings button.
                          name == _updates && widget.state.newVersion.isNotEmpty
                              ? Semantics(
                                  label: 'New version available',
                                  child: const Badge(),
                                )
                              : null,
                        ),
                    ],
                  ),
                ),
                // Above the groups, where it is always in sight.
                if (_error case final error?)
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.all(Gap.large),
                      child: Text(error, style: TextStyle(color: colors.error)),
                    ),
                  ),
                Expanded(
                  flex: 3,
                  child: TabBarView(
                    children: [
                      for (final groups in tabs.values) _Page(groups: groups),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// What is on one tab. It scrolls by itself.
class _Page extends StatefulWidget {
  const _Page({required this.groups});

  final List<Widget> groups;

  @override
  State<_Page> createState() => _PageState();
}

class _PageState extends State<_Page> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
    controller: _scroll,
    child: SingleChildScrollView(
      controller: _scroll,
      padding: const EdgeInsets.all(Gap.large),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: Sizes.settings),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: Gap.large,
            children: widget.groups,
          ),
        ),
      ),
    ),
  );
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
      padding: const EdgeInsets.all(Gap.large),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.small,
        children: [
          if (title case final title?)
            Text(title, style: Theme.of(context).textTheme.titleMedium),
          ...children,
        ],
      ),
    ),
  );
}
