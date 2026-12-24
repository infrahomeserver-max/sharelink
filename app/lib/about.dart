import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';

/// What to put in a bug report. Contains nothing about the user.
String versionInfo(AppState state) =>
    '${state.version}\n'
    '${Platform.operatingSystem}: ${Platform.operatingSystemVersion}';

/// Which version this is, its license, and where it comes from.
class About extends StatefulWidget {
  const About({required this.state, super.key});

  final AppState state;

  @override
  State<About> createState() => _AboutState();
}

class _AboutState extends State<About> {
  bool _copied = false;
  String? _error;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: versionInfo(widget.state)));
    if (mounted) setState(() => _copied = true);
  }

  Future<void> _source() async {
    try {
      await widget.state.showSource();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        Text('About', style: theme.textTheme.titleMedium),
        SelectableText(widget.state.version),
        const Text('Free software, under the Apache License 2.0'),
        Wrap(
          spacing: 8,
          children: [
            TextButton.icon(
              icon: Icon(_copied ? Icons.check : Icons.copy, size: 18),
              label: Text(_copied ? 'Copied' : 'Copy version info'),
              onPressed: _copy,
            ),
            TextButton.icon(
              icon: const Icon(Icons.open_in_new, size: 18),
              label: const Text('Source code'),
              onPressed: _source,
            ),
          ],
        ),
        if (_error != null)
          Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
      ],
    );
  }
}
