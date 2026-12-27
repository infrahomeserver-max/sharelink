import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'src/rust/api/engine.dart';

/// The option to connect by address, and what to type in on other devices.
class LanSettings extends StatefulWidget {
  const LanSettings({
    required this.state,
    required this.enabled,
    required this.onEnabled,
    this.savesAtOnce = false,
    super.key,
  });

  final AppState state;

  /// The switch, which counts only once it is saved.
  final bool enabled;
  final bool savesAtOnce;
  final ValueChanged<bool> onEnabled;

  @override
  State<LanSettings> createState() => _LanSettingsState();
}

class _LanSettingsState extends State<LanSettings> {
  late final Future<LanInfo> _lan = widget.state.engine.lan();

  String get _restart {
    final save = widget.savesAtOnce ? '' : 'choose Save, ';
    final close = defaultTargetPlatform == TargetPlatform.android
        ? 'swipe Sharelink away from the recent apps'
        : 'close Sharelink';
    return 'Takes effect after a restart: $save$close, and open it again.';
  }

  Future<void> _copy(String address) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: address));
    messenger.showSnackBar(const SnackBar(content: Text('Address copied')));
  }

  List<Widget> _details(LanInfo lan) {
    final colors = Theme.of(context).colorScheme;
    if (widget.enabled != lan.active) {
      final problem = widget.enabled ? lan.problem : '';
      return [
        if (problem.isEmpty)
          Text(_restart)
        else
          Text(
            '$problem. Another program may be using it. Others cannot reach '
            'this device by address until that is solved.',
            style: TextStyle(color: colors.error),
          ),
      ];
    }
    if (!lan.active) return const [];
    return [
      const Text('Address of this device, to type in on the other one:'),
      if (lan.addresses.isEmpty) const Text('None, as it is on no network.'),
      for (final address in lan.addresses)
        Row(
          children: [
            Expanded(child: SelectableText(address)),
            IconButton(
              tooltip: 'Copy $address',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () => _copy(address),
            ),
          ],
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _lan,
      builder: (context, snapshot) {
        final lan = snapshot.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 4,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Connect by address'),
              subtitle: const Text(
                'Only for networks where paired devices do not find each '
                'other. Turn it on for both.',
              ),
              value: widget.enabled,
              onChanged: widget.onEnabled,
            ),
            if (widget.enabled && lan != null)
              Text(
                'What this opens: Sharelink always listens on UDP port '
                '${lan.port}, instead of a different one each time, so you '
                'can allow it in a firewall. Only paired devices can connect, '
                'with the same encryption and checks as always. Others are '
                'refused. Never forward this port in your router.',
              ),
            if (lan != null) ..._details(lan),
          ],
        );
      },
    );
  }
}

/// Where the user types in the address of a paired device.
class AddressField extends StatefulWidget {
  const AddressField({required this.state, required this.device, super.key});

  final AppState state;
  final Device device;

  @override
  State<AddressField> createState() => _AddressFieldState();
}

class _AddressFieldState extends State<AddressField> {
  final _address = TextEditingController();
  bool _busy = false;
  bool _failed = false;
  String _result = '';

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void dispose() {
    _address.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final saved = await widget.state.engine.savedAddress(id: widget.device.id);
    if (mounted && _address.text.isEmpty) _address.text = saved;
  }

  Future<void> _save() async {
    final (engine, id) = (widget.state.engine, widget.device.id);
    setState(() {
      _busy = true;
      _failed = false;
      _result = '';
    });
    var result = 'Address removed';
    var saved = false;
    try {
      await engine.setAddress(id: id, address: _address.text);
      final address = await engine.savedAddress(id: id);
      saved = address.isNotEmpty;
      if (mounted) _address.text = address;
      if (saved) {
        await engine.tryAddress(id: id);
        result = 'Saved. ${widget.device.name} answers there.';
      }
    } catch (e) {
      _failed = true;
      result = saved
          ? 'Saved, but $e. Check that Sharelink is open there, with '
                '"Connect by address" on.'
          : '$e';
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _result = result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        TextField(
          controller: _address,
          autocorrect: false,
          keyboardType: TextInputType.url,
          decoration: const InputDecoration(
            labelText: 'Address',
            hintText: '192.168.1.20:29417',
            helperText: 'Shown in Settings on that device',
            border: OutlineInputBorder(),
          ),
        ),
        OutlinedButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Trying' : 'Save and try'),
        ),
        if (_result.isNotEmpty)
          Text(_result, style: _failed ? TextStyle(color: colors.error) : null),
      ],
    );
  }
}
