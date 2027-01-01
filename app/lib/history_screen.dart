import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'file_kind.dart';
import 'home_screen.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

/// Transfers that have ended, newest first and grouped by day.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({
    required this.state,
    this.device,
    this.isTab = false,
    super.key,
  });

  final AppState state;

  /// Part of the main screen, and not a screen with a header of its own.
  final bool isTab;

  /// Shows only transfers with this device, until the user chooses otherwise.
  final Device? device;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  /// Null until loaded.
  List<HistoryItem>? _items;
  String _error = '';

  final _search = TextEditingController();
  bool? _incoming;
  late Device? _device = widget.device;
  FileKind? _kind;

  /// What the list shows: a [DateTime] for each day, then its [HistoryItem]s.
  /// Made only when something changes, since there can be thousands.
  List<Object> _rows = const [];

  @override
  void initState() {
    super.initState();
    _ended = _countEnded();
    widget.state.addListener(_follow);
    _load();
  }

  /// How many transfers have ended since the app started.
  late int _ended;
  int _countEnded() => widget.state.transfers.where((t) => !t.active).length;

  /// The next one to end belongs in the list too.
  void _follow() {
    final ended = _countEnded();
    if (ended == _ended) return;
    _ended = ended;
    _load();
  }

  @override
  void dispose() {
    widget.state.removeListener(_follow);
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final items = await widget.state.engine.history();
      if (!mounted) return;
      setState(() {
        _items = items;
        _filter();
      });
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  void _filter() {
    final query = _search.text.trim().toLowerCase();
    bool contains(String text) => text.toLowerCase().contains(query);
    final rows = <Object>[];
    DateTime? day;
    for (final item in _items ?? const <HistoryItem>[]) {
      final matches =
          (_incoming == null || item.incoming == _incoming) &&
          (_device == null || _isWith(item, _device!)) &&
          (_kind == null || FileKind.of(item.label) == _kind) &&
          (query.isEmpty || contains(item.label) || contains(item.peer));
      if (!matches) continue;
      final itemDay = DateUtils.dateOnly(_timeOf(item));
      if (itemDay != day) rows.add(day = itemDay);
      rows.add(item);
    }
    _rows = rows;
  }

  void _change(VoidCallback change) => setState(() {
    change();
    _filter();
  });

  bool get _filtered =>
      _incoming != null ||
      _device != null ||
      _kind != null ||
      _search.text.trim().isNotEmpty;

  void _showAll() => _change(() {
    _search.clear();
    _incoming = null;
    _device = null;
    _kind = null;
  });

  /// Everyone in the history, by the name they have now if they are paired.
  List<Device> _devices(List<HistoryItem> items) {
    final paired = {for (final d in widget.state.devices) d.id: d.name};
    final found = <String, Device>{};
    for (final item in items) {
      if (item.peerId.isEmpty) continue;
      found.putIfAbsent(
        item.peerId,
        () => Device(id: item.peerId, name: paired[item.peerId] ?? item.peer),
      );
    }
    // Old entries have only a name.
    final names = {for (final device in found.values) device.name};
    return [
      ...found.values,
      for (final item in items)
        if (item.peerId.isEmpty && names.add(item.peer))
          Device(id: '', name: item.peer),
    ];
  }

  Future<void> _clear() async {
    final sure = await confirm(
      context,
      title: 'Clear the history?',
      text:
          'This removes all entries, also those not shown now. The files '
          'themselves are not deleted.',
      action: 'Clear',
    );
    if (!sure || !mounted) return;
    await attempt(context, () async {
      await widget.state.engine.clearHistory();
      await _load();
    });
  }

  Widget _filters(List<HistoryItem> items) {
    Widget direction(String label, bool incoming) => FilterChip(
      label: Text(label),
      selected: _incoming == incoming,
      onSelected: (on) => _change(() => _incoming = on ? incoming : null),
    );
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: Gap.large),
      child: Row(
        spacing: Gap.small,
        children: [
          direction('Received', true),
          direction('Sent', false),
          _MenuChip<Device>(
            label: 'Device',
            all: 'All devices',
            chosen: _device,
            choices: _devices(items),
            name: (device) => device.name,
            onChosen: (device) => _change(() => _device = device),
          ),
          _MenuChip<FileKind>(
            label: 'Type',
            all: 'All types',
            chosen: _kind,
            choices: FileKind.values,
            name: (kind) => kind.label,
            onChosen: (kind) => _change(() => _kind = kind),
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final items = _items;
    if (_error.isNotEmpty) {
      return Text('The history cannot be shown: $_error');
    }
    if (items == null) return const CircularProgressIndicator();
    if (items.isEmpty) {
      return const SingleChildScrollView(child: EmptyHint.transfers());
    }
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: Sizes.history),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: Gap.large,
              vertical: Gap.small,
            ),
            child: TextField(
              controller: _search,
              onChanged: (_) => _change(() {}),
              decoration: const InputDecoration(
                hintText: 'Search files and devices',
                prefixIcon: Icon(Icons.search),
                border: fieldBorder,
                isDense: true,
              ),
            ),
          ),
          _filters(items),
          Expanded(
            child: _rows.isEmpty
                ? const Center(child: Text('Nothing found'))
                // Builds only what is on the screen.
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: Gap.huge),
                    itemCount: _rows.length,
                    itemBuilder: (_, i) => switch (_rows[i]) {
                      final HistoryItem item => _HistoryRow(
                        state: widget.state,
                        item: item,
                      ),
                      final row => _Day(row as DateTime, widget.state.now()),
                    },
                  ),
          ),
          if (_filtered)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: Gap.small),
              child: OutlinedButton(
                onPressed: _showAll,
                child: const Text('Show all transfers'),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canClear = _items?.isNotEmpty ?? false;
    if (widget.isTab) {
      return Column(
        children: [
          if (canClear)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  Gap.large,
                  Gap.small,
                  Gap.large,
                  0,
                ),
                child: OutlinedButton(
                  onPressed: _clear,
                  child: const Text('Clear history'),
                ),
              ),
            ),
          Expanded(child: Center(child: _body(context))),
        ],
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: const Text('History'),
        actions: [
          if (canClear)
            IconButton(
              tooltip: 'Clear history',
              icon: const Icon(Icons.delete_outline),
              onPressed: _clear,
            ),
          const SizedBox(width: Gap.small),
        ],
      ),
      body: SafeArea(child: Center(child: _body(context))),
    );
  }
}

DateTime _timeOf(HistoryItem item) =>
    DateTime.fromMillisecondsSinceEpoch(item.time.toInt() * 1000);

/// Old entries have only a name.
bool _isWith(HistoryItem item, Device device) =>
    item.peerId.isEmpty ? item.peer == device.name : item.peerId == device.id;

/// A filter that is chosen from a menu.
class _MenuChip<T extends Object> extends StatelessWidget {
  const _MenuChip({
    required this.label,
    required this.all,
    required this.chosen,
    required this.choices,
    required this.name,
    required this.onChosen,
  });

  final String label;
  final String all;
  final T? chosen;
  final List<T> choices;
  final String Function(T) name;
  final ValueChanged<T?> onChosen;

  /// Names can be long.
  Widget _short(String text) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: Sizes.chip),
    child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
  );

  @override
  Widget build(BuildContext context) {
    final chosen = this.chosen;
    return MenuAnchor(
      menuChildren: [
        MenuItemButton(onPressed: () => onChosen(null), child: Text(all)),
        for (final choice in choices)
          MenuItemButton(
            onPressed: () => onChosen(choice),
            child: _short(name(choice)),
          ),
      ],
      builder: (context, menu, _) => FilterChip(
        label: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _short(chosen == null ? label : name(chosen)),
            const Icon(Icons.arrow_drop_down, size: Sizes.smallIcon),
          ],
        ),
        selected: chosen != null,
        onSelected: (_) => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}

class _Day extends StatelessWidget {
  const _Day(this.day, this.now);

  final DateTime day;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final today = DateUtils.dateOnly(now);
    final text = day == today
        ? 'Today'
        : day == DateUtils.addDaysToDate(today, -1)
        ? 'Yesterday'
        : MaterialLocalizations.of(context).formatFullDate(day);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        Gap.large,
        Gap.large,
        Gap.large,
        Gap.tiny,
      ),
      child: Text(
        text,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.state, required this.item});

  final AppState state;
  final HistoryItem item;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final failed = item.error.isNotEmpty;
    final clock = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(_timeOf(item)),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final details = [
      '${item.incoming ? 'From' : 'To'} ${item.peer}',
      failed ? 'Stopped: ${item.error}' : formatBytes(item.total.toInt()),
      clock,
    ];
    return ListTile(
      dense: true,
      leading: failed
          ? Icon(Icons.error_outline, color: colors.error)
          : Icon(FileKind.of(item.label).icon, color: colors.onSurfaceVariant),
      title: Text(item.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        details.join(' · '),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: item.path.isEmpty
          ? null
          : ShowInFolder(state: state, path: item.path),
    );
  }
}
