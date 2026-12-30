// The settings, which are the same page on every system.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/settings_page.dart';

import 'app_test.dart' show FakeEngine, open;

/// Desktop windows and phones, down to sizes that nobody should have to use.
const _sizes = {
  'the default window': Size(1280, 720),
  'a small window': Size(480, 420),
  'a tiny window': Size(300, 240),
  'a flat window': Size(900, 200),
  'a large window': Size(2560, 1440),
  'a phone': Size(360, 740),
  'a small phone': Size(320, 568),
  'a phone on its side': Size(740, 360),
};

const _sections = [
  'Device',
  'Receiving',
  'Network',
  'Appearance',
  'Updates',
  'About',
];

const _automatic = 'Check automatically, once a day at most';

const _rows = [
  'Name of this device',
  'Choose another folder',
  'Connect by address',
  'Diagnostics',
  'Theme',
  'System',
  'Light',
  'Dark',
  'Reduce animations',
  'Check for updates',
  _automatic,
  'Copy version info',
];

/// The systems that Sharelink runs on.
const _systems = TargetPlatformVariant({
  TargetPlatform.linux,
  TargetPlatform.windows,
  TargetPlatform.macOS,
  TargetPlatform.android,
});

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
  testWidgets('every system has the same page for the settings', (
    tester,
  ) async {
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
  }, variant: _systems);

  testWidgets('a screen reader reads titles and rows by themselves', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _open(tester);
    for (final title in _sections) {
      expect(tester.getSemantics(find.text(title)).label, title);
    }
    semantics.dispose();
  }, variant: _systems);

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
      });
    }
  }

  for (final (size, keyboard) in [
    (const Size(360, 740), 300.0),
    (const Size(740, 360), 200.0),
  ]) {
    testWidgets('a keyboard leaves the name in sight on $size', (tester) async {
      await _open(tester, size: size, textScale: 1.3);
      await tester.tap(find.byType(TextField));
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      final name = find.descendant(
        of: find.byType(TextField),
        matching: find.byType(EditableText),
      );
      final field = tester.getRect(name);
      expect(field.bottom, lessThanOrEqualTo(size.height - keyboard));
      expect(field.top, greaterThanOrEqualTo(0));
      expect(name.hitTestable(), findsOneWidget);
    });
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
    expect(find.textContaining('after a restart'), findsOneWidget);
    await _tap(tester, _automatic);
    expect(engine.calls.last, 'automatic updates false');
    expect(engine.calls, hasLength(4));
  }, variant: _systems);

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
  });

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
  }, variant: _systems);

  testWidgets('a new name is saved when the app is hidden', (tester) async {
    final engine = await _open(tester);
    await tester.enterText(find.byType(TextField), 'Office');
    await tester.pumpAndSettle();
    // Android can end the app from here on.
    [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ].forEach(tester.binding.handleAppLifecycleStateChanged);
    await tester.pump();
    expect(engine.calls, ['settings Office /in false']);
    [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ].forEach(tester.binding.handleAppLifecycleStateChanged);
    await tester.pumpAndSettle();
    expect(engine.calls.where((c) => c.startsWith('settings')), hasLength(1));
  });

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
  });

  testWidgets('About has the version and nothing else', (tester) async {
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
    await _open(tester);
    const version = 'Sharelink 0.1.1 (build 1234567)';
    expect(find.text(version), findsOneWidget);
    expect(find.textContaining('Apache'), findsNothing);
    expect(find.text('Source code'), findsNothing);
    await _tap(tester, 'Copy version info');
    expect(copied, startsWith('$version\n'));
    expect(find.text('Copied'), findsOneWidget);
  });
}
