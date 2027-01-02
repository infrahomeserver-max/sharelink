import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'pair_screen.dart';
import 'theme.dart';

/// Where others get Sharelink. The same as in the README and in the notes of
/// each release, which `test/get_test.dart` compares.
abstract final class Downloads {
  /// Always the newest version.
  static const android =
      'https://github.com/infrahomeserver-max/sharelink/releases/latest/'
      'download/sharelink-android.apk';
  static const linuxAndMac =
      'curl -fsSL https://raw.githubusercontent.com/infrahomeserver-max/'
      'sharelink/main/install.sh | sh';
  static const windows =
      'irm https://raw.githubusercontent.com/infrahomeserver-max/'
      'sharelink/main/install.ps1 | iex';
}

/// Opens [GetScreen].
class GetButton extends StatelessWidget {
  const GetButton({super.key});

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.install_mobile, size: Sizes.smallIcon),
    label: const Text('Get Sharelink on another device'),
    onPressed: () =>
        Navigator.of(context)
            .push(MaterialPageRoute<void>(builder: (_) => const GetScreen())),
  );
}

/// How to install Sharelink on a device that does not have it yet.
class GetScreen extends StatelessWidget {
  const GetScreen({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Get Sharelink')),
    body: SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          Gap.medium,
          0,
          Gap.medium,
          Gap.large,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Sizes.text),
            child: const Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                PairSection(
                  children: [
                    _Title('Android'),
                    Text('Scan this with the camera of the other phone.'),
                    SizedBox(height: Gap.medium),
                    Center(
                      child: QrView(
                        data: Downloads.android,
                        size: Sizes.qr,
                        label: 'QR code with the link to the Android app',
                      ),
                    ),
                    SizedBox(height: Gap.tiny),
                    Center(
                      child: _Copy(name: 'Copy link', text: Downloads.android),
                    ),
                  ],
                ),
                _Command(
                  title: 'Linux and macOS',
                  where: 'Paste this into a terminal.',
                  command: Downloads.linuxAndMac,
                ),
                _Command(
                  title: 'Windows',
                  where: 'Paste this into PowerShell.',
                  command: Downloads.windows,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Title extends StatelessWidget {
  const _Title(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    child: Text(
      text,
      style: Theme.of(context).textTheme.titleMedium
          ?.copyWith(fontWeight: strong),
    ),
  );
}

class _Command extends StatelessWidget {
  const _Command({
    required this.title,
    required this.where,
    required this.command,
  });

  final String title;
  final String where;
  final String command;

  @override
  Widget build(BuildContext context) => PairSection(
    children: [
      _Title(title),
      Text(where),
      const SizedBox(height: Gap.small),
      SelectableText(command, style: codeText),
      const SizedBox(height: Gap.tiny),
      Align(
        alignment: AlignmentDirectional.centerStart,
        child: _Copy(name: 'Copy command', text: command),
      ),
    ],
  );
}

/// Says "Copied" itself for a moment. A message at the bottom of the screen
/// would cover the next button.
class _Copy extends StatefulWidget {
  const _Copy({required this.name, required this.text});

  final String name;
  final String text;

  @override
  State<_Copy> createState() => _CopyState();
}

class _CopyState extends State<_Copy> {
  Timer? _copied;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.text));
    if (!mounted) return;
    _copied?.cancel();
    setState(() {
      _copied = Timer(const Duration(seconds: 3), () {
        setState(() => _copied = null);
      });
    });
  }

  @override
  void dispose() {
    _copied?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Semantics(
    // So that a screen reader says the change.
    liveRegion: _copied != null,
    child: OutlinedButton.icon(
      icon: Icon(
        _copied == null ? Icons.copy : Icons.check,
        size: Sizes.smallIcon,
      ),
      label: Text(_copied == null ? widget.name : 'Copied'),
      onPressed: _copy,
    ),
  );
}
