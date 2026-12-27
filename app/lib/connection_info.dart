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
String presence(BuildContext context, AppState state, Device device) {
  if (device.removedUs) return 'Removed you. Pair again to send files.';
  final link = state.linkOf(device);
  if (link != null) return 'Connected · direct, ${link.address}';
  if (!state.reachable.contains(device.id)) {
    final seen = state.lastSeen[device.id];
    return seen == null
        ? 'Not seen nearby'
        : 'Last seen ${_when(context, seen, state.now())}';
  }
  final medium = _mediumName(
    state.reachableBy[device.id]?.medium ?? Medium.unknown,
  );
  return medium == null ? 'Nearby' : 'Nearby · $medium';
}

/// The time if it was today, and the date otherwise. Unlike "5 minutes ago",
/// this stays right while it is on the screen.
String _when(BuildContext context, DateTime time, DateTime now) {
  final words = MaterialLocalizations.of(context);
  if (!DateUtils.isSameDay(time, now)) {
    return 'on ${words.formatMediumDate(time)}';
  }
  final clock = words.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return 'at $clock';
}

String _ms(double ms) => '${ms.toStringAsFixed(ms < 10 ? 1 : 0)} ms';

/// How a transfer runs and what holds it up, for Diagnostics. Only this
/// device's side is known, so it says so.
String measurementsOf(Link link, {required bool incoming}) {
  final speed = link.bytesPerSecond.toInt();
  final limit = switch (link.limit) {
    _ when speed == 0 => 'Not measured yet',
    Limit.thisDevice =>
      'Limited by this device: its storage or processor is too slow',
    Limit.otherDevice =>
      'Limited by the other device: it does not take in files faster',
    Limit.network => 'Limited by the network',
    Limit.networkOrOther =>
      'Limited by the network or the other device. The other device can tell '
          'which',
    Limit.unclear => 'No clear limit',
  };
  // Packets wait somewhere, although few are lost.
  final sleepy =
      link.medium != Medium.cable &&
      link.roundTripMs > 100 &&
      link.roundTripMs > 10 * link.shortestRoundTripMs &&
      link.lostPercent < 1;
  return [
    '${_mediumName(link.medium) ?? 'Unknown connection'} on this device',
    if (speed > 0) '${formatBytes(speed)}/s on the network',
    'Delay ${_ms(link.roundTripMs)}, at best ${_ms(link.shortestRoundTripMs)}',
    // A receiver cannot know how much of what was sent to it got lost.
    if (!incoming) '${link.lostPercent.toStringAsFixed(1)}% lost',
    limit,
    if (sleepy)
      'The delay is far longer than it could be. The Wi-Fi of a phone may be '
          'sleeping between packets, or the network is overloaded. Try with '
          'the screen of the phone on.',
  ].join('\n');
}

/// For example "via Wi-Fi · 4 ms · 0.1% lost". Null without a connection.
String? connectionOf(Transfer transfer) {
  final link = transfer.link;
  if (link == null) return null;
  return [
    'via ${_mediumName(link.medium) ?? 'local network'}',
    _ms(link.roundTripMs),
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
                'Nearby, with a green dot',
                'The device is on the same network and has Sharelink open. '
                    'You can send to it now.',
              ),
              _Explained(
                'Last seen or not seen, with a grey dot',
                'The device is off, on another network, or Sharelink is closed '
                    'there. Some networks also hide devices from each other. '
                    'If you send something, it waits for the device for a few '
                    'minutes.',
              ),
              _Explained(
                'Removed you',
                'Someone removed this device on the other one, so neither can '
                    'send to the other. Pair them again, or remove the entry '
                    'here too.',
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
