import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/settings_dialog.dart';

import 'app_test.dart' show FakeEngine, open;

/// Desktop windows and phones, down to sizes that nobody should have to use.
const _sizes = {
  'the default window': Size(1280, 720),
  'a small window': Size(480, 420),
  'a tiny window': Size(300, 240),
  'a flat window': Size(900, 200),
  'a phone': Size(360, 740),
  'a small phone': Size(320, 568),
  'a phone on its side': Size(740, 360),
};

final _dialog = find.byType(SettingsDialog);
final _cancel = find.widgetWithText(TextButton, 'Cancel');
final _save = find.widgetWithText(FilledButton, 'Save');
final _scrolling = find
    .descendant(of: _dialog, matching: find.byType(SingleChildScrollView))
    .first;

Future<FakeEngine> _openSettings(
  WidgetTester tester,
  Size size,
  double textScale, {
  double keyboard = 0,
}) async {
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  // The main screen is not tested here, so it gets the space it needs.
  tester.view.physicalSize = const Size(1280, 720);
  final engine = await open(tester);
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  tester.view.physicalSize = size;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
  await tester.pumpAndSettle();
  return engine;
}

/// Both buttons are on the screen, can be tapped, and have nothing on them.
void _checkButtons(WidgetTester tester, Size size, {double keyboard = 0}) {
  final screen = Offset.zero & Size(size.width, size.height - keyboard);
  final list = tester.getRect(_scrolling);
  for (final button in [_cancel, _save]) {
    final rect = tester.getRect(button);
    expect(screen.contains(rect.topLeft), true, reason: '$rect in $screen');
    expect(screen.contains(rect.bottomRight), true, reason: '$rect in $screen');
    expect(button.hitTestable(), findsOneWidget);
    // Not even touching: a row that is cut off would look like it overlaps.
    expect(rect.top - list.bottom, greaterThanOrEqualTo(4));
  }
  expect(tester.getRect(_cancel).overlaps(tester.getRect(_save)), false);
}

void main() {
  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    for (final textScale in [1.0, 2.0, 3.0]) {
      testWidgets(
        'Settings fit $name with text x$textScale',
        (tester) async {
          final engine = await _openSettings(tester, size, textScale);
          // Anything that does not fit fails the test by itself.
          _checkButtons(tester, size);

          // Every row can be reached above the buttons.
          for (final row in [
            'System',
            'Light',
            'Dark',
            'Reduce animations',
            'Diagnostics',
            'About',
          ]) {
            // In the middle, since huge text can be higher than the list.
            await Scrollable.ensureVisible(
              tester.element(find.text(row)),
              alignment: 0.5,
            );
            await tester.pumpAndSettle();
            expect(find.text(row).hitTestable(), findsOneWidget, reason: row);
            _checkButtons(tester, size);
          }

          await tester.tap(_save);
          await tester.pumpAndSettle();
          expect(_dialog, findsNothing);
          expect(engine.calls, ['settings Desk /in false']);
        },
        // Computers have a page instead, see settings_page_test.dart.
        variant: TargetPlatformVariant.only(TargetPlatform.android),
      );
    }
  }

  testWidgets('a theme counts once it is saved', (tester) async {
    final engine = await _openSettings(tester, const Size(360, 740), 1);
    Brightness shown() =>
        Theme.of(tester.element(find.text('Devices'))).brightness;
    await tester.ensureVisible(find.text('Dark'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(shown(), Brightness.light);
    expect(engine.calls, isEmpty);
    await tester.tap(_save);
    await tester.pumpAndSettle();
    expect(engine.calls, ['settings Desk /in false dark']);
    expect(shown(), Brightness.dark);
  });

  testWidgets('Settings leave room for the keyboard of a phone', (
    tester,
  ) async {
    for (final (size, keyboard) in [
      (const Size(360, 740), 300.0),
      (const Size(740, 360), 200.0),
    ]) {
      final engine = await _openSettings(tester, size, 1.3, keyboard: keyboard);
      _checkButtons(tester, size, keyboard: keyboard);
      await tester.tap(_cancel);
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);
      expect(engine.calls, isEmpty);
    }
  });
}
