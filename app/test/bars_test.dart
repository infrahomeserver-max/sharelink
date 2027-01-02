// The phone's status bar and navigation bar, which follow the app's theme.
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/theme.dart';

import 'app_test.dart' show FakeEngine, phone;

void main() {
  void shows(Brightness app, String reason) {
    final icons = app == Brightness.dark ? Brightness.light : Brightness.dark;
    final style = SystemChrome.latestStyle!;
    expect(style.statusBarIconBrightness, icons, reason: reason);
    expect(style.systemNavigationBarIconBrightness, icons, reason: reason);
    final page = appTheme(app).colorScheme.surface;
    expect(style.systemNavigationBarColor, page, reason: reason);
  }

  Future<void> choose(AppState state, Appearance appearance) {
    final old = state.engine.settings();
    return state.saveSettings(
      AppSettings(
        name: old.name,
        folder: old.folder,
        reduceAnimations: old.reduceAnimations,
        lanAccess: old.lanAccess,
        appearance: appearance,
        transferView: old.transferView,
      ),
    );
  }

  testWidgets('the bars fit the theme of the app, not that of the phone', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    for (final phoneMode in Brightness.values) {
      for (final (choice, app) in [
        (Appearance.dark, Brightness.dark),
        (Appearance.light, Brightness.light),
        (Appearance.system, phoneMode),
      ]) {
        platform.platformBrightnessTestValue = phoneMode;
        final told = <bool>[];
        final engine = FakeEngine()
          ..paired = [phone]
          ..appearance = choice;
        final state = AppState(
          engine,
          tellTheme: ({required dark}) async => told.add(dark),
        );
        addTearDown(state.dispose);
        await state.refreshDevices();
        // A new start each time.
        await tester.pumpWidget(SharelinkApp(key: UniqueKey(), state: state));
        await tester.pumpAndSettle();
        final reason = '${choice.name} on a ${phoneMode.name} phone';
        shows(app, reason);
        expect(told, [app == Brightness.dark], reason: reason);

        // On a screen on top as well.
        await tester.tap(find.byTooltip('Settings'));
        await tester.pumpAndSettle();
        shows(app, 'settings, $reason');

        // At once when the theme changes.
        final other = app == Brightness.dark
            ? (Appearance.light, Brightness.light)
            : (Appearance.dark, Brightness.dark);
        await choose(state, other.$1);
        await tester.pumpAndSettle();
        shows(other.$2, 'changed from $reason');
        expect(told.last, other.$2 == Brightness.dark);
        await choose(state, Appearance.system);
        await tester.pumpAndSettle();
        shows(phoneMode, 'system after $reason');
      }
    }
  });

  testWidgets('with "System", they change with the phone', (tester) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    final state = AppState(FakeEngine());
    addTearDown(state.dispose);
    await tester.pumpWidget(SharelinkApp(state: state));
    for (final mode in [Brightness.dark, Brightness.light, Brightness.dark]) {
      platform.platformBrightnessTestValue = mode;
      await tester.pumpAndSettle();
      shows(mode, mode.name);
    }
  });

  testWidgets('the start screen has light icons, as it is dark', (
    tester,
  ) async {
    final platform = tester.platformDispatcher;
    addTearDown(platform.clearPlatformBrightnessTestValue);
    platform.platformBrightnessTestValue = Brightness.light;
    await tester.pumpWidget(StartScreen(start: (_) => throw 'no'));
    await tester.pumpAndSettle();
    shows(Brightness.dark, 'start');
  });

  test('Android has the colors of the pages', () {
    final colors = File('android/app/src/main/res/values/colors.xml')
        .readAsStringSync();
    for (final mode in Brightness.values) {
      final page = appTheme(mode).colorScheme.surface.toARGB32();
      final hex = page.toRadixString(16).toUpperCase();
      expect(colors, contains('"page_${mode.name}">#$hex<'));
    }
  });
}
