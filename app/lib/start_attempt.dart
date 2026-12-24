import 'package:flutter/foundation.dart';

/// One try at starting the app. Writes each step to the log, so that a start
/// that hangs shows where. Never logs errors in full: they can contain paths.
class StartAttempt {
  StartAttempt(this.number);

  final int number;
  final _clock = Stopwatch()..start();
  bool _abandoned = false;

  /// What it does now, in words for the user.
  String step = 'Starting';

  /// Begins a step. Throws if the user has started another attempt meanwhile,
  /// so that only the newest one goes on.
  void begin(String step) {
    if (_abandoned) throw const AbandonedStart();
    this.step = step;
    log(step);
  }

  void log(String text) => debugPrint(
    'Sharelink start $number, ${_clock.elapsedMilliseconds} ms: $text',
  );

  void abandon() {
    log('given up during: $step');
    _abandoned = true;
  }
}

class AbandonedStart implements Exception {
  const AbandonedStart();
}

/// Makes something that must exist only once, also if several attempts ask for
/// it. A failure is forgotten, so that the next attempt can try again.
class Once<T> {
  Future<T>? _made;

  Future<T> call(Future<T> Function() make) => _made ??= _keep(make);

  Future<T> _keep(Future<T> Function() make) async {
    try {
      return await make();
    } catch (_) {
      _made = null;
      rethrow;
    }
  }
}
