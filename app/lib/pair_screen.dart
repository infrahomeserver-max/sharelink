import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

import 'app_state.dart';
import 'get_screen.dart';
import 'help_screen.dart';
import 'refresh.dart';
import 'scan_screen.dart';
import 'src/rust/api/engine.dart';
import 'theme.dart';

/// Other devices can ask to pair only while this screen is open.
class PairScreen extends StatefulWidget {
  const PairScreen({required this.state, super.key});

  final AppState state;

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  /// Links work for 5 minutes, so a new one is made shortly before that.
  static const _renewAfter = Duration(minutes: 4, seconds: 30);

  final _link = TextEditingController();
  final _scroll = ScrollController();
  late final int _pairingsBefore;
  late final Timer _renew;
  late Future<OwnInvite> _ownInvite;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.state.pairingError = '';
    _pairingsBefore = widget.state.pairings;
    _ownInvite = widget.state.engine.beginPairing();
    _renew = Timer.periodic(_renewAfter, (_) {
      setState(() {
        _ownInvite = widget.state.engine.beginPairing();
      });
    });
    widget.state.addListener(_closeWhenPaired);
  }

  @override
  void dispose() {
    widget.state.removeListener(_closeWhenPaired);
    _renew.cancel();
    _link.dispose();
    _scroll.dispose();
    unawaited(widget.state.engine.endPairing());
    super.dispose();
  }

  void _closeWhenPaired() {
    if (widget.state.pairings == _pairingsBefore) return;
    widget.state.removeListener(_closeWhenPaired);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Paired with ${widget.state.lastPaired}')),
    );
    // The scanner may be on top.
    final route = ModalRoute.of(context);
    Navigator.of(context)
      ..popUntil((r) => r == route || r.isFirst)
      ..pop();
  }

  Future<void> _scan(QrCamera camera) async {
    final engine = widget.state.engine;
    final link = await Navigator.of(context).push(
      MaterialPageRoute<String>(
        builder: (_) => ScanScreen(engine: engine, camera: camera),
      ),
    );
    if (link == null || !mounted) return;
    await _pair(() => engine.pairWithLink(link: link));
  }

  /// Progress and errors are at the top, which a phone may have scrolled away.
  void _showOutcome() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  Future<void> _pair(Future<String> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    _showOutcome();
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(() => _error = '$e');
        _showOutcome();
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (mounted && text.isNotEmpty) _link.text = text;
  }

  List<Widget> _nearby(TextStyle? heading) {
    final engine = widget.state.engine;
    return [
      Row(
        children: [
          Expanded(child: Text('Nearby devices', style: heading)),
          RefreshButton(state: widget.state),
        ],
      ),
      const Text('Open this screen on the other device too.'),
      FutureBuilder(
        future: _ownInvite,
        builder: (context, snapshot) {
          final name = snapshot.data?.name;
          if (name == null) return const SizedBox.shrink();
          return Text('There, this device is called "$name" for now.');
        },
      ),
      for (final device in widget.state.nearby)
        ListTile(
          leading: const Icon(Icons.devices),
          title: Text(device.name),
          trailing: const Icon(Icons.chevron_right),
          onTap: _busy
              ? null
              : () => _pair(() => engine.pairNearby(id: device.id)),
        ),
      if (widget.state.nearby.isEmpty)
        const ListTile(
          leading: Icon(Icons.wifi_find),
          title: Text('Looking for devices...'),
          subtitle: Text('Both need to be on the same Wi-Fi or network.'),
        ),
      Wrap(
        spacing: Gap.small,
        children: [
          HelpButton(state: widget.state),
          const GetButton(),
        ],
      ),
    ];
  }

  List<Widget> _otherLink(TextStyle? heading) {
    final engine = widget.state.engine;
    final camera = widget.state.camera;
    return [
      Text(
        camera == null
            ? 'Use a link from the other device'
            : 'Use the code or link from the other device',
        style: heading,
      ),
      const SizedBox(height: Gap.small),
      if (camera != null) ...[
        OutlinedButton.icon(
          icon: const Icon(Icons.qr_code_scanner),
          label: const Text('Scan QR'),
          onPressed: _busy ? null : () => _scan(camera),
        ),
        const SizedBox(height: Gap.large),
      ],
      TextField(
        controller: _link,
        decoration: InputDecoration(
          labelText: 'Pairing link',
          border: fieldBorder,
          suffixIcon: IconButton(
            tooltip: 'Paste',
            icon: const Icon(Icons.content_paste),
            onPressed: _paste,
          ),
        ),
      ),
      const SizedBox(height: Gap.small),
      Align(
        alignment: Alignment.centerRight,
        child: FilledButton(
          onPressed: _busy
              ? null
              : () => _pair(() => engine.pairWithLink(link: _link.text)),
          child: const Text('Pair'),
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final heading = theme.textTheme.titleMedium;
    return Scaffold(
      appBar: AppBar(title: const Text('Pair a device')),
      body: ListenableBuilder(
        listenable: widget.state,
        builder: (context, _) {
          final error = _error ?? widget.state.pairingError;
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: Sizes.text),
              child: PullToRefresh(
                state: widget.state,
                // Not a ListView: that one keeps its place when an error is
                // added at the top, which leaves the error out of view.
                child: SingleChildScrollView(
                  controller: _scroll,
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.fromLTRB(
                    Gap.medium,
                    0,
                    Gap.medium,
                    Gap.large,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Always one child, so that the link field below keeps its
                      // place in the list, and with it the focus.
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_busy) const LinearProgressIndicator(),
                          if (error.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: Gap.small,
                              ),
                              child: Text(
                                'Pairing did not work: $error',
                                style: TextStyle(
                                  color: theme.colorScheme.error,
                                ),
                              ),
                            ),
                        ],
                      ),
                      PairSection(children: _nearby(heading)),
                      PairSection(children: _otherLink(heading)),
                      PairSection(
                        children: [
                          Text(
                            'Or let the other device use this one',
                            style: heading,
                          ),
                          const SizedBox(height: Gap.small),
                          FutureBuilder(
                            future: _ownInvite,
                            builder: (context, snapshot) {
                              final link = snapshot.data?.link;
                              if (snapshot.hasError) {
                                return Text('${snapshot.error}');
                              }
                              return link == null
                                  ? const SizedBox(height: Sizes.qrPlace)
                                  : _OwnLink(link: link);
                            },
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One way to do it, on a card.
class PairSection extends StatelessWidget {
  const PairSection({required this.children, super.key});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(vertical: Gap.section),
      // Taps on the list inside are drawn on the card.
      clipBehavior: Clip.antiAlias,
      // Otherwise, a screen reader takes the whole card for the text field or the device in it.
      semanticContainer: false,
      child: Padding(
        padding: const EdgeInsets.all(Gap.medium),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}

class _OwnLink extends StatelessWidget {
  const _OwnLink({required this.link});

  final String link;

  Future<void> _copy(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: link));
    messenger.showSnackBar(const SnackBar(content: Text('Link copied')));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      spacing: Gap.medium,
      children: [
        QrView(
          data: link,
          size: Sizes.qr,
          label: 'QR code with the pairing link',
        ),
        OutlinedButton.icon(
          icon: const Icon(Icons.copy),
          label: const Text('Copy link'),
          onPressed: () => _copy(context),
        ),
        const Text(
          'Share it privately. Anyone who has it can ask to pair with this '
          'device. It works once, for a few minutes.',
          textAlign: TextAlign.center,
        ),
      ],
    );
  }
}

/// Always dark on white, since many scanners cannot read the reverse.
class QrView extends StatelessWidget {
  const QrView({
    required this.data,
    required this.size,
    required this.label,
    super.key,
  });

  final String data;
  final double size;

  /// What a screen reader says.
  final String label;

  static QrImage codeOf(String data) =>
      QrImage(QrCode(payload: QrPayload.fromString(data)));

  @override
  Widget build(BuildContext context) {
    final image = codeOf(data);
    return Semantics(
      label: label,
      image: true,
      child: CustomPaint(size: Size.square(size), painter: QrPainter(image)),
    );
  }
}

class QrPainter extends CustomPainter {
  QrPainter(this.image);

  final QrImage image;

  /// Empty modules around the code, which the standard requires.
  static const margin = 4;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = qrPaper);
    final module = size.width / (image.moduleCount + 2 * margin);
    final dark = Paint()
      ..color = qrInk
      // Smooth edges would leave thin lines between the modules.
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (!image.isDark(row, col)) continue;
        final left = (col + margin) * module;
        final top = (row + margin) * module;
        canvas.drawRect(Rect.fromLTWH(left, top, module, module), dark);
      }
    }
  }

  @override
  bool shouldRepaint(QrPainter old) => old.image != image;
}
