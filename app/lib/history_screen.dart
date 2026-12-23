import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'home_screen.dart';
import 'src/rust/api/engine.dart';

/// Transfers that have ended, newest first.
class HistoryScreen extends StatefulWidget {
  const HistoryScreen({required this.engine, super.key});

  final AppEngine engine;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  /// Null until loaded.
  List<HistoryItem>? _items;
  String _error = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final items = await widget.engine.history();
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _clear() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Clear the history?'),
        content: const Text('The files themselves are not deleted.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    await attempt(context, () async {
      await widget.engine.clearHistory();
      await _load();
    });
  }

  Widget _body() {
    final items = _items;
    if (_error.isNotEmpty) {
      return Text('The history cannot be shown: $_error');
    }
    if (items == null) return const CircularProgressIndicator();
    if (items.isEmpty) return const Text('No transfers yet');
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 720),
      child: ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: items.length,
        itemBuilder: (_, i) => _HistoryTile(item: items[i]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('History'),
        actions: [
          if (_items?.isNotEmpty ?? false)
            IconButton(
              tooltip: 'Clear history',
              icon: const Icon(Icons.delete_outline),
              onPressed: _clear,
            ),
        ],
      ),
      body: Center(child: _body()),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item});

  final HistoryItem item;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final words = MaterialLocalizations.of(context);
    final time = DateTime.fromMillisecondsSinceEpoch(item.time.toInt() * 1000);
    final clock = words.formatTimeOfDay(
      TimeOfDay.fromDateTime(time),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    final size = formatBytes(item.total.toInt());
    final result = item.error.isEmpty
        ? '$size ${item.incoming ? 'received' : 'sent'}'
        : 'Stopped: ${item.error}';
    return Card(
      child: ListTile(
        leading: item.error.isEmpty
            ? Icon(item.incoming ? Icons.download : Icons.upload)
            : Icon(Icons.error_outline, color: colors.error),
        title: Text(item.label, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          '${item.incoming ? 'From' : 'To'} ${item.peer}\n'
          '$result\n'
          '${words.formatMediumDate(time)}, $clock',
        ),
      ),
    );
  }
}
