import 'dart:async';

import 'package:flutter/foundation.dart';

import 'src/rust/api/engine.dart';

/// Installs on Android, where the system does it and asks the user itself.
abstract interface class PhoneInstaller {
  /// Whether the user still has to allow Sharelink to install apps.
  Future<bool> mustAllow();

  /// Shows Android's page for that, and remembers [version] in case Android
  /// closes the app meanwhile. Returns whether it is allowed then.
  Future<bool> allow(String version);

  /// The version that [allow] was called for, if Android closed the app before
  /// it could return, and if it is allowed now. Otherwise empty, and so is a
  /// second answer.
  Future<String> allowedMeanwhile();

  /// Checks that the file is this app in that version, and has Android ask the
  /// user. If it fails later, `AppState.updateFailed` is called.
  Future<void> install(String path, String version);
}

enum UpdateStep {
  /// Android shows its page for the permission.
  allowing,

  /// Files are being transferred, which an update would interrupt.
  waiting,
  downloading,
  reconnecting,
  checking,

  /// On computers, the user says when the app restarts.
  ready,
  installing;

  bool get canCancel => switch (this) {
    waiting || downloading || reconnecting || ready => true,
    allowing || checking || installing => false,
  };
}

/// An update that the user has started. The core does the work, and this tells
/// it when.
class AppUpdate extends ChangeNotifier {
  AppUpdate({
    required this.engine,
    required this.installer,
    required this.isTransferring,
    required this.transfers,
    required this.close,
  });

  final AppEngine engine;

  /// Null on computers.
  final PhoneInstaller? installer;

  final bool Function() isTransferring;

  /// Tells when [isTransferring] may have changed.
  final Listenable transfers;

  /// Closes the app, which is what the core's helper waits for.
  final Future<void> Function() close;

  /// Null if none is running.
  UpdateStep? step;
  int done = 0;
  int total = 0;

  /// Why the last one failed. Empty if it did not.
  String problem = '';
  bool _running = false;
  bool _cancelled = false;
  bool _restart = false;
  bool _disposed = false;

  void _go(UpdateStep? to) {
    step = to;
    if (!_disposed) notifyListeners();
  }

  /// With [unattended], it also restarts by itself.
  Future<void> run(String version, {bool unattended = false}) async {
    if (_running) return;
    _running = true;
    _cancelled = false;
    _restart = unattended;
    problem = '';
    done = total = 0;
    try {
      final installer = this.installer;
      if (installer != null && await installer.mustAllow()) {
        _go(UpdateStep.allowing);
        if (!await installer.allow(version)) {
          throw 'Sharelink may not install updates';
        }
      }
      await _transfersEnd();
      if (_cancelled) return;
      _go(UpdateStep.downloading);
      final path = await _download();
      if (path == null) return;
      if (installer == null) await _restartWanted();
      // One may have begun meanwhile. The download is kept.
      if (!_cancelled) await _transfersEnd();
      if (_cancelled) return;
      _go(UpdateStep.installing);
      if (installer != null) {
        await installer.install(path, version);
      } else {
        await engine.beginUpdate();
        await close();
      }
    } catch (e) {
      problem = '$e';
    } finally {
      _running = false;
      _go(null);
    }
  }

  Future<void> _restartWanted() async {
    if (_restart) return;
    _go(UpdateStep.ready);
    while (!_restart && !_cancelled) {
      await _next(this);
    }
  }

  /// Once it is ready, closes the app and opens it again with the new version.
  void restart() {
    _restart = true;
    if (!_disposed) notifyListeners();
  }

  Future<void> _transfersEnd() async {
    if (!isTransferring()) return;
    _go(UpdateStep.waiting);
    final changes = Listenable.merge([transfers, this]);
    while (isTransferring() && !_cancelled) {
      await _next(changes);
    }
  }

  /// Null if the user has cancelled it.
  Future<String?> _download() async {
    // Read to its end, since leaving it early would wait for the core anyway.
    UpdateProgress? last;
    await for (final now in engine.getUpdate()) {
      last = now;
      switch (now.stage) {
        case UpdateStage.download:
          done = now.done.toInt();
          total = now.total.toInt();
          _go(UpdateStep.downloading);
        case UpdateStage.waiting:
          _go(UpdateStep.reconnecting);
        case UpdateStage.checking:
          _go(UpdateStep.checking);
        case UpdateStage.ready || UpdateStage.failed || UpdateStage.cancelled:
          continue;
      }
      // It may have been too early for the core.
      if (_cancelled) await engine.cancelUpdate();
    }
    return switch (last?.stage) {
      UpdateStage.ready => last!.text,
      UpdateStage.cancelled => null,
      UpdateStage.failed => throw last!.text,
      _ => throw 'the update has stopped',
    };
  }

  Future<void> cancel() async {
    final now = step;
    if (now == null || !now.canCancel) return;
    _cancelled = true;
    if (!_disposed) notifyListeners();
    // The core is done by then.
    if (now != UpdateStep.ready) await engine.cancelUpdate();
  }

  /// Android tells this after it has asked the user.
  void failed(String why) {
    problem = why;
    if (!_disposed) notifyListeners();
  }

  /// The user has read why it failed.
  void forgetProblem() => failed('');

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Completes with the next change.
Future<void> _next(Listenable of) {
  final completer = Completer<void>();
  void changed() {
    of.removeListener(changed);
    completer.complete();
  }

  of.addListener(changed);
  return completer.future;
}
