import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/device_info.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/theme.dart';

import 'app_test.dart' show emit, event, link, open;

/// How WCAG 2 measures contrast, from 1 to 21.
double _contrast(Color a, Color b) {
  final (first, second) = (a.computeLuminance(), b.computeLuminance());
  final (light, dark) = first > second ? (first, second) : (second, first);
  return (light + 0.05) / (dark + 0.05);
}

void main() {
  test('contrast is measured like WCAG does', () {
    expect(_contrast(Colors.black, Colors.white), closeTo(21, 0.01));
    expect(
      _contrast(const Color(0xFF777777), Colors.white),
      closeTo(4.48, 0.01),
    );
  });

  for (final brightness in Brightness.values) {
    test('the ${brightness.name} colors have enough contrast', () {
      final theme = appTheme(brightness);
      final colors = theme.colorScheme;
      final card = theme.cardTheme.color!;
      final page = theme.scaffoldBackgroundColor;
      final dialog = theme.dialogTheme.backgroundColor!;
      final online = onlineColor(colors);
      final sheet = colors.surfaceContainerLow;

      // Text needs 4.5 (level AA).
      for (final (name, front, back) in [
        for (final (where, back) in [
          ('page', page),
          ('card', card),
          ('dialog', dialog),
          ('sheet', sheet),
        ]) ...[
          ('text on a $where', colors.onSurface, back),
          ('quiet text on a $where', colors.onSurfaceVariant, back),
          ('accent on a $where', colors.primary, back),
          ('error on a $where', colors.error, back),
        ],
        ('online on a card', online, card),
        ('online on a sheet', online, sheet),
        ('primary button', colors.onPrimary, colors.primary),
        ('primary icon', colors.onPrimaryContainer, colors.primaryContainer),
        (
          'secondary icon',
          colors.onSecondaryContainer,
          colors.secondaryContainer,
        ),
        // The colors that chips have for their text.
        ('chosen chip', colors.onSecondaryContainer, colors.primaryContainer),
        ('other chip', colors.onSurfaceVariant, colors.surfaceContainerHigh),
        ('failed icon', colors.onErrorContainer, colors.errorContainer),
        (
          'offline icon',
          colors.onSurfaceVariant,
          colors.surfaceContainerHighest,
        ),
      ]) {
        expect(_contrast(front, back), greaterThanOrEqualTo(4.5), reason: name);
      }

      // Shapes that mean something need 3.
      for (final (name, front, back) in [
        ('offline dot', colors.outline, card),
        ('outlined button', colors.outline, page),
        ('primary button', colors.primary, page),
        ('primary button', colors.primary, card),
        ('progress', colors.primary, colors.surfaceContainerHighest),
        ('end of progress', colors.tertiary, colors.surfaceContainerHighest),
      ]) {
        expect(_contrast(front, back), greaterThanOrEqualTo(3), reason: name);
      }

      // Not a rule of WCAG, but a card must not melt into the page.
      expect(_contrast(card, page), greaterThanOrEqualTo(1.15));
    });

    test('the ${brightness.name} surfaces are grey', () {
      final theme = appTheme(brightness);
      final colors = theme.colorScheme;
      for (final (name, color) in [
        ('page', theme.scaffoldBackgroundColor),
        ('app bar', theme.appBarTheme.backgroundColor!),
        ('card', theme.cardTheme.color!),
        ('shadow', theme.cardTheme.shadowColor!),
        ('dialog', theme.dialogTheme.backgroundColor!),
        ('sheet', colors.surfaceContainerLow),
        ('highest', colors.surfaceContainerHighest),
        ('dim', colors.surfaceDim),
        ('bright', colors.surfaceBright),
        ('snack bar', colors.inverseSurface),
        ('second button', colors.secondaryContainer),
        ('secondary', colors.secondary),
        ('line', colors.outlineVariant),
        ('outline', colors.outline),
      ]) {
        final parts = [color.r, color.g, color.b]..sort();
        // Differences this small look like grey.
        expect(parts.last - parts.first, lessThan(0.04), reason: name);
      }
      expect(colors.surfaceTint.a, 0);
    });
  }

  testWidgets('the theme follows the system until one is chosen', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.dark;
    late AppState state;
    await open(tester, onState: (s) => state = s);
    Brightness shown() =>
        Theme.of(tester.element(find.text('Phone'))).brightness;
    expect(shown(), Brightness.dark);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(shown(), Brightness.light, reason: 'changes with the system');

    for (final (choice, expected) in [
      (Appearance.dark, Brightness.dark),
      (Appearance.system, Brightness.light),
    ]) {
      final old = state.engine.settings();
      await state.saveSettings(
        AppSettings(
          name: old.name,
          folder: old.folder,
          reduceAnimations: old.reduceAnimations,
          lanAccess: old.lanAccess,
          appearance: choice,
        ),
      );
      await tester.pumpAndSettle();
      expect(shown(), expected, reason: choice.name);
    }
  });

  testWidgets('the main actions have the accent color', (tester) async {
    await open(tester);
    for (final action in ['Send files', 'Pair a device']) {
      final button = find.ancestor(
        of: find.text(action),
        matching: find.bySubtype<FilledButton>(),
      );
      expect(button, findsOneWidget, reason: action);
      final material = tester.widget<Material>(
        find.descendant(of: button, matching: find.byType(Material)).first,
      );
      final colors = Theme.of(tester.element(button)).colorScheme;
      expect(material.color, colors.primary, reason: action);
    }
  });

  testWidgets('a device that is there differs in more than its color', (
    tester,
  ) async {
    final engine = await open(tester);
    BoxDecoration dot() =>
        tester.widget<DecoratedBox>(find.byKey(DeviceIcon.dot)).decoration
            as BoxDecoration;
    final colors = Theme.of(tester.element(find.text('Phone'))).colorScheme;
    expect(dot().color, null, reason: 'only a ring');
    await emit(
      tester,
      engine,
      event(EventKind.reachable, items: ['id1'], links: [link(Medium.wifi)]),
    );
    expect(dot().color, onlineColor(colors));
    expect(find.text('Nearby · Wi-Fi'), findsOneWidget);
  });

  testWidgets('empty lists say what to do next', (tester) async {
    const noTransfers = 'No transfers yet. Send a file to get started.';
    for (final width in [400.0, 1200.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      expect(find.text(noTransfers), findsOneWidget, reason: '$width');
    }
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    expect(find.text(noTransfers), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    // The last device was removed, and its transfers are still listed.
    final engine = await open(tester, paired: []);
    await emit(
      tester,
      engine,
      event(EventKind.started, number: 1, peer: 'Phone', text: 'a.jpg'),
    );
    expect(find.text('No devices yet. Pair a device.'), findsOneWidget);
  });
}
