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

import 'app_test.dart' show emit, event, link, open, openTab;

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
      final page = colors.surface;
      final card = theme.cardTheme.color!;
      final dialog = theme.dialogTheme.backgroundColor!;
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
        ('primary button', colors.onPrimary, colors.primary),
        ('primary icon', colors.onPrimaryContainer, colors.primaryContainer),
        (
          'secondary icon',
          colors.onSecondaryContainer,
          colors.secondaryContainer,
        ),
        // The colors that chips have for their text.
        ('chosen chip', colors.onSecondaryContainer, chosenColor(colors)),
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
        ('online dot', onlineColor(colors), colors.surfaceContainer),
        ('offline dot', colors.outline, colors.surfaceContainer),
        for (final (where, back) in [('page', page), ('card', card)]) ...[
          ('outlined button on a $where', colors.outline, back),
          ('primary button on a $where', colors.primary, back),
        ],
        ('progress', colors.primary, colors.surfaceContainerHighest),
        ('check mark', colors.primary, chosenColor(colors)),
        ('line below a tab', colors.primary, page),
      ]) {
        expect(_contrast(front, back), greaterThanOrEqualTo(3), reason: name);
      }

      // Not a rule of WCAG, but a card must not melt into the page. Its line
      // keeps them apart.
      final line = colors.outlineVariant;
      expect(_contrast(line, page), greaterThanOrEqualTo(1.3));
    });

    test('the ${brightness.name} look is flat', () {
      final theme = appTheme(brightness);
      for (final (name, elevation) in [
        ('card', theme.cardTheme.elevation),
        ('header', theme.appBarTheme.scrolledUnderElevation),
        ('menu', theme.popupMenuTheme.elevation),
        ('menu of a filter', theme.menuTheme.style!.elevation!.resolve({})),
        ('sheet', theme.bottomSheetTheme.modalElevation),
        ('snack bar', theme.snackBarTheme.elevation),
        (
          'button below the mouse',
          theme.filledButtonTheme.style!.elevation!.resolve({
            WidgetState.hovered,
          }),
        ),
      ]) {
        expect(elevation, 0, reason: name);
      }
      expect(theme.dialogTheme.elevation, inInclusiveRange(1, 3));
    });

    test('the ${brightness.name} look has one accent', () {
      final theme = appTheme(brightness);
      final colors = theme.colorScheme;
      // The green of the icon, chosen by the owner.
      final (accent, text) = switch (brightness) {
        Brightness.dark => (const Color(0xFF2FB274), colors.surface),
        Brightness.light => (const Color(0xFF137346), Colors.white),
      };
      expect(colors.primary, accent);
      expect(colors.onPrimary, text);
      for (final (name, color) in [
        ('page', colors.surface),
        ('card', theme.cardTheme.color!),
        ('text', colors.onSurface),
        ('tertiary', colors.tertiary),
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
        // Differences this small look like grey, be it warm or cool.
        expect(parts.last - parts.first, lessThan(0.06), reason: name);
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

  test('nothing has a gradient, glow or blur, and no action is plain text', () {
    final effect = RegExp(
      r'Gradient\(|BoxShadow|MaskFilter|ImageFilter|BackdropFilter|drawShadow',
    );
    for (final file in Directory('lib').listSync().whereType<File>()) {
      for (final (i, line) in file.readAsLinesSync().indexed) {
        final place = '${file.path}:${i + 1} $line';
        expect(effect.hasMatch(line), false, reason: place);
        expect(line, isNot(contains('TextButton')), reason: place);
      }
    }
  });

  testWidgets(
    'every button has the same corners and height',
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.linux,
    }),
    (tester) async {
      final pair = find.ancestor(
        of: find.text('Pair a device'),
        matching: find.bySubtype<ButtonStyleButton>(),
      );
      final check = find.ancestor(
        of: find.text('Check for updates'),
        matching: find.bySubtype<ButtonStyleButton>(),
      );
      final cancel = find.widgetWithIcon(IconButton, Icons.close);
      // What is drawn, without the space around it that makes it easier to hit.
      Finder drawn(Finder button) =>
          find.descendant(of: button, matching: find.byType(Material)).first;
      double heightOf(Finder button) => tester.getSize(drawn(button)).height;
      BorderRadiusGeometry corners(Finder button) =>
          (tester.widget<Material>(drawn(button)).shape!
                  as RoundedRectangleBorder)
              .borderRadius;
      final expected = BorderRadius.circular(Sizes.corner);

      final engine = await open(tester);
      await emit(
        tester,
        engine,
        event(EventKind.started, number: 1, peer: 'Phone', text: 'a.jpg'),
      );
      final height = heightOf(pair);
      expect(corners(pair), expected);
      expect(corners(cancel), expected);
      expect(heightOf(cancel), height);

      await tester.tap(find.byTooltip('Settings'));
      await tester.pumpAndSettle();
      await openTab(tester, 'Updates and About');
      expect(tester.widget(check), isA<OutlinedButton>());
      expect(corners(check), expected);
      expect(heightOf(check), height);
    },
  );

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
          transferView: old.transferView,
        ),
      );
      await tester.pumpAndSettle();
      expect(shown(), expected, reason: choice.name);
    }
  });

  testWidgets('only the main button has the accent color', (tester) async {
    final engine = await open(tester);
    Future<void> check(String action, {required bool accent}) async {
      final button = find.ancestor(
        of: find.text(action),
        matching: find.bySubtype<FilledButton>(),
      );
      expect(button, findsOneWidget, reason: action);
      final material = tester.widget<Material>(
        find.descendant(of: button, matching: find.byType(Material)).first,
      );
      final colors = Theme.of(tester.element(button)).colorScheme;
      final expected = accent ? colors.primary : colors.secondaryContainer;
      expect(material.color, expected, reason: action);
    }

    await check('Send files', accent: false);
    await emit(
      tester,
      engine,
      event(EventKind.reachable, items: ['id1'], links: [link(Medium.wifi)]),
    );
    await tester.pumpAndSettle();
    await check('Send files', accent: true);
    await check('Pair a device', accent: false);

    await open(tester, paired: []);
    await check('Pair a device', accent: true);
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
    // Green text would look like a button.
    TextStyle style(String status) {
      final text = tester.widget<Text>(find.text(status));
      return (text.textSpan! as TextSpan).children!.last.style!;
    }

    expect(style('Nearby').color, colors.onSurface);
    await emit(
      tester,
      engine,
      event(EventKind.started, number: 1, peer: 'Phone', items: ['id1']),
    );
    await emit(
      tester,
      engine,
      event(EventKind.link, number: 1, links: [link(Medium.wifi)]),
    );
    expect(style('Connected').color, colors.onSurface);
  });

  testWidgets('empty lists say what to do next', (tester) async {
    const noTransfers = 'No transfers yet. Send a file to get started.';
    for (final width in [400.0, 1200.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester);
      if (width < Sizes.wideWindow) await openTab(tester, 'Transfers');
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
