import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'about.dart';
import 'app_state.dart';
import 'connection_info.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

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

  /// Whether this device hears the other one, and if not, what is known about
  /// the reason. The other direction can only be seen on the other device.
  String _hearing(Diagnostics found, Device device) {
    if (device.removedUs) return 'It no longer looks for this device.';
    if (widget.state.reachable.contains(device.id)) {
      return 'This device hears it. If this device is not shown as nearby '
          'there, the other side is the one that does not hear.';
    }
    const deaf = 'This device does not hear it';
    if (found.problem.isNotEmpty || found.interfaces.isEmpty) {
      return '$deaf, since searching does not work here. See above.';
    }
    if (found.records > 0) {
      return '$deaf, but hears others. Check that Sharelink is open there, on '
          'the same network.';
    }
    return '$deaf, nor any other. If Sharelink is open there, look at the '
        'firewall of this device and at the Wi-Fi.';
  }

  /// What the screen shows, also what is scrolled away, without the names of
  /// files and the explanations.
  Future<void> _copy(Diagnostics found) async {
    final messenger = ScaffoldMessenger.of(context);
    final lines = ['Sharelink ${versionInfo(widget.state)}'];
    for (final widget in _details(found)) {
      if (widget is _Title) lines.add('\n${widget.text}');
      if (widget is _Line) {
        final value = widget.value.replaceAll('\n', '\n  ');
        lines.add('- ${widget.copied ?? widget.name}: $value');
      }
    }
    await Clipboard.setData(ClipboardData(text: lines.join('\n')));
    messenger.showSnackBar(const SnackBar(content: Text('Diagnostics copied')));
  }

  List<Widget> _details(Diagnostics found) {
    final state = widget.state;
    final measured = [
      for (final transfer in state.transfers)
        if (transfer.lastLink case final link?) (transfer, link),
    ];
    return [
      if (measured.isNotEmpty) const _Title('Transfers'),
      for (final (index, (transfer, link)) in measured.indexed)
        _Line(
          transfer.label,
          copied:
              'Transfer ${index + 1}, '
              '${transfer.incoming ? 'receiving' : 'sending'}',
          [
            if (transfer.link == null) 'Before it stopped:',
            measurementsOf(link, incoming: transfer.incoming),
          ].join('\n'),
        ),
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
      if (state.devices.isNotEmpty) ...[
        const _Title('Who hears whom'),
        const Text(
          'Each device can only tell what it hears itself. Open this view on '
          'both, with Sharelink on the screen of the phone. The side that says '
          '"does not hear" is the one to look at.',
        ),
        const SizedBox(height: Gap.tiny),
      ],
      for (final device in state.devices)
        _Line(
          device.name,
          '${presenceDetails(context, state, device)}\n'
          '${_hearing(found, device)}',
          bad: !device.removedUs && !state.reachable.contains(device.id),
        ),
      const Padding(
        padding: EdgeInsets.only(top: Gap.large),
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
      appBar: AppBar(
        title: const Text('Diagnostics'),
        actions: [
          IconButton(
            tooltip: 'Copy as text',
            icon: const Icon(Icons.copy),
            onPressed: found == null ? null : () => _copy(found),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Sizes.text),
            child: ListenableBuilder(
              listenable: widget.state,
              builder: (context, _) => ListView(
                padding: const EdgeInsets.all(Gap.large),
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
    padding: const EdgeInsets.only(top: Gap.large, bottom: Gap.tiny),
    child: Text(text, style: Theme.of(context).textTheme.titleMedium),
  );
}

class _Line extends StatelessWidget {
  const _Line(this.name, this.value, {this.bad = false, this.copied});

  final String name;

  /// Instead of [name], when it is copied as text.
  final String? copied;
  final String value;
  final bool bad;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: Gap.tiny),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: Gap.large,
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
