// The icons of all platforms, as made by scripts/icons.sh.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/about.dart';
import 'package:sharelink_app/home_screen.dart';
import 'package:sharelink_app/theme.dart';

import 'app_test.dart' show open, openSettings;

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

/// The average color of each of 8 x 8 equal parts. Invisible colors count as
/// black.
Future<List<double>> _parts(ui.Image image) async {
  final data = (await image.toByteData())!.buffer.asUint8List();
  final size = image.width;
  expect((size % 8, image.height), (0, size));
  final part = size ~/ 8;
  final sums = List.filled(8 * 8 * 4, 0.0);
  for (var i = 0; i < size * size; i++) {
    final at = (i ~/ size ~/ part * 8 + i % size ~/ part) * 4;
    for (var c = 0; c < 4; c++) {
      sums[at + c] += data[i * 4 + c];
    }
  }
  return [for (final sum in sums) sum / (part * part)];
}

/// Whether [path] is the owner's artwork, only scaled: not moved, not tinted
/// and with no space added around it.
Future<void> _isArtwork(String path, String name, int size) async {
  final image = await _open(path);
  expect((image.width, image.height), (size, size), reason: path);
  final made = await _parts(image);
  final given = await _parts(await _open('../assets/icon/$name'));
  for (var i = 0; i < made.length; i++) {
    expect(made[i], closeTo(given[i], 1.5), reason: '$path, value $i');
  }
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
      '<background android:drawable="@drawable/ic_launcher_background"',
      '<foreground android:drawable="@drawable/ic_launcher_foreground"',
      '<monochrome android:drawable="@drawable/ic_launcher_monochrome"',
    ]) {
      expect(adaptive, contains(part));
    }
    // 108 dp at the highest density. Android scales it down for the others.
    for (final layer in ['background', 'foreground', 'monochrome']) {
      await _isArtwork(
        '$_res/drawable-xxxhdpi/ic_launcher_$layer.png',
        'adaptive-$layer.png',
        432,
      );
    }
  });

  test('the notification icon is the whole artwork in one color', () async {
    final icon = await _open('$_res/drawable-xxxhdpi/ic_notification.png');
    expect((icon.width, icon.height), (96, 96));
    final data = (await icon.toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!;
    var (left, right, top, bottom) = (96, 0, 96, 0);
    for (var i = 0; i < 96 * 96; i++) {
      if (data.getUint8(i * 4 + 3) < 30) continue;
      final (x, y) = (i % 96, i ~/ 96);
      left = min(left, x);
      right = max(right, x);
      top = min(top, y);
      bottom = max(bottom, y);
    }
    // Nothing is cut off, and it is not tiny.
    expect(left, greaterThan(0));
    expect(top, greaterThan(0));
    expect(right, lessThan(95));
    expect(bottom, lessThan(95));
    expect(max(right - left, bottom - top), greaterThan(80));
  });

  test('Android shows only our own artwork and colors', () {
    final sources = Directory('android/app/src/main')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.kt') || f.path.endsWith('.xml'))
        .toList();
    expect(sources.length, greaterThan(8));
    final foreign = RegExp(
      r'android\.R\.drawable|@android:color|Theme\.Light|colorBackground',
    );
    for (final file in sources) {
      expect(
        foreign.hasMatch(file.readAsStringSync()),
        false,
        reason: file.path,
      );
      expect(file.path, isNot(contains('-night')), reason: 'always dark');
    }
    String read(String name) => File('$_res/$name').readAsStringSync();
    expect(
      read('values-v31/styles.xml'),
      contains('windowSplashScreenBackground">@color/page_dark<'),
    );
    final launch = read('drawable/launch_background.xml');
    expect(launch, contains('@color/page_dark'));
    expect(launch, contains('@drawable/ic_launcher_foreground'));
    final accent = appTheme(Brightness.dark).colorScheme.primary.toARGB32();
    expect(
      read('values/colors.xml'),
      contains('"accent">#${accent.toRadixString(16).toUpperCase()}<'),
    );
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
    await _isArtwork('$_mac/app_icon_512.png', 'icon-rounded-dark.png', 512);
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
    const path = 'linux/runner/resources/sharelink.png';
    await _isRounded(await _open(path), 'the window icon');
    await _isArtwork(path, 'icon-rounded-dark.png', 256);
    expect(
      File('linux/CMakeLists.txt').readAsStringSync(),
      contains('runner/resources/sharelink.png'),
    );
    expect(
      File('linux/runner/my_application.cc').readAsStringSync(),
      contains('"sharelink.png"'),
    );
  });

  for (final mode in Brightness.values) {
    testWidgets('the app shows its logo for a ${mode.name} page', (
      tester,
    ) async {
      tester.platformDispatcher.platformBrightnessTestValue = mode;
      addTearDown(tester.platformDispatcher.clearAllTestValues);
      // Nothing but the picture: no tile and no border.
      void shows(Finder mark, {required bool large}) {
        final image = find.descendant(of: mark, matching: find.byType(Image));
        expect(
          tester.widget<Image>(image).image,
          AssetImage(
            'assets/logo-${large ? 'lines' : 'header'}-${mode.name}.png',
          ),
        );
        expect(
          find.descendant(of: mark, matching: find.byType(DecoratedBox)),
          findsNothing,
        );
        expect(tester.getSize(mark), Size.square(large ? 80 : 28));
      }

      Finder inside(Type type) =>
          find.descendant(of: find.byType(type), matching: find.byType(Mark));

      // The welcome screen has the small one in its header, then the large one.
      await open(tester, paired: []);
      expect(find.byType(Mark), findsNWidgets(2));
      shows(inside(AppBar), large: false);
      shows(inside(SingleChildScrollView), large: true);

      await open(tester);
      shows(inside(AppBar), large: false);
      shows(inside(EmptyHint), large: false);
      await openSettings(tester, 'Updates and About');
      shows(inside(About), large: false);
    });
  }

  test('the logos are the artwork on a clear background', () async {
    for (final mode in ['dark', 'light']) {
      for (final (name, size) in [('header', 144), ('lines', 288)]) {
        final file = 'logo-$name-$mode.png';
        await _isArtwork('assets/$file', file, size);
        final corner = await _pixel(await _open('assets/$file'), 0, 0);
        expect(corner[3], 0, reason: file);
      }
    }
  });
}
