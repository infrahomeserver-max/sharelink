import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'connection_info.dart';
import 'src/rust/api/engine.dart';

/// Shows how this device looks for others, to find out why one is not seen.
/// Contains no keys, codes or paths. Nothing here is sent or logged.
class DiagnosticsScreen extends StatefulWidget {
  const DiagnosticsScreen({required this.state, super.key});

  final AppState state;

  @override
  State<DiagnosticsScreen> createState() => _DiagnosticsScreenState();
}

class _DiagnosticsScreenState extends State<DiagnosticsScreen> {
  static const _every = Duration(seconds: 2);

  late final Timer _timer;
  Diagnostics? _found;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    unawaited(_ask());
    _timer = Timer.periodic(_every, (_) => unawaited(_ask()));
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  Future<void> _ask() async {
    if (_asking) return;
    _asking = true;
    try {
      final found = await widget.state.engine.diagnostics();
      if (mounted) setState(() => _found = found);
    } finally {
      _asking = false;
    }
  }

  String _time(int? seconds) {
    if (seconds == null) return 'Not yet';
    final time = DateTime.fromMillisecondsSinceEpoch(seconds * 1000);
    String two(int number) => '$number'.padLeft(2, '0');
    final clock = '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
    if (DateUtils.isSameDay(time, widget.state.now())) return clock;
    final date = MaterialLocalizations.of(context).formatMediumDate(time);
    return '$date, $clock';
  }

  List<Widget> _details(Diagnostics found) {
    final state = widget.state;
    return [
      if (found.problem.isNotEmpty)
        _Line('Searching does not work', found.problem, bad: true),
      const _Title('Network interfaces'),
      if (found.interfaces.isEmpty)
        const _Line('None', 'This device is on no network.', bad: true),
      for (final interface in found.interfaces)
        _Line(
          interface.name,
          [
            ...interface.addresses,
            if (interface.problem.isNotEmpty)
              'Cannot listen here: ${interface.problem}',
          ].join('\n'),
          bad: interface.problem.isNotEmpty,
        ),
      const _Title('This device'),
      _Line('Last announced itself', _time(found.lastAnnouncement?.toInt())),
      const _Title('Other devices'),
      _Line('Known now, also strangers', '${found.records}'),
      _Line('Last new or changed one', _time(found.lastRecord?.toInt())),
      for (final device in state.devices)
        _Line(device.name, presence(context, state, device)),
      const Padding(
        padding: EdgeInsets.only(top: 16),
        child: Text(
          'Devices announce themselves about every 45 seconds, and are '
          'forgotten 2 minutes after they were last heard. If nothing is heard '
          'although Sharelink is open on another device, a firewall or the '
          'Wi-Fi may be blocking it.',
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final found = _found;
    return Scaffold(
      appBar: AppBar(title: const Text('Diagnostics')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: ListenableBuilder(
              listenable: widget.state,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.all(16),
                children: found == null ? const [] : _details(found),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 16, bottom: 4),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _Line extends StatelessWidget {
  const _Line(this.name, this.value, {this.bad = false});

  final String name;
  final String value;
  final bool bad;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 16,
        children: [
          Expanded(child: Text(name)),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: bad ? colors.error : colors.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
