import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'src/rust/api/engine.dart';

String? _mediumName(Medium medium) => switch (medium) {
  Medium.wifi => 'Wi-Fi',
  Medium.cable => 'cable',
  Medium.unknown => null,
};

/// Whether a device can be reached, and how. "Connected" only while files are
/// transferred, since the app keeps no connections open otherwise.
///
/// Sending may still work if a device is not seen: some networks block
/// discovery, and a transfer waits until the device appears.
String presence(AppState state, Device device) {
  final link = state.linkOf(device);
  if (link != null) return 'Connected · direct, ${link.address}';
  if (!state.reachable.contains(device.id)) return 'Not seen nearby';
  final medium = _mediumName(
    state.reachableBy[device.id]?.medium ?? Medium.unknown,
  );
  return medium == null ? 'Nearby' : 'Nearby · $medium';
}

/// For example "via Wi-Fi · 4 ms · 0.1% lost". Null without a connection.
String? connectionOf(Transfer transfer) {
  final link = transfer.link;
  if (link == null) return null;
  return [
    'via ${_mediumName(link.medium) ?? 'local network'}',
    '${link.roundTripMs.toStringAsFixed(link.roundTripMs < 10 ? 1 : 0)} ms',
    // A receiver cannot know how much of what was sent to it got lost.
    if (!transfer.incoming) '${link.lostPercent.toStringAsFixed(1)}% lost',
  ].join(' · ');
}

/// Explains the words that describe a connection.
Future<void> showConnectionInfo(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(24, 0, 24, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 16,
            children: [
              _Explained(
                'Nearby',
                'The device is on the same network and has Sharelink open. '
                    'You can send to it now.',
              ),
              _Explained(
                'Not seen nearby',
                'The device is off, on another network, or Sharelink is closed '
                    'there. Some networks also hide devices from each other. '
                    'If you send something, it waits for the device for a few '
                    'minutes.',
              ),
              _Explained(
                'Connected · direct',
                'Files go straight to the address shown, through your own '
                    'network and not over the internet. They are always '
                    'encrypted.',
              ),
              _Explained(
                'Wi-Fi or cable',
                'What this device uses. The other device may use something '
                    'else. If it is not certain, nothing or "local network" is '
                    'shown.',
              ),
              _Explained(
                'Milliseconds and % lost',
                'How long a message takes there and back, and how much of what '
                    'this device sent had to be sent again. High numbers mean '
                    'a weak or busy network. Lost parts never damage a file.',
              ),
            ],
          ),
        ),
      ),
    );

class _Explained extends StatelessWidget {
  const _Explained(this.word, this.meaning);

  final String word;
  final String meaning;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(word, style: Theme.of(context).textTheme.titleMedium),
      Text(meaning),
    ],
  );
}
