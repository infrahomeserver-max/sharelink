import 'dart:async';

import 'package:flutter/foundation.dart';

import 'src/rust/api/engine.dart';

/// Installs on Android, where the system does it and asks the user itself.
abstract interface class PhoneInstaller {
  /// Whether the user still has to allow Sharelink to install apps.
  Future<bool> mustAllow();

  /// Shows Android's page for that. Returns whether it is allowed then.
  Future<bool> allow();

  /// Checks that the file is this app in that version, and has Android ask the
  /// user. If it fails later, `AppState.updateFailed` is called.
  Future<void> install(String path, String version);
}

enum UpdateStep {
  /// Files are being transferred, which an update would interrupt.
  waiting,
  downloading,
  reconnecting,
  checking,
  installing;

  bool get canCancel => index < checking.index;
}

/// An update that the user has started. The core does the work, and this tells
/// it when.
class AppUpdate extends ChangeNotifier {
  AppUpdate({
    required this.engine,
    required this.installer,
    required this.isTransferring,
    required this.transfers,
    required this.restart,
  });

  final AppEngine engine;

  /// Null on computers.
  final PhoneInstaller? installer;

  final bool Function() isTransferring;

  /// Tells when [isTransferring] may have changed.
  final Listenable transfers;

  /// Closes the app, which is what the core's helper waits for.
  final Future<void> Function() restart;

  /// Null if none is running.
  UpdateStep? step;
  int done = 0;
  int total = 0;

  /// Why the last one failed. Empty if it did not.
  String problem = '';
  bool _cancelled = false;
  bool _disposed = false;

  void _go(UpdateStep? to) {
    step = to;
    if (!_disposed) notifyListeners();
  }

  Future<void> run(String version) async {
    if (step != null) return;
    _cancelled = false;
    problem = '';
    done = total = 0;
    try {
      await _transfersEnd();
      if (_cancelled) return;
      _go(UpdateStep.downloading);
      final path = await _download();
      if (path == null) return;
      // One may have begun meanwhile. The download is kept.
      await _transfersEnd();
      if (_cancelled) return;
      _go(UpdateStep.installing);
      final installer = this.installer;
      if (installer != null) {
        await installer.install(path, version);
      } else {
        await engine.beginUpdate();
        await restart();
      }
    } catch (e) {
      problem = '$e';
    } finally {
      _go(null);
    }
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
    if (!(step?.canCancel ?? false)) return;
    _cancelled = true;
    if (!_disposed) notifyListeners();
    await engine.cancelUpdate();
  }

  /// Android tells this after it has asked the user.
  void failed(String why) {
    problem = why;
    if (!_disposed) notifyListeners();
  }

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
