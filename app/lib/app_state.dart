import 'dart:async';
import 'dart:io' show exit;
import 'dart:ui' show AppExitResponse;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'app_update.dart';
import 'notifications.dart';
import 'scan_screen.dart';
import 'src/rust/api/engine.dart';

enum TransferStatus {
  running,
  waiting,
  paused,

  /// Everything arrived, and is being moved to where the user finds it.
  saving,
  finished,
  failed,
}

/// Tells its listeners about changes at most 4 times a second, or as often as
/// given, and never leaves out the last one.
class Paced extends ChangeNotifier {
  Paced([this._pause = every]);

  static const every = Duration(milliseconds: 250);
  final Duration _pause;

  Timer? _resting;
  bool _late = false;

  void changed() {
    if (_resting != null) {
      _late = true;
      return;
    }
    _late = false;
    _resting = Timer(_pause, () {
      _resting = null;
      if (_late) changed();
    });
    notifyListeners();
  }

  @override
  void dispose() {
    _resting?.cancel();
    super.dispose();
  }
}

class Transfer {
  Transfer(AppEvent event)
    : number = event.number,
      incoming = event.incoming,
      peerId = event.items.firstOrNull ?? '',
      peer = event.peer,
      label = event.text,
      total = event.bytes.toInt(),
      skipped = event.count;

  final int number;
  final bool incoming;
  final String peerId;
  final String peer;
  final String label;
  final int total;
  final int skipped;

  /// Progress is told here only, since it needs no other part of the screen.
  final moved = Paced();

  /// How the connection runs. Null while there is none.
  Link? link;

  /// The latest one, also after it has ended. For Diagnostics.
  Link? lastLink;

  /// Where the first received file was saved. Empty if there is none.
  String savedAt = '';
  int done = 0;
  TransferStatus status = TransferStatus.running;
  String message = '';

  /// Bytes per second, evened out. Null until there is enough to tell.
  double? speed;
  DateTime? _measured;
  int _doneThen = 0;

  void progress(int bytes, DateTime now) {
    done = bytes;
    status = TransferStatus.running;
    final since = _measured;
    if (since == null) {
      _measured = now;
      _doneThen = bytes;
      return;
    }
    final passed = now.difference(since).inMilliseconds;
    if (passed < 1000) return;
    final latest = (bytes - _doneThen) * 1000 / passed;
    speed = speed == null ? latest : speed! * 0.7 + latest * 0.3;
    _measured = now;
    _doneThen = bytes;
  }

  /// Whether the engine can continue it, or ask the sender to.
  bool _canResume = false;

  /// After an interruption, the old speed says nothing.
  void interrupt(TransferStatus to, {bool canResume = false}) {
    status = to;
    _canResume = canResume;
    link = null;
    speed = null;
    _measured = null;
  }

  Duration? get timeLeft {
    final speed = this.speed;
    if (speed == null || speed < 1) return null;
    return Duration(seconds: ((total - done) / speed).ceil());
  }

  bool get active => canCancel || status == TransferStatus.saving;

  /// Once everything has arrived, there is nothing left to stop.
  bool get canCancel =>
      status == TransferStatus.running ||
      status == TransferStatus.waiting ||
      status == TransferStatus.paused;

  /// A receiver can pause only while data arrives. A sender can pause while
  /// it waits for the connection too.
  bool get canPause =>
      status == TransferStatus.running ||
      (status == TransferStatus.waiting && !incoming);

  /// Not while it is being tried already, nor if the sender cannot be asked.
  bool get canResume =>
      _canResume &&
      (status == TransferStatus.paused || status == TransferStatus.waiting);

  /// An empty transfer has no size to divide by.
  double get fraction => total == 0 ? 0 : (done / total).clamp(0, 1).toDouble();
}

/// What the screens show. Contains no protocol or security logic.
class AppState extends ChangeNotifier {
  AppState(
    this.engine, {
    this.pickFiles = _pickFiles,
    this.pickFolder = getDirectoryPath,
    this.canChangeReceiveFolder = true,
    this.publish,
    this.notifications,
    this.cleanCopies,
    this.showDownloads,
    this.openPage,
    this.takeShared,
    this.camera,
    this.installer,
    this.tellTheme,
    this.quit = _quit,
    this.now = DateTime.now,
  }) {
    if (notifications != null) {
      addListener(_updateNotifications);
      _progressed.addListener(() => _updateNotifications(progress: true));
    }
    _events = engine.events().listen(_handle);
    // While it is hidden, Android lets the app hear no other devices, so they
    // may have forgotten this one.
    _visible = AppLifecycleListener(
      onShow: () => unawaited(engine.refresh()),
      onExitRequested: _close,
    );
    // Files that an earlier run did not get to. If this fails, the next
    // start tries again.
    unawaited(publish?.call(const []).catchError((_) {}));
    // Another app may have started this one to share files.
    unawaited(loadShared());
    unawaited(_checkQuietly());
  }

  final AppEngine engine;
  late final AppLifecycleListener _visible;

  /// The user's choice. The system's own setting counts too.
  late final reduceAnimations = ValueNotifier(
    engine.settings().reduceAnimations,
  );

  /// Light, dark, or like the system.
  late final appearance = ValueNotifier(engine.settings().appearance);

  /// Tells the phone whether the app is dark. Null on computers.
  final Future<void> Function({required bool dark})? tellTheme;

  /// Transfers as cards or as a table.
  late final transferView = ValueNotifier(engine.settings().transferView);

  Future<void> saveSettings(AppSettings settings) async {
    await engine.setSettings(settings: settings);
    if (_disposed) return;
    reduceAnimations.value = settings.reduceAnimations;
    appearance.value = settings.appearance;
    transferView.value = settings.transferView;
  }

  final Future<List<String>> Function() pickFiles;

  /// Returns null if the user chooses none.
  final Future<String?> Function() pickFolder;

  /// False on Android, where received files always go to Downloads/Sharelink,
  /// and [pickFolder] returns a copy.
  final bool canChangeReceiveFolder;

  /// Moves received files to where the user finds them, if needed.
  final Future<void> Function(List<String> paths)? publish;

  /// Deletes the copies of files that were made for sending, except those
  /// still needed. Null where files are sent from where they are.
  final Future<void> Function(List<String> needed)? cleanCopies;

  /// Shows the folder that [publish] moves files to. Null where the core can
  /// show the file itself.
  final Future<void> Function()? showDownloads;

  /// Shows where a received file is. Never opens the file, since it comes from
  /// another device.
  Future<void> showFile(String path) =>
      showDownloads?.call() ?? engine.showInFolder(path: path);

  /// Opens a page in the browser. Null where the core can do that.
  final Future<void> Function(String url)? openPage;

  Future<void> _open(String url) =>
      openPage?.call(url) ?? engine.openPage(url: url);

  /// What is known about newer versions. Null if that cannot be read.
  late Updates? updates = _readUpdates();
  String _later = '';

  Updates? _readUpdates() {
    try {
      return engine.updates();
    } catch (_) {
      return null;
    }
  }

  /// A version newer than this one. Empty if none is known.
  String get newVersion => updates?.newer ?? '';

  /// Whether the main screen tells about [newVersion].
  bool get showsNewVersion => newVersion.isNotEmpty && newVersion != _later;

  /// Whether the user still has to be told about the automatic check.
  bool get asksAboutUpdates => !(updates?.told ?? true);

  /// Hides the new version on the main screen until the next start.
  void hideNewVersion() {
    _later = newVersion;
    notifyListeners();
  }

  /// Asks GitHub now, also if the automatic check is off.
  Future<void> checkForUpdate() async {
    final found = await engine.checkForUpdate(automatic: false);
    if (_disposed) return;
    updates = found;
    notifyListeners();
  }

  /// The core decides whether a check is due and allowed.
  Future<void> _checkQuietly() async {
    try {
      final found = await engine.checkForUpdate(automatic: true);
      if (_disposed) return;
      updates = found;
      notifyListeners();
    } catch (_) {
      // Without a network, for example. The next one is a day later.
    }
  }

  Future<void> setAutomaticUpdates(bool on) async {
    await engine.setAutomaticUpdates(enabled: on);
    if (_disposed) return;
    updates = _readUpdates();
    notifyListeners();
  }

  /// The answer to the notice about the automatic check.
  Future<void> answerAboutUpdates(bool on) async {
    await setAutomaticUpdates(on);
    if (on) await _checkQuietly();
  }

  /// Opens the page of [newVersion] in the browser. The user downloads it.
  Future<void> showNewVersion() => _open(updates?.page ?? '');

  /// Installs updates on Android. Null on computers, where the core does.
  final PhoneInstaller? installer;

  /// Ends the app at once.
  final void Function() quit;

  /// Installs [newVersion], once the user has asked for it.
  late final update = AppUpdate(
    engine: engine,
    installer: installer,
    // Those that are paused go on after the next start.
    isTransferring: () => _transfers.values.any(
      (t) => t.active && t.status != TransferStatus.paused,
    ),
    transfers: this,
    close: () async {
      await _close();
      quit();
    },
  );

  Future<void> startUpdate() => update.run(newVersion);

  /// Android may have closed the app while the user allowed it to install
  /// updates. The tap on "Update" still counts then.
  Future<void> _continueUpdate() async {
    try {
      final version = await installer?.allowedMeanwhile() ?? '';
      if (_disposed || version.isEmpty || version != newVersion) return;
      await startUpdate();
    } catch (_) {
      // The user can still tap "Update".
    }
  }

  /// Tells the core that this version works, which keeps it after an update.
  /// Tells the user if the last update did not work.
  Future<void> startedWell() async {
    final why = await engine.startedWell();
    if (engine.isUpdateTest() && newVersion.isNotEmpty) {
      unawaited(update.run(newVersion, unattended: true));
    } else {
      unawaited(_continueUpdate());
    }
    if (why.isEmpty || _disposed) return;
    notice =
        'The update was not installed: $why. The old version works as before.';
    notifyListeners();
  }

  /// For example "Sharelink 0.1.1 (build 1234567)".
  late final String version = 'Sharelink ${engine.version()}';

  /// Copies the files that another app shared with this one, and returns the
  /// paths of the copies. Null where apps cannot do that.
  final Future<List<String>> Function()? takeShared;

  /// Scans pairing codes. Null on computers, which use the code or the link.
  final QrCamera? camera;
  final DateTime Function() now;

  /// Files from another app, until the user chooses devices for them.
  List<String> shared = const [];

  /// Also called when files are shared while the app is running.
  Future<void> loadShared() async {
    final take = takeShared;
    if (take != null) {
      _choosing++;
      try {
        final paths = await take();
        // The latest ones replace any that are still waiting.
        if (paths.isNotEmpty) shared = paths;
      } catch (e) {
        notice = 'The shared files cannot be sent: $e';
      } finally {
        _choosing--;
      }
      if (_disposed) return;
      notifyListeners();
    }
    await _clean();
  }

  Future<void> sendShared(List<Device> to) => _send(to, () async {
    final paths = shared;
    shared = const [];
    return paths;
  });

  void discardShared({String reason = ''}) {
    shared = const [];
    if (reason.isNotEmpty) notice = reason;
    notifyListeners();
    unawaited(_clean());
  }

  /// Above zero while files are chosen that the core does not know yet.
  int _choosing = 0;

  Future<void> _clean() async {
    bool choosing() => _choosing > 0 || shared.isNotEmpty;
    final clean = cleanCopies;
    if (clean == null || choosing()) return;
    try {
      final needed = await engine.unsentPaths();
      // Files may have been chosen meanwhile.
      if (!choosing()) await clean(needed);
    } catch (_) {
      // The next time deletes them.
    }
  }

  /// Null on computers.
  final PhoneNotifications? notifications;

  /// Progress in the notifications. Android makes the buttons of a notification
  /// anew each time it changes, and a tap at that moment can get lost. So the
  /// progress alone changes it rarely.
  static const progressEvery = Duration(seconds: 5);
  final _progressed = Paced(progressEvery);
  late final StreamSubscription<AppEvent> _events;

  /// The sender gives up after 5 minutes. A receiver is not told, so it must
  /// not keep the phone awake forever.
  static const _longestWait = Duration(minutes: 6);
  List<TransferNote> _shownTransfers = const [];
  List<OfferNote> _shownOffers = const [];
  Timer? _waiting;
  bool _waitedTooLong = false;

  /// Whether to explain what notifications are for, before the system asks.
  bool asksAboutNotifications = false;
  bool _checkedNotifications = false;

  Future<void> _checkNotifications() async {
    if (_checkedNotifications) return;
    _checkedNotifications = true;
    final must = await notifications?.mustAsk().catchError((_) => false);
    if (_disposed || must != true) return;
    asksAboutNotifications = true;
    notifyListeners();
  }

  Future<void> answerAboutNotifications({required bool yes}) async {
    asksAboutNotifications = false;
    notifyListeners();
    try {
      await notifications?.answer(yes: yes);
    } catch (_) {
      // Transfers work without them.
    }
    if (_disposed) return;
    // What was shown before the permission is not visible.
    _shownTransfers = const [];
    _shownOffers = const [];
    _updateNotifications();
  }

  /// A button in a notification. It can be pressed when there is nothing left
  /// to do, and must never answer a question about pairing.
  void notificationPressed(String button, int number) {
    final transfer = _transfers[number];
    switch (button) {
      case 'accept' || 'decline':
        final offer = questions
            .where(
              (q) => q.number == number && q.kind == EventKind.offerQuestion,
            )
            .firstOrNull;
        if (offer != null) answer(offer, button == 'accept');
      case 'pause' when transfer?.canPause ?? false:
        unawaited(engine.pause(transfer: number).catchError((_) {}));
      case 'cancel' when transfer?.canCancel ?? false:
        unawaited(engine.cancel(transfer: number).catchError((_) {}));
    }
  }

  TransferNote _transferNote(Transfer t) => (
    number: t.number,
    title: t.label,
    text: switch (t.status) {
      TransferStatus.waiting => 'waits for ${t.peer}',
      TransferStatus.saving => 'is being saved',
      _ => '${t.incoming ? 'from' : 'to'} ${t.peer}',
    },
    percent: t.status == TransferStatus.running
        ? (t.fraction * 100).floor()
        : null,
    canPause: t.canPause,
    canCancel: t.canCancel,
  );

  OfferNote _offerNote(AppEvent offer) {
    final more = offer.count - offer.items.length;
    final names = offer.items.join(', ');
    return (
      number: offer.number,
      title: offerTitle(offer),
      text:
          '${formatBytes(offer.bytes.toInt())} in total: $names'
          '${more > 0 ? ' and $more more' : ''}',
    );
  }

  /// The note as it is shown already, if only its progress is different.
  TransferNote _withoutProgress(TransferNote note) {
    for (final shown in _shownTransfers) {
      final same =
          note ==
          (
            number: shown.number,
            title: shown.title,
            text: shown.text,
            percent: note.percent,
            canPause: shown.canPause,
            canCancel: shown.canCancel,
          );
      if (same && note.percent != null && shown.percent != null) return shown;
    }
    return note;
  }

  /// Shows what has changed. New [progress] alone counts only if it is asked
  /// for, since this also runs for changes that have nothing to do with it.
  void _updateNotifications({bool progress = false}) {
    if (_disposed) return;
    bool any(TransferStatus status) =>
        _transfers.values.any((t) => t.status == status);
    if (any(TransferStatus.running) ||
        any(TransferStatus.saving) ||
        !any(TransferStatus.waiting)) {
      _waiting?.cancel();
      _waiting = null;
      _waitedTooLong = false;
    } else if (!_waitedTooLong) {
      _waiting ??= Timer(_longestWait, () {
        _waiting = null;
        _waitedTooLong = true;
        _updateNotifications();
      });
    }

    final busy = [
      if (!_waitedTooLong)
        for (final t in _transfers.values)
          if (t.active && t.status != TransferStatus.paused)
            progress ? _transferNote(t) : _withoutProgress(_transferNote(t)),
    ];
    if (!listEquals(busy, _shownTransfers)) {
      _shownTransfers = busy;
      // The transfer goes on without it while the app is visible.
      unawaited(notifications?.showTransfers(busy).catchError((_) {}));
    }
    final offers = [
      for (final question in questions)
        if (question.kind == EventKind.offerQuestion) _offerNote(question),
    ];
    if (!listEquals(offers, _shownOffers)) {
      _shownOffers = offers;
      unawaited(notifications?.showOffers(offers).catchError((_) {}));
    }
  }

  /// Looks for devices at once. Ends when most of them have had the time to
  /// answer. Those that are gone lose their green dot within 10 seconds.
  Future<void> refreshNearby() async {
    await engine.refresh();
    await Future<void>.delayed(const Duration(seconds: 2));
  }

  List<Device> devices = const [];
  List<Device> nearby = const [];

  /// IDs of the paired devices that are on this network.
  Set<String> get reachable => reachableBy.keys.toSet();

  /// The same, with how each of them is reached.
  Map<String, Link> reachableBy = const {};

  /// When paired devices were last on this network. Not for those never seen.
  late Map<String, DateTime> lastSeen = _readLastSeen();

  Map<String, DateTime> _readLastSeen() => {
    for (final seen in engine.lastSeen())
      seen.id: DateTime.fromMillisecondsSinceEpoch(seen.time.toInt() * 1000),
  };

  /// Some networks hide devices from each other that can still connect, so a
  /// running transfer counts too.
  bool isOnline(Device device) =>
      reachableBy.containsKey(device.id) || linkOf(device) != null;

  /// The connection of a transfer with this device that is running.
  Link? linkOf(Device device) => _transfers.values
      .where((t) => t.peerId == device.id && t.link != null)
      .firstOrNull
      ?.link;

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
    if (!_disposed) notifyListeners();
  }

  Future<void> sendFiles(List<Device> to) => _send(to, pickFiles);

  Future<void> sendFolder(List<Device> to) => _send(to, () async {
    final path = await pickFolder();
    return [?path];
  });

  /// Each device gets its own transfer, all at the same time.
  Future<void> _send(
    List<Device> to,
    Future<List<String>> Function() choose,
  ) async {
    _choosing++;
    try {
      final paths = await choose();
      if (paths.isEmpty) return;
      Object? problem;
      for (final device in to) {
        try {
          await engine.send(to: device.id, paths: paths);
        } catch (e) {
          // The others still get the files.
          problem ??= '${device.name}: $e';
        }
      }
      if (problem != null) throw problem;
    } finally {
      _choosing--;
    }
  }

  Future<void> unpair(Device device) async {
    await engine.unpair(id: device.id);
    await refreshDevices();
  }

  /// IDs of devices that a newly paired one may replace.
  final Set<String> _twins = {};

  /// Devices that seemed to be here when one with the same name was paired, and
  /// when that was. One that was just removed counts as nearby for 2 minutes.
  final Map<String, DateTime> _leaving = {};
  static const _leavingTime = Duration(minutes: 3);

  /// A device that was not here when one with the same name was paired. It is
  /// probably the same device after a new installation. Names prove nothing,
  /// so only the user can say so.
  Device? get oldTwin =>
      devices.where((d) => _twins.contains(d.id)).firstOrNull;

  Future<void> _pairedWith(String? id) async {
    await refreshDevices();
    final name = devices.where((d) => d.id == id).firstOrNull?.name;
    if (_disposed || name == null) return;
    _twins.remove(id);
    _leaving.remove(id);
    for (final device in devices) {
      if (device.id == id || device.name != name) continue;
      if (isOnline(device)) {
        _leaving[device.id] = now();
      } else {
        _twins.add(device.id);
      }
    }
    notifyListeners();
  }

  void _updateTwins() {
    // A device that appears is in use, so nothing replaced it.
    _twins.removeWhere(reachable.contains);
    _leaving.removeWhere((id, paired) {
      if (now().difference(paired) > _leavingTime) return true;
      final gone = !devices.any((d) => d.id == id && isOnline(d));
      if (gone) _twins.add(id);
      return gone;
    });
  }

  /// The answer to whether a new device replaces [oldTwin].
  Future<void> answerAboutTwin(Device old, {required bool replace}) async {
    _twins.remove(old.id);
    notifyListeners();
    if (!replace) return;
    try {
      await unpair(old);
    } catch (e) {
      notice = '${old.name} could not be removed: $e';
      if (!_disposed) notifyListeners();
    }
  }

  List<Device> get offline => [...devices.where((d) => !isOnline(d))];

  /// Removes these devices, except those that have appeared meanwhile.
  Future<void> removeOffline(List<Device> chosen) async {
    Object? problem;
    for (final device in chosen) {
      if (isOnline(device)) continue;
      try {
        await engine.unpair(id: device.id);
      } catch (e) {
        // The others are still removed.
        problem ??= '${device.name}: $e';
      }
    }
    await refreshDevices();
    if (problem != null) throw problem;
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
    _transfers.removeWhere((_, t) {
      if (!t.active) t.moved.dispose();
      return !t.active;
    });
    notifyListeners();
  }

  void _handle(AppEvent event) {
    final transfer = _transfers[event.number];
    switch (event.kind) {
      case EventKind.nearby:
        nearby = event.devices;
      case EventKind.reachable:
        reachableBy = Map.fromIterables(event.items, event.links);
        lastSeen = _readLastSeen();
        _updateTwins();
      case EventKind.link:
        // It can still arrive just after the transfer has stopped.
        if (transfer?.status == TransferStatus.running) {
          final link = event.links.firstOrNull;
          transfer
            ?..link = link
            ..lastLink = link;
        }
      case EventKind.pairQuestion || EventKind.offerQuestion:
        questions.add(event);
        // Pairing happens on the screen, so it needs no notification.
        if (event.kind == EventKind.offerQuestion) {
          unawaited(_checkNotifications());
        }
      case EventKind.questionClosed:
        questions.removeWhere((q) => q.number == event.number);
      case EventKind.paired:
        pairings++;
        lastPaired = event.peer;
        pairingError = '';
        unawaited(_pairedWith(event.items.firstOrNull));
      case EventKind.pairingFailed:
        pairingError = event.text;
      case EventKind.devicesChanged:
        unawaited(refreshDevices());
      case EventKind.started:
        // A resumed transfer keeps its place in the list.
        _transfers[event.number] = Transfer(event)..done = transfer?.done ?? 0;
        transfer?.moved.dispose();
        unawaited(_checkNotifications());
      case EventKind.progress:
        final ran = transfer?.status == TransferStatus.running;
        transfer?.progress(event.bytes.toInt(), now());
        if (ran) {
          transfer?.moved.changed();
          if (notifications != null) _progressed.changed();
          return;
        }
      case EventKind.waiting:
        transfer?.interrupt(TransferStatus.waiting, canResume: event.canResume);
      case EventKind.paused:
        transfer
          ?..interrupt(TransferStatus.paused, canResume: event.canResume)
          ..message = event.text;
      case EventKind.finished:
        if (transfer != null && event.text.isNotEmpty) {
          // Tells why a transfer was slow. Contains no names.
          final speed = formatBytes(transfer.speed?.round() ?? 0);
          debugPrint(
            'Sharelink sent ${formatBytes(transfer.total)}, '
            'lately at $speed/s: ${event.text}',
          );
        }
        transfer?.done = transfer.total;
        if (transfer != null) unawaited(_finish(transfer, event.items));
        unawaited(_clean());
      case EventKind.failed:
        transfer
          ?..interrupt(TransferStatus.failed)
          ..message = event.text;
        unawaited(_clean());
      case EventKind.removedOld:
        final files = event.count == 1 ? '1 file' : '${event.count} files';
        notice =
            'Deleted $files (${formatBytes(event.bytes.toInt())}) that '
            'stopped arriving more than 7 days ago';
    }
    notifyListeners();
  }

  Future<void> _finish(Transfer transfer, List<String> paths) async {
    final publish = this.publish;
    if (transfer.incoming && publish != null) {
      // Copying a large file takes a while.
      transfer.interrupt(TransferStatus.saving);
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
    transfer
      ..status = TransferStatus.finished
      ..savedAt = paths.firstOrNull ?? ''
      ..link = null;
    if (!_disposed) notifyListeners();
  }

  /// Only on computers, when the window closes. Other devices then see at once
  /// that a transfer was interrupted, instead of after a timeout.
  Future<AppExitResponse> _close() async {
    try {
      await engine.stop().timeout(const Duration(seconds: 2));
    } catch (_) {
      // They still notice it, only later.
    }
    return AppExitResponse.exit;
  }

  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _waiting?.cancel();
    for (final transfer in _transfers.values) {
      transfer.moved.dispose();
    }
    _progressed.dispose();
    update.dispose();
    _visible.dispose();
    unawaited(_events.cancel());
    reduceAnimations.dispose();
    appearance.dispose();
    transferView.dispose();
    super.dispose();
  }
}

void _quit() => exit(0);

Future<List<String>> _pickFiles() async =>
    (await openFiles()).map((file) => file.path).toList();

String formatDuration(Duration time) {
  final (hours, minutes) = (time.inHours, time.inMinutes % 60);
  if (hours > 0) return '$hours h $minutes min';
  if (minutes > 0) return '$minutes min';
  return '${time.inSeconds} s';
}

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
