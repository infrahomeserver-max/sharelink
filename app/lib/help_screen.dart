import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'diagnostics_screen.dart';
import 'theme.dart';

/// Opens [HelpScreen].
class HelpButton extends StatelessWidget {
  const HelpButton({required this.state, super.key});

  final AppState state;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    icon: const Icon(Icons.help_outline, size: Sizes.smallIcon),
    label: const Text("Can't see your device?"),
    onPressed: () => unawaited(
      Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => HelpScreen(state: state))),
    ),
  );
}

/// What to check when devices do not find each other, most likely first.
class HelpScreen extends StatelessWidget {
  const HelpScreen({required this.state, super.key});

  final AppState state;

  static const _steps = [
    (
      Icons.open_in_browser,
      'Is Sharelink open on both?',
      'A phone is seen only while Sharelink is on its screen. To pair, open '
          '"Pair a device" on both.',
    ),
    (
      Icons.wifi,
      'Are both on the same network?',
      'Both need the same Wi-Fi or router. A phone on mobile data is not on '
          'it. A VPN on either device can also get in the way, so turn it off '
          'to try.',
    ),
    (
      Icons.shield_outlined,
      'Does a firewall block it?',
      'Windows: allow Sharelink on private networks, under "Allow an app '
          'through firewall".\n'
          'macOS: allow it under Privacy & Security, Local Network.\n'
          'Linux: allow UDP from your own network. Devices find each other '
          'through UDP port 5353.',
    ),
    (
      Icons.block,
      'Does the Wi-Fi keep devices apart?',
      'Guest, hotel and company Wi-Fi often do, and some routers have a '
          'setting for it, called client or AP isolation. Then no app can '
          'connect the devices there. Use another Wi-Fi, or turn that setting '
          'off if the router is yours.',
    ),
    (
      Icons.qr_code,
      'Pair with the code or link',
      'This works without finding the device, if the network lets them '
          'connect. An Android phone can scan the QR code. Computers use the '
          'link.',
    ),
    (
      Icons.pin_outlined,
      'Connect by address',
      'If paired devices still do not find each other, turn on "Connect by '
          'address" in Settings on both and restart Sharelink. A computer in '
          'the hotspot of a paired phone then finds that phone by itself. '
          'Otherwise, choose "Details" in the menu next to the other device, '
          'and type in the address that its Settings show.',
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text("Can't see your device?")),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Sizes.text),
            child: ListView(
              padding: const EdgeInsets.all(Gap.large),
              children: [
                for (final (icon, title, text) in _steps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: Gap.medium),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: Gap.medium,
                      children: [
                        Icon(icon, color: theme.colorScheme.onSurfaceVariant),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            spacing: Gap.tiny,
                            children: [
                              Text(title, style: theme.textTheme.titleMedium),
                              Text(text),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                OutlinedButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DiagnosticsScreen(state: state),
                    ),
                  ),
                  child: const Text('Show diagnostics'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
