// How others get Sharelink: the same addresses and commands everywhere.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sharelink_app/get_screen.dart';
import 'package:sharelink_app/pair_screen.dart';

import 'app_test.dart' show open;

const _images = '../docs/images';

void main() {
  Future<void> openPage(WidgetTester tester) async {
    await open(tester);
    await tester.tap(find.text('Pair a device'));
    await tester.pumpAndSettle();
    final button = find.text('Get Sharelink on another device');
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.pumpAndSettle();
  }

  testWidgets('shows the code, and copies the link and each command', (
    tester,
  ) async {
    await openPage(tester);
    final code = tester.widget<QrView>(
      find.descendant(
        of: find.byType(GetScreen),
        matching: find.byType(QrView),
      ),
    );
    expect(code.data, Downloads.android);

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
    // Each right after the other, so that none covers the next.
    for (final (button, text) in [
      (find.text('Copy link'), Downloads.android),
      (find.text('Copy command').first, Downloads.linuxAndMac),
      (find.text('Copy command').last, Downloads.windows),
    ]) {
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(copied, text);
      expect(find.text('Copied'), findsWidgets);
    }
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('Copied'), findsNothing);
    expect(find.text('Copy command'), findsNWidgets(2));
  });

  testWidgets('fits a small phone with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openPage(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(GetScreen), findsOneWidget);
  });

  // That this pattern means exactly the address is tested with the core's own
  // reader, in crates/sharelink-core/tests/codes.rs.
  test('the picture for the README has the code that the app shows', () async {
    final code = QrView.codeOf(Downloads.android);
    final rows = File('$_images/qr-android.txt').readAsLinesSync();
    expect(rows.length, code.moduleCount);

    final bytes = File('$_images/qr-android.png').readAsBytesSync();
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    final side = code.moduleCount + 2 * QrPainter.margin;
    final module = image.width ~/ side;
    expect((image.width, image.height), (module * side, module * side));
    for (var y = 0; y < side; y++) {
      for (var x = 0; x < side; x++) {
        final (row, col) = (y - QrPainter.margin, x - QrPainter.margin);
        final inside =
            row >= 0 &&
            col >= 0 &&
            row < code.moduleCount &&
            col < code.moduleCount;
        final dark = inside && code.isDark(row, col);
        if (inside) expect(rows[row][col] == '#', dark);
        final at =
            ((y * module + module ~/ 2) * image.width +
                x * module +
                module ~/ 2) *
            4;
        expect(data.getUint8(at), dark ? 0 : 255, reason: 'at $row, $col');
      }
    }
  });

  test('the same addresses are in the core, the README and the releases', () {
    String read(String path) => File('../$path').readAsStringSync();
    final core = read('crates/sharelink-core/src/update.rs');
    for (final command in [Downloads.linuxAndMac, Downloads.windows]) {
      expect(core, contains('"$command"'));
    }
    for (final (name, text) in [
      ('README.md', read('README.md')),
      ('release.sh', read('scripts/release.sh')),
    ]) {
      for (final part in [
        Downloads.android,
        Downloads.linuxAndMac,
        Downloads.windows,
      ]) {
        expect(text, contains(part), reason: name);
      }
      final pictures = RegExp(r'(?:docs/images|\$images)/([a-z-]+\.png)')
          .allMatches(text)
          .map((match) => match[1]!)
          .toSet();
      expect(pictures, contains('download-android.png'), reason: name);
      for (final picture in pictures) {
        expect(File('$_images/$picture').existsSync(), isTrue, reason: picture);
      }
    }
  });
}
