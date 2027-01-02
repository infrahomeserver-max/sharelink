import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/app_update.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/notice.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';

import 'app_test.dart' show FakeEngine, emit, event;

const _command = 'install it';

Updates _known({required bool canInstall}) => Updates(
  automatic: false,
  told: true,
  newer: '9.0.1',
  page: 'https://example.com/v9.0.1',
  canInstall: canInstall,
  installCommand: _command,
);

UpdateProgress _progress(
  UpdateStage stage, {
  int done = 0,
  int total = 0,
  String text = '',
}) => UpdateProgress(stage: stage, done: done, total: total, text: text);

class _Engine extends FakeEngine {
  StreamController<UpdateProgress>? download;
  String? refusal;
  String failedBefore = '';

  @override
  Stream<UpdateProgress> getUpdate() {
    calls.add('get');
    return (download = StreamController()).stream;
  }

  @override
  Future<void> cancelUpdate() async {
    calls.add('cancel update');
    download?.add(_progress(UpdateStage.cancelled));
    unawaited(download?.close());
  }

  @override
  Future<void> beginUpdate() async {
    calls.add('begin update');
    if (refusal case final refusal?) throw refusal;
  }

  @override
  Future<String> startedWell() async => failedBefore;

  bool updateTest = false;

  @override
  bool isUpdateTest() => updateTest;
}

class _Installer implements PhoneInstaller {
  final calls = <String>[];
  bool allowed = false;
  bool allows = true;
  String? problem;

  /// What was being updated when Android closed the app.
  String meanwhile = '';

  @override
  Future<bool> mustAllow() async => !allowed;

  @override
  Future<bool> allow(String version) async {
    calls.add('allow $version');
    return allowed = allows;
  }

  @override
  Future<String> allowedMeanwhile() async {
    final version = meanwhile;
    meanwhile = '';
    return version;
  }

  @override
  Future<void> install(String path, String version) async {
    calls.add('install $path $version');
    if (problem case final problem?) throw problem;
  }
}

void main() {
  late _Engine engine;
  late AppState state;
  var quits = 0;

  Future<void> open(
    WidgetTester tester, {
    bool canInstall = true,
    PhoneInstaller? installer,
    bool settings = false,
    String failedBefore = '',
    bool updateTest = false,
  }) async {
    quits = 0;
    engine = _Engine()
      ..known = _known(canInstall: canInstall)
      ..updateTest = updateTest
      ..failedBefore = failedBefore;
    state = AppState(engine, installer: installer, quit: () => quits++);
    addTearDown(state.dispose);
    await state.refreshDevices();
    await state.startedWell();
    await tester.pumpWidget(SharelinkApp(state: state));
    await tester.pump();
    if (!settings) return;
    await tester.tap(find.byTooltip('Settings, new version available'));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    final button = find.text(text).last;
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  Future<void> tell(WidgetTester tester, UpdateProgress progress) async {
    engine.download!.add(progress);
    // The core's last word.
    if (progress.stage.index >= UpdateStage.ready.index) {
      unawaited(engine.download!.close());
    }
    await tester.pumpAndSettle();
  }

  double? bar(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value;

  testWidgets('nothing is downloaded without a tap', (tester) async {
    await open(tester);
    await tester.pump(const Duration(days: 2));
    expect(engine.calls, isEmpty);
    expect(find.text('Version 9.0.1 is available'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
  });

  testWidgets('a notice is one slim line on a phone', (tester) async {
    // The letters of the test font are twice as wide as those of a phone.
    tester.view.physicalSize = const Size(720, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester, installer: _Installer());
    double height() => tester.getSize(find.byType(NoticeLine)).height;
    expect(height(), lessThanOrEqualTo(60));
    await tap(tester, 'Update');
    await tell(
      tester,
      _progress(UpdateStage.download, done: 5000000, total: 20000000),
    );
    expect(height(), lessThanOrEqualTo(64));
  });

  for (final settings in [false, true]) {
    final where = settings ? 'Settings' : 'the main screen';
    testWidgets('updates from $where and closes the app', (tester) async {
      await open(tester, settings: settings);
      await tap(tester, 'Update');
      expect(engine.calls, ['get']);
      expect(find.text('Starting the download…'), findsOneWidget);
      expect(find.text('Update'), findsNothing);

      await tell(
        tester,
        _progress(UpdateStage.download, done: 5000000, total: 20000000),
      );
      expect(find.text('Downloading 5.0 MB of 20 MB'), findsOneWidget);
      expect(bar(tester), 0.25);
      await tell(tester, _progress(UpdateStage.waiting));
      expect(find.text('Connection lost. Trying again…'), findsOneWidget);
      expect(bar(tester), 0.25, reason: 'what arrived is still there');
      expect(find.byTooltip('Cancel the update'), findsOneWidget);
      await tell(tester, _progress(UpdateStage.checking));
      expect(find.text('Checking the download…'), findsOneWidget);
      expect(find.byTooltip('Cancel the update'), findsNothing);

      // The user says when.
      await tell(tester, _progress(UpdateStage.ready, text: '/file'));
      expect(find.text('Version 9.0.1 is ready'), findsOneWidget);
      expect(engine.calls, ['get']);
      expect(quits, 0);
      await tap(tester, 'Restart');
      expect(engine.calls, ['get', 'begin update', 'stop']);
      expect(quits, 1);
    });
  }

  testWidgets('the restart can wait', (tester) async {
    await open(tester);
    await tap(tester, 'Update');
    await tell(tester, _progress(UpdateStage.ready, text: '/file'));
    await tester.tap(find.byTooltip('Later'));
    await tester.pumpAndSettle();
    expect(find.byType(NoticeLine), findsNothing);
    expect(engine.calls, ['get']);
    expect(quits, 0);
    // It is still in Settings.
    await tester.tap(find.byTooltip('Settings, new version available'));
    await tester.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
  });

  // For scripts/ci-update-test.sh, where nobody can tap.
  testWidgets('a test build updates and restarts by itself', (tester) async {
    await open(tester, updateTest: true);
    expect(engine.calls, ['get']);
    await tell(tester, _progress(UpdateStage.ready, text: '/file'));
    expect(engine.calls, ['get', 'begin update', 'stop']);
    expect(quits, 1);
  });

  testWidgets('a download can be cancelled and started again', (tester) async {
    await open(tester, settings: true);
    await tap(tester, 'Update');
    await tell(tester, _progress(UpdateStage.download, done: 1, total: 2));
    await tester.tap(find.byTooltip('Cancel the update'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['get', 'cancel update']);
    expect(find.textContaining('Not updated'), findsNothing);
    await tap(tester, 'Update');
    expect(engine.calls, ['get', 'cancel update', 'get']);
    expect(quits, 0);
  });

  testWidgets('after a failure, the app stays and offers other ways', (
    tester,
  ) async {
    await open(tester, settings: true);
    expect(find.text('Copy install command'), findsNothing);
    await tap(tester, 'Update');
    await tell(tester, _progress(UpdateStage.failed, text: 'wrong checksum'));
    expect(find.text('Not updated: wrong checksum'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    expect(engine.calls, ['get']);
    expect(quits, 0);

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await tap(tester, 'Copy install command');
    expect(copied, _command);

    // It can be tried again, and says nothing old then.
    await tap(tester, 'Try again');
    expect(find.textContaining('Not updated'), findsNothing);
    engine.refusal = 'the helper did not start';
    await tell(tester, _progress(UpdateStage.ready));
    await tap(tester, 'Restart');
    expect(find.text('Not updated: the helper did not start'), findsOneWidget);
    expect(quits, 0);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Not updated'), findsNothing);
    expect(find.text('Update'), findsOneWidget);
  });

  testWidgets('a download that just ends is a failure', (tester) async {
    await open(tester);
    await tap(tester, 'Update');
    await engine.download!.close();
    await tester.pumpAndSettle();
    expect(find.text('Not updated: the update has stopped'), findsOneWidget);
  });

  testWidgets('without a way to install, there is only the download', (
    tester,
  ) async {
    await open(tester, canInstall: false, settings: true);
    expect(find.text('Update'), findsNothing);
    expect(find.text('Copy install command'), findsOneWidget);
    await tap(tester, 'Download');
    expect(engine.calls, ['open https://example.com/v9.0.1']);
  });

  testWidgets('waits until the transfers have ended', (tester) async {
    await open(tester);
    AppEvent started(int number) => event(
      EventKind.started,
      number: number,
      peer: 'Phone',
      items: ['id1'],
      bytes: 100,
    );
    await emit(tester, engine, started(1));
    await tap(tester, 'Update');
    const waits = 'The update waits for the transfers to end';
    expect(find.text(waits), findsOneWidget);
    expect(engine.calls, isEmpty);
    await emit(tester, engine, event(EventKind.progress, number: 1, bytes: 50));
    expect(engine.calls, isEmpty);
    await emit(tester, engine, event(EventKind.finished, number: 1));
    await tester.pump();
    expect(engine.calls, ['get']);

    // One that begins during the download holds up the restart.
    await emit(tester, engine, started(2));
    await tell(tester, _progress(UpdateStage.ready));
    await tap(tester, 'Restart');
    expect(find.text(waits), findsOneWidget);
    expect(engine.calls, ['get']);
    // One that is paused goes on after the next start.
    await emit(tester, engine, event(EventKind.paused, number: 2));
    await tester.pumpAndSettle();
    expect(engine.calls, ['get', 'begin update', 'stop']);
    expect(quits, 1);
  });

  testWidgets('can be cancelled while it waits', (tester) async {
    await open(tester);
    await emit(
      tester,
      engine,
      event(EventKind.started, number: 1, items: ['id1'], bytes: 100),
    );
    await tap(tester, 'Update');
    await tester.tap(find.byTooltip('Cancel the update'));
    await tester.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    expect(engine.calls, isNot(contains('get')));
  });

  testWidgets('on Android, one tap leads to the permission and on', (
    tester,
  ) async {
    final installer = _Installer();
    await open(tester, installer: installer);
    await tap(tester, 'Update');
    expect(find.byType(AlertDialog), findsNothing);
    expect(installer.calls, ['allow 9.0.1']);
    expect(engine.calls, ['get']);
    await tell(tester, _progress(UpdateStage.ready, text: '/a.part'));
    expect(installer.calls, ['allow 9.0.1', 'install /a.part 9.0.1']);
    expect(engine.calls, ['get'], reason: 'Android closes the app');
    expect(quits, 0);

    // The user says no to Android.
    state.update.failed('it was cancelled');
    await tester.pumpAndSettle();
    expect(find.text('Not updated: it was cancelled'), findsOneWidget);

    // The next time, there is nothing to allow.
    installer.problem = 'signed with another key';
    installer.calls.clear();
    await tap(tester, 'Try again');
    await tell(tester, _progress(UpdateStage.ready, text: '/a.part'));
    expect(installer.calls, ['install /a.part 9.0.1']);
    expect(find.text('Not updated: signed with another key'), findsOneWidget);
  });

  testWidgets('on Android, goes on if the app was closed meanwhile', (
    tester,
  ) async {
    await open(
      tester,
      installer: _Installer()
        ..allowed = true
        ..meanwhile = '9.0.1',
    );
    expect(engine.calls, ['get']);
    expect(find.text('Starting the download…'), findsOneWidget);
  });

  testWidgets('a tap on an older version does not count any more', (
    tester,
  ) async {
    await open(
      tester,
      installer: _Installer()
        ..allowed = true
        ..meanwhile = '9.0.0',
    );
    expect(engine.calls, isEmpty);
    expect(find.text('Update'), findsOneWidget);
  });

  testWidgets('without the permission, nothing is downloaded', (tester) async {
    final installer = _Installer()..allows = false;
    await open(tester, installer: installer);
    await tap(tester, 'Update');
    expect(
      find.text('Not updated: Sharelink may not install updates'),
      findsOneWidget,
    );
    expect(engine.calls, isEmpty);
    installer.allows = true;
    await tap(tester, 'Try again');
    expect(installer.calls, ['allow 9.0.1', 'allow 9.0.1']);
    expect(engine.calls, ['get']);
  });

  testWidgets('tells after the start that the last update failed', (
    tester,
  ) async {
    await open(tester, failedBefore: 'the new version did not start');
    expect(
      find.textContaining('not installed: the new version did not start.'),
      findsOneWidget,
    );
  });

  testWidgets('fits a small screen with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await open(tester, settings: true, installer: _Installer());
    await tap(tester, 'Update');
    expect(tester.takeException(), isNull);
    await tell(tester, _progress(UpdateStage.download, done: 1, total: 3));
    expect(tester.takeException(), isNull);
  });
}
