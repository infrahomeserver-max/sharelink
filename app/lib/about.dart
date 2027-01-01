import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'theme.dart';

/// What to put in a bug report. Contains nothing about the user.
String versionInfo(AppState state) =>
    '${state.version}\n'
    '${Platform.operatingSystem}: ${Platform.operatingSystemVersion}';

/// Which version and build this is.
class About extends StatefulWidget {
  const About({required this.state, super.key});

  final AppState state;

  @override
  State<About> createState() => _AboutState();
}

class _AboutState extends State<About> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: versionInfo(widget.state)));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    spacing: Gap.small,
    children: [
      const Mark.large(),
      SelectableText(widget.state.version),
      OutlinedButton.icon(
        icon: Icon(_copied ? Icons.check : Icons.copy, size: Sizes.smallIcon),
        label: Text(_copied ? 'Copied' : 'Copy version info'),
        onPressed: _copy,
      ),
    ],
  );
}
