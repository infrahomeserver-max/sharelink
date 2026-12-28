// The settings on computers, which are a page of the main window.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/settings_dialog.dart';
import 'package:sharelink_app/settings_page.dart';

import 'app_test.dart' show FakeEngine, open;

const _sizes = {
  'the default window': Size(1280, 720),
  'a small window': Size(480, 420),
  'a tiny window': Size(300, 240),
  'a flat window': Size(900, 200),
  'a large window': Size(2560, 1440),
};

const _sections = ['General', 'Network and LAN', 'Updates', 'Storage', 'About'];

const _rows = [
  'Name of this device',
  'Theme',
  'System',
  'Light',
  'Dark',
  'Reduce animations',
  'Connect by address',
  'Diagnostics',
  'Check now',
  'Check for updates automatically',
  'Choose another folder',
  'Copy version info',
  'Source code',
];

const _computers = TargetPlatformVariant({
  TargetPlatform.linux,
  TargetPlatform.windows,
  TargetPlatform.macOS,
});

const _linux = TargetPlatformVariant({TargetPlatform.linux});

Future<FakeEngine> _open(
  WidgetTester tester, {
  Size size = const Size(1280, 720),
  double textScale = 1,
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
  await tester.pumpAndSettle();
  return engine;
}

Future<void> _show(WidgetTester tester, String text) async {
  // In the middle, since huge text can be higher than the window.
  await Scrollable.ensureVisible(
    tester.element(find.text(text)),
    alignment: 0.5,
  );
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String text) async {
  await _show(tester, text);
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('computers have a page for the settings', (tester) async {
    await _open(tester);
    expect(find.byType(SettingsPage), findsOneWidget);
    expect(find.byType(Dialog), findsNothing);
    expect(find.text('Save'), findsNothing);
    var last = 0.0;
    for (final section in _sections) {
      final top = tester.getTopLeft(find.text(section)).dy;
      expect(top, greaterThan(last), reason: 'the order of $section');
      last = top;
    }
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsNothing);
    expect(find.text('Devices'), findsOneWidget);
  }, variant: _computers);

  testWidgets('a screen reader reads titles and rows by themselves', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);
    for (final title in ['General', 'Network and LAN', 'Storage']) {
      expect(tester.getSemantics(find.text(title)).label, title);
    }
    semantics.dispose();
  }, variant: _linux);

  testWidgets('Android keeps the dialog', (tester) async {
    await _open(tester);
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byType(SettingsPage), findsNothing);
  });

  for (final MapEntry(key: name, value: size) in _sizes.entries) {
    for (final textScale in [1.0, 2.0, 3.0]) {
      testWidgets('the settings page fits $name with text x$textScale', (
        tester,
      ) async {
        await _open(tester, size: size, textScale: textScale);
        // Anything that does not fit fails the test by itself.
        for (final row in [..._sections, ..._rows]) {
          await _show(tester, row);
          expect(find.text(row).hitTestable(), findsOneWidget, reason: row);
        }
        expect(find.byType(BackButton).hitTestable(), findsOneWidget);
        final card = tester.getRect(find.byType(Card).first);
        expect(card.width, lessThanOrEqualTo(640));
        expect(card.center.dx, closeTo(size.width / 2, 1));
      }, variant: _linux);
    }
  }

  testWidgets('each change on the page is saved at once', (tester) async {
    final engine = await _open(tester);
    await _tap(tester, 'Reduce animations');
    expect(engine.calls, ['settings Desk /in true']);
    await _tap(tester, 'Choose another folder');
    expect(engine.calls.last, 'settings Desk /new true');
    expect(find.text('/new'), findsOneWidget);
    await _tap(tester, 'Connect by address');
    expect(engine.calls.last, 'settings Desk /new true lan');
    expect(find.textContaining('choose Save'), findsNothing);
    expect(find.textContaining('after a restart'), findsOneWidget);
    await _tap(tester, 'Check for updates automatically');
    expect(engine.calls.last, 'automatic updates false');
    expect(engine.calls, hasLength(4));
  }, variant: _linux);

  testWidgets('a theme is used and saved at once', (tester) async {
    final engine = await _open(tester);
    Brightness shown() =>
        Theme.of(tester.element(find.byType(SettingsPage))).brightness;
    for (final (choice, saved, brightness) in [
      ('Dark', ' dark', Brightness.dark),
      ('Light', ' light', Brightness.light),
      ('System', '', Brightness.light),
    ]) {
      await _tap(tester, choice);
      expect(engine.calls.last, 'settings Desk /in false$saved');
      expect(shown(), brightness, reason: choice);
      final chip = find.widgetWithText(ChoiceChip, choice);
      expect(tester.widget<ChoiceChip>(chip).selected, true);
    }
    expect(engine.calls, hasLength(3));
  }, variant: _linux);

  testWidgets('a new name is saved with Enter, or when leaving it', (
    tester,
  ) async {
    final engine = await _open(tester);
    final field = find.byType(TextField);
    await tester.enterText(field, 'Office ');
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty, reason: 'not with every letter');
    // A switch must not save half a name.
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(engine.calls, ['settings Office /in false']);

    await tester.enterText(field, 'Desk 2');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(engine.calls.skip(1), ['settings Desk 2 /in false']);
  }, variant: _linux);

  testWidgets('says why something could not be saved', (tester) async {
    final engine = await _open(tester);
    engine.settingsProblem = 'the disk is full';
    await _tap(tester, 'Reduce animations');
    expect(find.textContaining('the disk is full'), findsOneWidget);
    final row = find.widgetWithText(SwitchListTile, 'Reduce animations');
    expect(
      tester.widget<SwitchListTile>(row).value,
      false,
      reason: 'it shows what is in use',
    );
    engine.settingsProblem = '';
    await _tap(tester, 'Reduce animations');
    expect(find.textContaining('the disk is full'), findsNothing);
    expect(tester.widget<SwitchListTile>(row).value, true);
  }, variant: _linux);
}
