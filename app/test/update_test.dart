import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/app_update.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';

import 'app_test.dart' show FakeEngine, emit, event, openTab;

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

  @override
  bool isUpdateTest() => false;
}

class _Installer implements PhoneInstaller {
  final calls = <String>[];
  bool allowed = false;
  bool allows = true;
  String? problem;

  @override
  Future<bool> mustAllow() async => !allowed;

  @override
  Future<bool> allow() async {
    calls.add('allow');
    return allowed = allows;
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
  }) async {
    quits = 0;
    engine = _Engine()
      ..known = _known(canInstall: canInstall)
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
    await openTab(tester, 'Updates and About');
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
    expect(find.text('Version 9.0.1 is available.'), findsOneWidget);
    expect(find.textContaining('SHA256SUMS'), findsNothing);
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
      expect(
        find.text('The connection was lost. Trying again…'),
        findsOneWidget,
      );
      expect(bar(tester), 0.25, reason: 'what arrived is still there');
      await tell(tester, _progress(UpdateStage.checking));
      expect(find.text('Checking the download…'), findsOneWidget);
      final cancel = find.ancestor(
        of: find.text('Cancel'),
        matching: find.byWidgetPredicate((w) => w is ButtonStyleButton),
      );
      expect(tester.widget<ButtonStyleButton>(cancel).enabled, false);
      expect(quits, 0);

      await tell(tester, _progress(UpdateStage.ready, text: '/file'));
      expect(engine.calls, ['get', 'begin update', 'stop']);
      expect(quits, 1);
    });
  }

  testWidgets('a download can be cancelled and started again', (tester) async {
    await open(tester, settings: true);
    await tap(tester, 'Update');
    await tell(tester, _progress(UpdateStage.download, done: 1, total: 2));
    await tap(tester, 'Cancel');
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
    expect(find.text('Not updated: wrong checksum.'), findsOneWidget);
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
    await tap(tester, 'Download');
    expect(engine.calls.last, 'open https://example.com/v9.0.1');

    // It can be tried again, and says nothing old then.
    await tap(tester, 'Update');
    expect(find.textContaining('Not updated'), findsNothing);
    engine.refusal = 'the helper did not start';
    await tell(tester, _progress(UpdateStage.ready));
    expect(find.text('Not updated: the helper did not start.'), findsOneWidget);
    expect(quits, 0);
  });

  testWidgets('a download that just ends is a failure', (tester) async {
    await open(tester);
    await tap(tester, 'Update');
    await engine.download!.close();
    await tester.pumpAndSettle();
    expect(find.text('Not updated: the update has stopped.'), findsOneWidget);
  });

  testWidgets('without a way to install, there is only the download', (
    tester,
  ) async {
    await open(tester, canInstall: false, settings: true);
    expect(find.text('Update'), findsNothing);
    expect(find.textContaining('Check the SHA256SUMS'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    expect(find.text('Copy install command'), findsOneWidget);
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
    const waits = 'The update waits until the transfers have ended';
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
    // The transfer has a button of that name too, below this one.
    await tester.tap(find.widgetWithText(OutlinedButton, 'Cancel').first);
    await tester.pumpAndSettle();
    expect(find.text('Update'), findsOneWidget);
    expect(engine.calls, isNot(contains('get')));
  });

  testWidgets('on Android, explains the permission first', (tester) async {
    final installer = _Installer();
    await open(tester, installer: installer);
    await tap(tester, 'Update');
    const title = 'Allow Sharelink to install its updates';
    expect(find.text(title), findsOneWidget);
    expect(installer.calls, isEmpty);
    await tap(tester, 'Not now');
    expect(installer.calls, isEmpty);
    expect(engine.calls, isEmpty);

    await tap(tester, 'Update');
    await tap(tester, 'Continue');
    expect(installer.calls, ['allow']);
    expect(engine.calls, ['get']);
    await tell(tester, _progress(UpdateStage.ready, text: '/a.part'));
    expect(installer.calls, ['allow', 'install /a.part 9.0.1']);
    expect(engine.calls, ['get'], reason: 'Android closes the app');
    expect(quits, 0);

    // The user says no to Android.
    state.update.failed('it was cancelled');
    await tester.pumpAndSettle();
    expect(find.text('Not updated: it was cancelled.'), findsOneWidget);

    // The next time, there is nothing to allow.
    installer.problem = 'signed with another key';
    await tap(tester, 'Update');
    expect(find.text(title), findsNothing);
    await tell(tester, _progress(UpdateStage.ready, text: '/a.part'));
    expect(find.text('Not updated: signed with another key.'), findsOneWidget);
  });

  testWidgets('without the permission, nothing is downloaded', (tester) async {
    final installer = _Installer()..allows = false;
    await open(tester, installer: installer);
    await tap(tester, 'Update');
    await tap(tester, 'Continue');
    expect(find.textContaining('may not install updates'), findsOneWidget);
    expect(engine.calls, isEmpty);
    expect(find.text('Download'), findsOneWidget);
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
    await tap(tester, 'Continue');
    await tell(tester, _progress(UpdateStage.download, done: 1, total: 3));
    expect(tester.takeException(), isNull);
  });
}
