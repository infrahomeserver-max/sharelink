import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/device_info.dart';
import 'package:sharelink_app/history_screen.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/start_problem.dart';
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
      // A card lets the glow behind it through, so text on it can have any of
      // these backgrounds.
      final pages = backdropColors(brightness);
      final cards = [
        for (final page in pages)
          Color.alphaBlend(theme.cardTheme.color!, page),
      ];
      final dialog = theme.dialogTheme.backgroundColor!;
      final online = onlineColor(colors);
      final sheet = colors.surfaceContainerLow;

      // Text needs 4.5 (level AA).
      for (final (name, front, back) in [
        for (final (where, back) in [
          for (final page in pages) ('page', page),
          for (final card in cards) ('card', card),
          ('dialog', dialog),
          ('sheet', sheet),
        ]) ...[
          ('text on a $where', colors.onSurface, back),
          ('quiet text on a $where', colors.onSurfaceVariant, back),
          ('accent on a $where', colors.primary, back),
          ('error on a $where', colors.error, back),
        ],
        for (final card in cards) ('online on a card', online, card),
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
        ('offline dot', colors.outline, colors.surfaceContainer),
        for (final page in pages) ...[
          ('outlined button', colors.outline, page),
          ('primary button', colors.primary, page),
        ],
        for (final card in cards) ...[
          ('outlined button', colors.outline, card),
          ('primary button', colors.primary, card),
        ],
        ('progress', colors.primary, colors.surfaceContainerHighest),
        ('end of progress', colors.tertiary, colors.surfaceContainerHighest),
      ]) {
        expect(_contrast(front, back), greaterThanOrEqualTo(3), reason: name);
      }

      // Not a rule of WCAG, but a card must not melt into the page.
      for (final (i, card) in cards.indexed) {
        expect(_contrast(card, pages[i]), greaterThanOrEqualTo(1.15));
      }
    });

    test('the ${brightness.name} look has one accent', () {
      final theme = appTheme(brightness);
      final colors = theme.colorScheme;
      for (final (name, color) in [
        for (final page in backdropColors(brightness)) ('page', page),
        ('card', theme.cardTheme.color!),
        ('accent', colors.primary),
        ('end of progress', colors.tertiary),
        ('primary icon', colors.primaryContainer),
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
        // Differences this small look like grey, which has no hue.
        if (parts.last - parts.first < 0.04) continue;
        final hue = HSLColor.fromColor(color).hue;
        expect(hue, inInclusiveRange(195, 220), reason: name);
      }
      expect(colors.surfaceTint.a, 0);
    });
  }

  test('only the theme has colors, sizes and times of its own', () {
    final own = RegExp(
      r'Color\(0x|Colors\.|FontWeight\.|fontFamily|fontSize'
      r'|duration: (const )?Duration'
      r'|(spacing|Spacing|[sS]ize|radius|dimension|strokeWidth|[a-z]+Width'
      r'|[a-z]+Height|[( ]width|[( ]height|elevation): [1-9]'
      r'|(all|circular)\([1-9]'
      r'|EdgeInsets\.[a-zA-Z]+\([^)]*[1-9]',
    );
    final files = Directory('lib').listSync().whereType<File>().toList();
    expect(files.length, greaterThan(20));
    for (final file in files) {
      if (file.path.endsWith('theme.dart')) continue;
      for (final (i, line) in file.readAsLinesSync().indexed) {
        expect(
          own.hasMatch(line),
          false,
          reason: '${file.path}:${i + 1} $line',
        );
      }
    }
  });

  testWidgets('without animations, the next screen is there at once', (
    tester,
  ) async {
    for (final (reduce, moves) in [(false, true), (true, false)]) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          FakeAccessibilityFeatures(disableAnimations: reduce);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await open(tester);
      final context = tester.element(find.text('Phone'));
      final time = Motion.of(context, Motion.change);
      expect(time > Duration.zero, moves);
      final builders = Theme.of(context).pageTransitionsTheme.builders;
      await tester.tap(find.byTooltip('History'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      final transition = find.ancestor(
        of: find.byType(HistoryScreen),
        matching: find.byWidgetPredicate(
          (w) => w is FadeTransition || w is ScaleTransition,
        ),
      );
      expect(transition, moves ? findsWidgets : findsNothing);
      for (final builder in builders.values) {
        expect(
          builder.transitionDuration,
          lessThanOrEqualTo(const Duration(milliseconds: 300)),
        );
      }
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('the start screen is dark, also on a light system', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(
      StartScreen(start: (_) => throw 'the start failed'),
    );
    await tester.pump();
    final problem = tester.element(find.byType(StartProblem));
    expect(Theme.of(problem).brightness, Brightness.dark);
  });

  // That nothing saved means dark is tested in core.rs and bridge_test.dart.
  testWidgets('with "System", the theme follows the system', (tester) async {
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
    expect(find.text('Nearby'), findsOneWidget);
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
