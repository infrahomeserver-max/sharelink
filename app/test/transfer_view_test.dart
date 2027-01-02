// Transfers as cards or as a table, and the tabs of the main screen.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/history_screen.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/theme.dart';
import 'package:sharelink_app/transfer_table.dart';
import 'package:sharelink_app/transfer_tile.dart';

import 'app_test.dart'
    show FakeEngine, emit, ended, event, open, openSettings, openTab;

const _phone = Size(360, 740);
const _computer = Size(1280, 800);
const _columns = [
  'Name',
  'Device',
  'Direction',
  'Size',
  'Progress',
  'Speed',
  'Status',
];

Future<FakeEngine> _open(
  WidgetTester tester,
  Size size, {
  bool table = false,
  double textScale = 1,
  DateTime Function() now = DateTime.now,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  late AppState state;
  final engine = await open(tester, now: now, onState: (s) => state = s);
  if (table) state.transferView.value = TransferView.table;
  await tester.pumpAndSettle();
  return engine;
}

Future<void> _start(
  WidgetTester tester,
  FakeEngine engine,
  int number,
  String name, {
  bool incoming = false,
}) => emit(
  tester,
  engine,
  event(
    EventKind.started,
    number: number,
    peer: 'Phone',
    text: name,
    bytes: 4000000,
    incoming: incoming,
  ),
);

void main() {
  testWidgets('the choice is saved and used at once', (tester) async {
    final engine = await _open(tester, _computer);
    await _start(tester, engine, 1, 'a.jpg');
    expect(find.byType(TransferTile), findsOneWidget, reason: 'the default');

    for (final (choice, saved) in [('Table', ' table'), ('Cards', '')]) {
      await openSettings(tester, 'Look');
      await tester.tap(find.widgetWithText(ChoiceChip, choice));
      await tester.pumpAndSettle();
      expect(engine.calls.last, 'settings Desk /in false$saved');
      await tester.pageBack();
      await tester.pumpAndSettle();
      final table = choice == 'Table';
      expect(find.byType(TransferTable), table ? findsOneWidget : findsNothing);
      expect(find.byType(TransferTile), table ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('a computer shows every column', (tester) async {
    var now = DateTime(2026);
    final engine = await _open(
      tester,
      _computer,
      table: true,
      now: () => now = now.add(const Duration(seconds: 2)),
    );
    await _start(tester, engine, 1, 'film.mkv', incoming: true);
    for (final bytes in [1000000, 2000000]) {
      await emit(
        tester,
        engine,
        event(EventKind.progress, number: 1, bytes: bytes),
      );
      await tester.pumpAndSettle();
    }
    final table = find.byType(TransferTable);
    Finder inTable(String text) =>
        find.descendant(of: table, matching: find.text(text));
    var last = 0.0;
    for (final column in _columns) {
      final left = tester.getTopLeft(inTable(column)).dx;
      expect(left, greaterThan(last), reason: column);
      last = left;
    }
    for (final text in [
      'film.mkv',
      'Phone',
      'Incoming',
      '4.0 MB',
      '50.00%',
      'Receiving',
    ]) {
      expect(inTable(text), findsOneWidget, reason: text);
    }
    expect(
      find.descendant(of: table, matching: find.textContaining('B/s')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: table, matching: find.byType(SingleChildScrollView)),
      findsNothing,
      reason: 'nothing to scroll sideways',
    );
  });

  for (final size in [_phone, _computer]) {
    testWidgets('the table has the buttons of the cards on $size', (
      tester,
    ) async {
      final engine = await _open(tester, size, table: true);
      if (size == _phone) await openTab(tester, 'Transfers');
      await _start(tester, engine, 1, 'a.jpg');
      Future<void> tap(String tooltip) async {
        expect(find.byTooltip(tooltip).hitTestable(), findsOneWidget);
        await tester.tap(find.byTooltip(tooltip));
        await tester.pump();
      }

      engine.calls.clear();
      await tap('Pause a.jpg');
      await emit(
        tester,
        engine,
        event(EventKind.paused, number: 1, canResume: true),
      );
      expect(find.textContaining('Paused'), findsOneWidget);
      await tap('Continue a.jpg');
      await tap('Cancel a.jpg');
      expect(engine.calls, ['pause 1', 'resume 1', 'cancel 1']);

      await emit(
        tester,
        engine,
        event(EventKind.failed, number: 1, text: 'the disk is full'),
      );
      expect(find.text('Stopped: the disk is full'), findsOneWidget);

      await _start(tester, engine, 2, 'b.jpg', incoming: true);
      await emit(
        tester,
        engine,
        event(EventKind.finished, number: 2, items: ['/in/b.jpg']),
      );
      expect(find.textContaining('Received'), findsOneWidget);
      await tap('Show in folder');
      expect(engine.calls.last, 'show /in/b.jpg');
    });
  }

  testWidgets('a phone keeps what its columns leave out', (tester) async {
    final engine = await _open(tester, _phone, table: true);
    await openTab(tester, 'Transfers');
    await _start(tester, engine, 1, 'a.jpg');
    for (final (column, shown) in [
      ('Name', true),
      ('Progress', true),
      ('Device', false),
      ('Direction', false),
    ]) {
      expect(find.text(column), shown ? findsOneWidget : findsNothing);
    }
    expect(find.text('Sending · To Phone · 4.0 MB'), findsOneWidget);
  });

  for (final size in [
    _phone,
    _computer,
    const Size(300, 240),
    const Size(839, 420),
    const Size(840, 420),
  ]) {
    for (final table in [false, true]) {
      for (final textScale in [1.0, 2.0, 3.0]) {
        final view = table ? 'table' : 'cards';
        testWidgets('the $view fit $size with text x$textScale', (
          tester,
        ) async {
          final engine = await _open(
            tester,
            size,
            table: table,
            textScale: textScale,
          );
          await _start(tester, engine, 1, 'x' * 80);
          await _start(tester, engine, 2, 'b.jpg', incoming: true);
          await emit(
            tester,
            engine,
            event(EventKind.failed, number: 2, text: 'the disk is full'),
          );
          await tester.pumpAndSettle();
          // Anything that does not fit fails the test by itself.
          if (size.width < Sizes.wideWindow) {
            await openTab(tester, 'Transfers');
          }
          final cancel = find.byTooltip('Cancel ${'x' * 80}');
          await tester.scrollUntilVisible(
            cancel,
            50,
            scrollable: find
                .descendant(
                  of: find.byType(ListView).last,
                  matching: find.byType(Scrollable),
                )
                .first,
          );
          // Also in a table that is wider than the window.
          await tester.ensureVisible(cancel);
          await tester.pumpAndSettle();
          expect(cancel.hitTestable(), findsOneWidget);
          await tester.tap(find.byTooltip('History'));
          await tester.pumpAndSettle();
        });
      }
    }
  }

  testWidgets('a phone has two tabs, and a computer two panes', (tester) async {
    final engine = await _open(tester, _phone);
    engine.ended = [ended('old.jpg', time: DateTime(2026, 12, 20))];
    expect(find.byType(Tab), findsNWidgets(2));
    expect(find.text('Pair a device'), findsOneWidget);
    expect(find.text('Clear finished'), findsNothing);
    await openTab(tester, 'Transfers');
    expect(find.text('Clear finished'), findsNothing, reason: 'nothing to');
    await _start(tester, engine, 1, 'a.jpg');
    await emit(tester, engine, event(EventKind.finished, number: 1));
    await tester.pumpAndSettle();
    expect(find.text('Clear finished'), findsOneWidget);
    expect(find.text('Pair a device'), findsNothing);

    tester.view.physicalSize = _computer;
    await tester.pumpAndSettle();
    expect(find.byType(Tab), findsNothing);
    expect(find.text('Pair a device'), findsOneWidget);
    expect(find.text('Clear finished'), findsOneWidget);

    // The history is behind its icon on both.
    for (final size in [_phone, _computer]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('History'));
      await tester.pumpAndSettle();
      expect(find.byType(HistoryScreen), findsOneWidget);
      expect(find.text('old.jpg'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the tab says how many transfers are active', (tester) async {
    final semantics = tester.ensureSemantics();
    final engine = await _open(tester, _phone);
    final badge = find.byType(Badge);
    final count = find.descendant(
      of: find.widgetWithText(Tab, 'Transfers'),
      matching: badge,
    );
    expect(count, findsNothing);
    await _start(tester, engine, 1, 'a.jpg');
    await _start(tester, engine, 2, 'b.jpg');
    expect(find.descendant(of: count, matching: find.text('2')), findsOne);
    expect(find.bySemanticsLabel(RegExp('2 active')), findsOne);
    for (final number in [1, 2]) {
      await emit(tester, engine, event(EventKind.finished, number: number));
    }
    expect(count, findsNothing);
    semantics.dispose();
  });

  testWidgets('the same tab is open after a phone was held sideways', (
    tester,
  ) async {
    final engine = await _open(tester, const Size(411, 860));
    await _start(tester, engine, 1, 'a.jpg');
    await openTab(tester, 'Transfers');
    for (final (size, tabs) in [
      (const Size(860, 411), findsNothing),
      (const Size(411, 860), findsNWidgets(2)),
    ]) {
      tester.view.physicalSize = size;
      await tester.pumpAndSettle();
      expect(find.byType(Tab), tabs);
      expect(find.text('a.jpg'), findsOneWidget, reason: '$size');
    }
  });

  // scripts/android-smoke.sh finds the tab in this way too.
  testWidgets('a screen reader gets to a paused transfer through its tab', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final engine = await _open(tester, const Size(320, 640));
    await _start(tester, engine, 1, 'a.jpg');
    await emit(tester, engine, event(EventKind.paused, number: 1));
    expect(find.text('Paused'), findsNothing);
    final tab = tester.getSemantics(find.widgetWithText(Tab, 'Transfers'));
    expect(tab.label, startsWith('Transfers'));
    expect(tab, isSemantics(hasTapAction: true));
    tester.semantics.tap(find.semantics.byLabel(RegExp('^Transfers')));
    await tester.pumpAndSettle();
    expect(find.text('Paused'), findsOneWidget);
    // As one word in what the phone's screen reader gets.
    expect(find.bySemanticsLabel(RegExp('Paused')), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an open history gets what ends meanwhile', (tester) async {
    final engine = await _open(tester, _phone);
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    await _start(tester, engine, 1, 'a.jpg');
    engine.ended = [ended('a.jpg', time: DateTime(2026, 12, 20))];
    await emit(tester, engine, event(EventKind.finished, number: 1));
    await tester.pumpAndSettle();
    expect(find.text('a.jpg'), findsOneWidget);
  });

  testWidgets('without devices, a phone shows the welcome and the history', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = _phone;
    addTearDown(tester.view.reset);
    await open(tester, paired: []);
    expect(find.text('Pair your first device'), findsOneWidget);
    expect(find.byType(Tab), findsNothing);
    expect(find.byTooltip('History'), findsOneWidget);
  });
}
