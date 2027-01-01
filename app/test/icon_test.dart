// The icons of all platforms, as made by scripts/icons.sh.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sharelink_app/theme.dart';

import 'app_test.dart' show open;

const _res = 'android/app/src/main/res';
const _mac = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';

Future<ui.Image> _decode(Uint8List bytes) async =>
    (await (await ui.instantiateImageCodec(bytes)).getNextFrame()).image;

Future<ui.Image> _open(String path) => _decode(File(path).readAsBytesSync());

/// Red, green, blue and how opaque it is.
Future<List<int>> _pixel(ui.Image image, int x, int y) async {
  final data = (await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  ))!;
  return [
    for (var i = 0; i < 4; i++) data.getUint8((y * image.width + x) * 4 + i),
  ];
}

Future<void> _isRounded(ui.Image image, String name) async {
  final corner = await _pixel(image, 0, 0);
  expect(corner[3], lessThan(30), reason: 'the corner of $name is not clear');
  final middle = await _pixel(image, image.width ~/ 2, image.height ~/ 8);
  expect(middle[3], 255, reason: 'the middle of $name must be opaque');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Android has old and adaptive icons', () async {
    const sizes = {
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192,
    };
    for (final MapEntry(key: density, value: size) in sizes.entries) {
      final path = '$_res/mipmap-$density/ic_launcher.png';
      final image = await _open(path);
      expect((image.width, image.height), (size, size), reason: path);
      await _isRounded(image, path);
    }
    final adaptive = File('$_res/mipmap-anydpi-v26/ic_launcher.xml')
        .readAsStringSync();
    for (final part in [
      '<background android:drawable="@color/ic_launcher_background"',
      '<foreground android:drawable="@drawable/ic_launcher_foreground"',
      '<monochrome android:drawable="@drawable/ic_launcher_monochrome"',
    ]) {
      expect(adaptive, contains(part));
    }
    expect(
      File('$_res/values/colors.xml').readAsStringSync(),
      contains('<color name="ic_launcher_background">#0F1414</color>'),
    );
    // 108 dp at the highest density. Android scales it down for the others.
    final front = await _open(
      '$_res/drawable-xxxhdpi/ic_launcher_foreground.png',
    );
    expect((front.width, front.height), (432, 432));
    expect((await _pixel(front, 0, 0))[3], 255);
    final mono = await _open(
      '$_res/drawable-xxxhdpi/ic_launcher_monochrome.png',
    );
    expect((mono.width, mono.height), (432, 432));
    expect((await _pixel(mono, 0, 0))[3], 0);
  });

  test('macOS has every size it lists', () async {
    final list = jsonDecode(
      File('$_mac/Contents.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final entry in list['images'] as List) {
      final {
        'size': String size,
        'scale': String scale,
        'filename': String name,
      } = entry as Map;
      final wanted = int.parse(size.split('x')[0]) * int.parse(scale[0]);
      final image = await _open('$_mac/$name');
      expect((image.width, image.height), (wanted, wanted), reason: name);
      await _isRounded(image, name);
    }
  });

  test('Windows has 16 to 256 pixels in one file', () async {
    final file = File('windows/runner/resources/app_icon.ico');
    final bytes = file.readAsBytesSync();
    final data = ByteData.sublistView(bytes);
    int short(int at) => data.getUint16(at, Endian.little);
    int long(int at) => data.getUint32(at, Endian.little);
    expect((short(0), short(2)), (0, 1));
    final sizes = <int>[];
    var end = 6 + 16 * short(4);
    for (var i = 0; i < short(4); i++) {
      final at = 6 + 16 * i;
      final size = bytes[at] == 0 ? 256 : bytes[at];
      sizes.add(size);
      final (length, start) = (long(at + 8), long(at + 12));
      expect(short(at + 6), 32, reason: 'bits of $size');
      expect(start, end, reason: 'the pictures must follow each other');
      end = start + length;
      if (size == 256) {
        final image = await _decode(bytes.sublist(start, end));
        expect((image.width, image.height), (256, 256));
        await _isRounded(image, '256');
      } else {
        // An old kind of picture, which every program can read. Its height
        // counts a mask too.
        expect(long(start), 40);
        expect((long(start + 4), long(start + 8)), (size, 2 * size));
        final mask = (size + 31) ~/ 32 * 4 * size;
        expect(length, 40 + 4 * size * size + mask);
      }
    }
    expect(end, bytes.length);
    expect(sizes, [16, 24, 32, 48, 64, 128, 256]);
  });

  test('Linux has a window icon, which is in the program folder', () async {
    final image = await _open('linux/runner/resources/sharelink.png');
    expect((image.width, image.height), (256, 256));
    await _isRounded(image, 'the window icon');
    expect(
      File('linux/CMakeLists.txt').readAsStringSync(),
      contains('runner/resources/sharelink.png'),
    );
    expect(
      File('linux/runner/my_application.cc').readAsStringSync(),
      contains('"sharelink.png"'),
    );
  });

  testWidgets('the app shows its logo at the top', (tester) async {
    await open(tester);
    expect(tester.getSize(find.byType(Mark)), const Size.square(Sizes.logo));
    final logo = find.descendant(
      of: find.byType(Mark),
      matching: find.byType(Image),
    );
    expect(tester.widget<Image>(logo).image, Mark.picture);
  });

  test('the logo is the launcher artwork on a tile like the header', () async {
    final logo = await _open('assets/logo.png');
    expect((logo.width, logo.height), (128, 128));
    final tile = [
      for (final part in [logoTile.r, logoTile.g, logoTile.b])
        (part * 255).round(),
      255,
    ];
    expect(await _pixel(logo, 2, 2), tile);
    // In the middle of flat parts of the artwork, where only scaling can
    // change a color, and that by little.
    final icon = await _open('../assets/icon/sharelink-icon-square-1024.png');
    for (final (name, x, y) in [
      ('left arrow', 52, 54),
      ('right loop', 116, 46),
      ('lock', 90, 94),
      ('inside of the shield', 104, 84),
    ]) {
      final (small, large) = (
        await _pixel(logo, x, y),
        await _pixel(icon, x * 8 + 4, y * 8 + 4),
      );
      for (var i = 0; i < 4; i++) {
        expect(small[i], closeTo(large[i], 12), reason: name);
      }
    }
  });
}
