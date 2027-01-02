// Draws the download buttons and the QR code for the README and the release
// pages, with the app's own colors and QR code. Run it with
// scripts/readme-images.sh.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/get_screen.dart';
import 'package:sharelink_app/pair_screen.dart';
import 'package:sharelink_app/theme.dart';

const _out = '../docs/images';

/// Pixels for each module, so that none has a blurred edge.
const _module = 8;

Future<void> _loadFonts() async {
  final fonts =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  Future<ByteData> read(String name) async =>
      ByteData.sublistView(await File('$fonts/$name').readAsBytes());
  await (FontLoader('Roboto')..addFont(read('Roboto-Bold.ttf'))).load();
  await (FontLoader(
    'MaterialIcons',
  )..addFont(read('MaterialIcons-Regular.otf'))).load();
}

Future<void> _save(ui.Image image, String name) async {
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  await File('$_out/$name.png').writeAsBytes(data!.buffer.asUint8List());
}

/// White on the deeper green of the light mode, which stands out on GitHub's
/// dark and light pages.
Widget _button(String text, IconData icon, {required bool large}) {
  final colors = appTheme(Brightness.light).colorScheme;
  return DecoratedBox(
    decoration: BoxDecoration(
      color: colors.primary,
      borderRadius: BorderRadius.circular(Sizes.corner),
    ),
    child: Padding(
      padding: EdgeInsets.symmetric(
        horizontal: large ? 24 : 16,
        vertical: large ? 16 : 10,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: large ? 12 : 8,
        children: [
          Icon(icon, color: colors.onPrimary, size: large ? 32 : 20),
          Text(
            text,
            style: TextStyle(
              fontFamily: 'Roboto',
              fontWeight: FontWeight.bold,
              fontSize: large ? 22 : 15,
              color: colors.onPrimary,
              decoration: TextDecoration.none,
            ),
          ),
        ],
      ),
    ),
  );
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    await Directory(_out).create(recursive: true);
  });

  for (final (name, text, icon, large) in [
    ('download-android', 'Download for Android', Icons.android, true),
    ('download-windows', 'Windows (.zip)', Icons.window, false),
    ('download-macos', 'macOS (.zip)', Icons.laptop_mac, false),
  ]) {
    testWidgets(name, (tester) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: RepaintBoundary(
              key: key,
              child: _button(text, icon, large: large),
            ),
          ),
        ),
      );
      final drawn =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(
        () async => _save(await drawn.toImage(pixelRatio: 3), name),
      );
    });
  }

  test('the QR code', () async {
    final code = QrView.codeOf(Downloads.android);
    final side = (code.moduleCount + 2 * QrPainter.margin) * _module;
    final recorder = ui.PictureRecorder();
    QrPainter(code).paint(Canvas(recorder), Size.square(side.toDouble()));
    await _save(
      await recorder.endRecording().toImage(side, side),
      'qr-android',
    );
    // The same as text, which the core's reader decodes in
    // crates/sharelink-core/tests/codes.rs. It cannot open pictures.
    final rows = [
      for (var row = 0; row < code.moduleCount; row++)
        [
          for (var col = 0; col < code.moduleCount; col++)
            code.isDark(row, col) ? '#' : '.',
        ].join(),
    ];
    await File('$_out/qr-android.txt').writeAsString('${rows.join('\n')}\n');
  });
}
