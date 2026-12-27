import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'src/rust/api/engine.dart';

/// Devices nearby come first, by name. Then the others: the one seen last comes
/// first, and those never seen are at the end, by name.
List<Device> sortDevices(
  Iterable<Device> devices, {
  required bool Function(Device) isOnline,
  required Map<String, DateTime> lastSeen,
}) {
  // Asked once each, so that the answers cannot change while sorting.
  final online = {
    for (final device in devices)
      if (isOnline(device)) device.id,
  };
  int byName(Device a, Device b) {
    final names = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return names != 0 ? names : a.id.compareTo(b.id);
  }

  return devices.toList()..sort((a, b) {
    final (here, there) = (online.contains(a.id), online.contains(b.id));
    if (here != there) return here ? -1 : 1;
    if (here) return byName(a, b);
    final (seenA, seenB) = (lastSeen[a.id], lastSeen[b.id]);
    if (seenA == null && seenB == null) return byName(a, b);
    if (seenA == null) return 1;
    if (seenB == null) return -1;
    final times = seenB.compareTo(seenA);
    return times != 0 ? times : byName(a, b);
  });
}

/// Shows devices in the order given, but never moves them under a finger or an
/// open menu. A new order is shown once the list has been left alone for a
/// moment, with a short movement.
class DeviceList extends StatefulWidget {
  const DeviceList({required this.devices, required this.builder, super.key});

  /// In the order to show.
  final List<Device> devices;

  /// Must tell when a menu of the device opens and closes.
  final Widget Function(Device device, ValueChanged<bool> onMenu) builder;

  @override
  State<DeviceList> createState() => _DeviceListState();
}

class _DeviceListState extends State<DeviceList> {
  /// A second tap may follow the first.
  static const _calm = Duration(milliseconds: 700);

  late List<String> _order = [for (final d in widget.devices) d.id];
  final Map<String, GlobalKey> _keys = {};
  Map<String, double> _heights = const {};

  /// How far each device was from its new place when the order last changed.
  Map<String, double> _moved = const {};
  int _changes = 0;

  final Set<String> _menus = {};
  final Set<int> _fingers = {};
  Timer? _resting;

  bool get _busy =>
      _menus.isNotEmpty || _fingers.isNotEmpty || _resting != null;

  @override
  void didUpdateWidget(DeviceList old) {
    super.didUpdateWidget(old);
    _update();
  }

  @override
  void dispose() {
    _resting?.cancel();
    super.dispose();
  }

  void _update() {
    final wanted = [for (final d in widget.devices) d.id];
    _menus.retainAll(wanted);
    _keys.removeWhere((id, _) => !wanted.contains(id));
    if (!_busy) return _reorder(wanted);
    // New and removed devices are shown at once. The others stay in place.
    final known = _order.toSet();
    _order = [
      ..._order.where(wanted.contains),
      ...wanted.where((id) => !known.contains(id)),
    ];
  }

  void _reorder(List<String> wanted) {
    final before = _tops(_order);
    final after = _tops(wanted);
    _order = wanted;
    final moved = {
      for (final id in wanted)
        if (before[id] case final from?)
          if (after[id] case final to? when from != to) id: from - to,
    };
    if (moved.isEmpty) return;
    _moved = moved;
    _changes++;
  }

  /// Where each device is in an order. The heights stay the same.
  Map<String, double> _tops(List<String> order) {
    final tops = <String, double>{};
    var top = 0.0;
    for (final id in order) {
      final height = _heights[id];
      if (height == null) continue;
      tops[id] = top;
      top += height;
    }
    return tops;
  }

  /// Sizes may only be read once everything is in place.
  void _measure(Duration _) {
    if (!mounted) return;
    _heights = {
      for (final MapEntry(key: id, value: key) in _keys.entries)
        if (key.currentContext?.size case final size?) id: size.height,
    };
  }

  void _touched(VoidCallback change) {
    change();
    _resting?.cancel();
    _resting = null;
    if (_menus.isNotEmpty || _fingers.isNotEmpty) return;
    _resting = Timer(_calm, () {
      _resting = null;
      setState(_update);
    });
  }

  void _menu(String id, bool open) {
    // It can close after the list is gone.
    if (!mounted) return;
    _touched(() => open ? _menus.add(id) : _menus.remove(id));
  }

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback(_measure);
    final devices = {for (final d in widget.devices) d.id: d};
    final still = MediaQuery.disableAnimationsOf(context);
    return Listener(
      onPointerDown: (e) => _touched(() => _fingers.add(e.pointer)),
      onPointerUp: (e) => _touched(() => _fingers.remove(e.pointer)),
      onPointerCancel: (e) => _touched(() => _fingers.remove(e.pointer)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final id in _order)
            if (devices[id] case final device?)
              _Glide(
                key: _keys[id] ??= GlobalKey(),
                from: still ? 0 : _moved[id] ?? 0,
                change: _changes,
                child: widget.builder(device, (open) => _menu(id, open)),
              ),
        ],
      ),
    );
  }
}

/// Starts away from its place and moves there, once for each change.
class _Glide extends StatefulWidget {
  const _Glide({
    required this.from,
    required this.change,
    required this.child,
    super.key,
  });

  final double from;
  final int change;
  final Widget child;

  @override
  State<_Glide> createState() => _GlideState();
}

class _GlideState extends State<_Glide> with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    value: 1,
  );
  late final _way = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );

  @override
  void didUpdateWidget(_Glide old) {
    super.didUpdateWidget(old);
    if (widget.change == old.change) return;
    if (widget.from == 0) {
      _controller.value = 1;
    } else {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _way.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _way,
    child: widget.child,
    builder: (_, child) => Transform.translate(
      offset: Offset(0, widget.from * (1 - _way.value)),
      child: child,
    ),
  );
}
