import 'package:material_ui/material_ui.dart';

import 'app_state.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

String? _mediumName(Medium medium) => switch (medium) {
  Medium.wifi => 'Wi-Fi',
  Medium.cable => 'cable',
  Medium.unknown => null,
};

/// Whether a device can be reached. "Connected" only while files are
/// transferred, since the app keeps no connections open otherwise.
///
/// Sending may still work if a device is not seen: some networks block
/// discovery, and a transfer waits until the device appears.
String presence(BuildContext context, AppState state, Device device) {
  if (device.removedUs) return 'Removed you. Pair again to send files.';
  if (state.linkOf(device) != null) return 'Connected';
  if (state.reachable.contains(device.id)) return 'Nearby';
  final seen = state.lastSeen[device.id];
  return seen == null
      ? 'Not seen nearby'
      : 'Last seen ${_when(context, seen, state.now())}';
}

/// The same in a word or two, for a line that must not wrap. A dot next to it
/// says whether the device is there, so a day or a time is enough.
String shortPresence(BuildContext context, AppState state, Device device) {
  if (device.removedUs) return 'Removed you';
  if (state.linkOf(device) != null) return 'Connected';
  if (state.reachable.contains(device.id)) return 'Nearby';
  final seen = state.lastSeen[device.id];
  return seen == null
      ? 'not seen yet'
      : _when(context, seen, state.now(), short: true);
}

/// The same, with how the device is reached.
String presenceDetails(BuildContext context, AppState state, Device device) {
  final link = state.linkOf(device);
  final how = link != null
      ? 'direct, ${link.address}'
      : _mediumName(state.reachableBy[device.id]?.medium ?? Medium.unknown);
  final short = presence(context, state, device);
  return how == null || device.removedUs ? short : '$short · $how';
}

/// The time if it was today, and the day otherwise.
String _when(
  BuildContext context,
  DateTime time,
  DateTime now, {
  bool short = false,
}) {
  final words = MaterialLocalizations.of(context);
  // Not 24 hours less, since not every day has as many.
  final yesterday = DateTime(now.year, now.month, now.day - 1);
  if (DateUtils.isSameDay(time, yesterday)) return 'yesterday';
  if (!DateUtils.isSameDay(time, now)) {
    return short
        ? words.formatShortMonthDay(time)
        : 'on ${words.formatMediumDate(time)}';
  }
  final clock = words.formatTimeOfDay(
    TimeOfDay.fromDateTime(time),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return short ? clock : 'at $clock';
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

/// For example "Wi-Fi · 4.3 ms". Null without a connection. Diagnostics shows
/// more.
String? connectionOf(Transfer transfer) {
  final link = transfer.link;
  if (link == null) return null;
  return [?_mediumName(link.medium), _ms(link.roundTripMs)].join(' · ');
}

/// Explains the words that describe a connection.
Future<void> showConnectionInfo(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const SafeArea(
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(Gap.huge, 0, Gap.huge, Gap.huge),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: Gap.large,
            children: [
              _Explained(
                'Nearby, with a green dot',
                'The device is on the same network and has Sharelink open. '
                    'You can send to it now.',
              ),
              _Explained(
                'A day or a time, with a grey dot',
                'The device was last seen then. Now it is off, on another '
                    'network, or Sharelink is closed there. Some networks also '
                    'hide devices from each other. If you send something, it '
                    'waits for the device for a few minutes.',
              ),
              _Explained(
                'Removed you',
                'Someone removed this device on the other one, so neither can '
                    'send to the other. Pair them again, or remove the entry '
                    'here too.',
              ),
              _Explained(
                'Connected',
                'Files go straight to the other device, through your own '
                    'network and not over the internet. They are always '
                    'encrypted. "Details" in the menu of a device shows its '
                    'address.',
              ),
              _Explained(
                'Wi-Fi or cable, and milliseconds',
                'On a transfer: what this device uses, and how long a message '
                    'takes there and back. A high number means a weak or busy '
                    'network. The other device may use something else. '
                    'Diagnostics in Settings shows more.',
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
