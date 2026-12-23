import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';

import 'src/rust/api/engine.dart';

enum TransferStatus { running, waiting, paused, finished, failed }

class Transfer {
  Transfer(AppEvent event)
    : number = event.number,
      incoming = event.incoming,
      peer = event.peer,
      label = event.text,
      total = event.bytes.toInt(),
      skipped = event.count;

  final int number;
  final bool incoming;
  final String peer;
  final String label;
  final int total;
  final int skipped;
  int done = 0;
  TransferStatus status = TransferStatus.running;
  String message = '';

  bool get active =>
      status == TransferStatus.running ||
      status == TransferStatus.waiting ||
      status == TransferStatus.paused;

  /// A receiver can pause only while data arrives. A sender can pause while
  /// it waits for the connection too.
  bool get canPause =>
      status == TransferStatus.running ||
      (status == TransferStatus.waiting && !incoming);

  /// Only the sender has the files to continue with.
  bool get canResume => status == TransferStatus.paused && !incoming;

  /// An empty transfer has no size to divide by.
  double get fraction => total == 0 ? 0 : (done / total).clamp(0, 1).toDouble();
}

/// What the screens show. Contains no protocol or security logic.
class AppState extends ChangeNotifier {
  AppState(
    this.engine, {
    this.pickFiles = _pickFiles,
    this.pickFolder = getDirectoryPath,
    this.publish,
    this.showTransferring,
  }) {
    if (showTransferring != null) addListener(_updateBackground);
    _events = engine.events().listen(_handle);
    // Files that an earlier run did not get to. If this fails, the next
    // start tries again.
    unawaited(publish?.call(const []).catchError((_) {}));
  }

  final AppEngine engine;
  final Future<List<String>> Function() pickFiles;

  /// Null where folders cannot be chosen.
  final Future<String?> Function()? pickFolder;

  /// Moves received files to where the user finds them, if needed.
  final Future<void> Function(List<String> paths)? publish;

  /// Keeps the app running in the background while it gets a text, if the
  /// system needs that. Null ends it.
  final Future<void> Function(String? text)? showTransferring;
  late final StreamSubscription<AppEvent> _events;

  /// The sender gives up after 5 minutes. A receiver is not told, so it must
  /// not keep the phone awake forever.
  static const _longestWait = Duration(minutes: 6);
  String? _shown;
  Timer? _waiting;
  bool _waitedTooLong = false;

  void _updateBackground() {
    bool any(TransferStatus status) =>
        _transfers.values.any((t) => t.status == status);
    if (any(TransferStatus.running) || !any(TransferStatus.waiting)) {
      _waiting?.cancel();
      _waiting = null;
      _waitedTooLong = false;
    } else if (!_waitedTooLong) {
      _waiting ??= Timer(_longestWait, () {
        _waiting = null;
        _waitedTooLong = true;
        _updateBackground();
      });
    }

    final busy = _transfers.values
        .where(
          (t) =>
              t.status == TransferStatus.running ||
              t.status == TransferStatus.waiting,
        )
        .toList();
    final text = switch (busy) {
      [] => null,
      _ when _waitedTooLong => null,
      [final t] => '${t.label} ${t.incoming ? 'from' : 'to'} ${t.peer}',
      _ => '${busy.length} transfers',
    };
    if (text == _shown) return;
    _shown = text;
    // The transfer goes on without it while the app is visible.
    unawaited(showTransferring?.call(text).catchError((_) {}));
  }

  List<Device> devices = const [];
  List<Device> nearby = const [];

  /// The oldest question is shown first.
  final List<AppEvent> questions = [];
  final Map<int, Transfer> _transfers = {};

  /// Counts pairings, so that the pairing screen knows when to close.
  int pairings = 0;
  String lastPaired = '';
  String pairingError = '';

  /// Something the user should know, shown until dismissed. Empty if none.
  String notice = '';

  Iterable<Transfer> get transfers => _transfers.values.toList().reversed;

  Future<void> refreshDevices() async {
    devices = await engine.devices();
    notifyListeners();
  }

  Future<void> sendFiles(Device to) async {
    final paths = await pickFiles();
    if (paths.isNotEmpty) await engine.send(to: to.id, paths: paths);
  }

  Future<void> sendFolder(Device to) async {
    final path = await pickFolder?.call();
    if (path != null) await engine.send(to: to.id, paths: [path]);
  }

  Future<void> unpair(Device device) async {
    await engine.unpair(id: device.id);
    await refreshDevices();
  }

  void answer(AppEvent question, bool yes) {
    questions.remove(question);
    notifyListeners();
    unawaited(engine.answer(question: question.number, yes: yes));
  }

  void dismissNotice() {
    notice = '';
    notifyListeners();
  }

  void clearFinished() {
    _transfers.removeWhere((_, t) => !t.active);
    notifyListeners();
  }

  void _handle(AppEvent event) {
    final transfer = _transfers[event.number];
    switch (event.kind) {
      case EventKind.nearby:
        nearby = event.devices;
      case EventKind.pairQuestion || EventKind.offerQuestion:
        questions.add(event);
      case EventKind.questionClosed:
        questions.removeWhere((q) => q.number == event.number);
      case EventKind.paired:
        pairings++;
        lastPaired = event.peer;
        pairingError = '';
        unawaited(refreshDevices());
      case EventKind.pairingFailed:
        pairingError = event.text;
      case EventKind.started:
        // A resumed transfer keeps its place in the list.
        _transfers[event.number] = Transfer(event)..done = transfer?.done ?? 0;
      case EventKind.progress:
        transfer
          ?..done = event.bytes.toInt()
          ..status = TransferStatus.running;
      case EventKind.waiting:
        transfer?.status = TransferStatus.waiting;
      case EventKind.paused:
        transfer?.status = TransferStatus.paused;
      case EventKind.finished:
        transfer?.done = transfer.total;
        if (transfer != null) unawaited(_finish(transfer, event.items));
      case EventKind.failed:
        transfer
          ?..status = TransferStatus.failed
          ..message = event.text;
      case EventKind.removedOld:
        final files = event.count == 1 ? '1 file' : '${event.count} files';
        notice =
            'Deleted $files (${formatBytes(event.bytes.toInt())}) that '
            'stopped arriving more than 7 days ago. If they are sent again, '
            'they start over.';
    }
    notifyListeners();
  }

  Future<void> _finish(Transfer transfer, List<String> paths) async {
    final publish = this.publish;
    if (transfer.incoming && publish != null) {
      try {
        await publish(paths);
        transfer.message = ', in Downloads/Sharelink';
      } catch (e) {
        transfer
          ..status = TransferStatus.failed
          ..message = 'the files arrived, but $e';
        if (!_disposed) notifyListeners();
        return;
      }
    }
    transfer.status = TransferStatus.finished;
    if (!_disposed) notifyListeners();
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _waiting?.cancel();
    unawaited(_events.cancel());
    super.dispose();
  }
}

Future<List<String>> _pickFiles() async =>
    (await openFiles()).map((file) => file.path).toList();

String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes B';
  var value = bytes / 1000;
  for (final unit in ['kB', 'MB', 'GB']) {
    // Rounds up to the next unit instead of showing "1000 MB".
    if (value < 999.5) {
      return '${value.toStringAsFixed(value < 9.95 ? 1 : 0)} $unit';
    }
    value /= 1000;
  }
  return '${value.toStringAsFixed(1)} TB';
}
