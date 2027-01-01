// Makes the icons of all platforms from the pictures in assets/icon/. It only
// scales them, and for the logo in the app, changes the color of the background.
// Run it with scripts/icons.sh.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:sharelink_app/theme.dart' show logoTile;

const _res = 'android/app/src/main/res';
const _mac = 'macos/Runner/Assets.xcassets/AppIcon.appiconset';

/// A square picture. Red, green and blue are multiplied by how opaque a pixel
/// is, so that the invisible color of clear pixels does not bleed into edges.
class _Picture {
  _Picture(this.size, this.pixels);

  final int size;
  final Uint8List pixels;

  static Future<_Picture> open(String name) async {
    final bytes = await File('../assets/icon/$name').readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    return _Picture(image.width, data.buffer.asUint8List());
  }

  /// Each new pixel is the average of the area it covers.
  _Picture scaled(int to) {
    if (to == size) return this;
    final scale = size / to;
    final result = Uint8List(to * to * 4);
    for (var y = 0; y < to; y++) {
      for (var x = 0; x < to; x++) {
        final sum = List.filled(4, 0.0);
        for (var v = (y * scale).floor(); v < (y + 1) * scale; v++) {
          final high = min(v + 1, (y + 1) * scale) - max(v, y * scale);
          for (var u = (x * scale).floor(); u < (x + 1) * scale; u++) {
            final wide = min(u + 1, (x + 1) * scale) - max(u, x * scale);
            if (u >= size || v >= size) continue;
            for (var c = 0; c < 4; c++) {
              sum[c] += pixels[(v * size + u) * 4 + c] * high * wide;
            }
          }
        }
        for (var c = 0; c < 4; c++) {
          result[(y * to + x) * 4 + c] = min(
            255,
            (sum[c] / (scale * scale)).round(),
          );
        }
      }
    }
    return _Picture(to, result);
  }

  /// The same picture with its near-black background in exactly [color], and
  /// every other pixel as it is. What is enclosed by the shield is part of the
  /// artwork, so it is not touched either, however dark it is.
  _Picture onTile(Color color) {
    int at(int x, int y) => y * size + x;
    int light(int i) =>
        max(pixels[i * 4], max(pixels[i * 4 + 1], pixels[i * 4 + 2]));
    // Spreads from the edge, and from inside both loops, up to the artwork.
    const artwork = 110;
    final outside = Uint8List(size * size);
    final open = <int>[
      for (var i = 0; i < size; i++) ...[
        at(i, 0),
        at(i, size - 1),
        at(0, i),
        at(size - 1, i),
      ],
      at(size * 740 ~/ 1024, size * 300 ~/ 1024),
      at(size * 300 ~/ 1024, size * 750 ~/ 1024),
    ];
    while (open.isNotEmpty) {
      final i = open.removeLast();
      if (outside[i] == 1 || light(i) >= artwork) continue;
      outside[i] = 1;
      final (x, y) = (i % size, i ~/ size);
      if (x > 0) open.add(i - 1);
      if (x < size - 1) open.add(i + 1);
      if (y > 0) open.add(i - size);
      if (y < size - 1) open.add(i + size);
    }
    // All of the background is darker than the first, and the lines on it are
    // lighter than the second. Between them, the edges stay smooth.
    const background = 38;
    const line = 64;
    final to = [color.r, color.g, color.b];
    final result = Uint8List.fromList(pixels);
    for (var i = 0; i < size * size; i++) {
      if (outside[i] == 0) continue;
      final keep = ((light(i) - background) / (line - background)).clamp(0, 1);
      for (var c = 0; c < 3; c++) {
        final old = pixels[i * 4 + c];
        result[i * 4 + c] = (old * keep + to[c] * 255 * (1 - keep)).round();
      }
    }
    return _Picture(size, result);
  }

  Future<ui.Image> _image() async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(pixels);
    final codec = await ui.ImageDescriptor.raw(
      buffer,
      width: size,
      height: size,
      pixelFormat: ui.PixelFormat.rgba8888,
    ).instantiateCodec();
    return (await codec.getNextFrame()).image;
  }

  Future<Uint8List> png() async => (await (await _image()).toByteData(
    format: ui.ImageByteFormat.png,
  ))!.buffer.asUint8List();

  /// A picture as in a .bmp file: rows from the bottom up, blue first, then a
  /// mask that nothing uses, since the pixels say how opaque they are.
  Future<Uint8List> bmp() async {
    final straight = (await (await _image()).toByteData(
      format: ui.ImageByteFormat.rawStraightRgba,
    ))!;
    final header = ByteData(40)
      ..setUint32(0, 40, Endian.little)
      ..setUint32(4, size, Endian.little)
      ..setUint32(8, 2 * size, Endian.little)
      ..setUint16(12, 1, Endian.little)
      ..setUint16(14, 32, Endian.little);
    final out = BytesBuilder()..add(header.buffer.asUint8List());
    for (var y = size - 1; y >= 0; y--) {
      for (var x = 0; x < size; x++) {
        final at = (y * size + x) * 4;
        for (final c in [2, 1, 0, 3]) {
          out.addByte(straight.getUint8(at + c));
        }
      }
    }
    out.add(Uint8List((size + 31) ~/ 32 * 4 * size));
    return out.takeBytes();
  }
}

Future<void> _write(String path, List<int> bytes) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes);
  // For the log of scripts/icons.sh.
  // ignore: avoid_print
  print('${bytes.length} bytes  $path');
}

Future<Uint8List> _ico(_Picture picture, List<int> sizes) async {
  final images = [
    for (final size in sizes)
      if (size < 256)
        await picture.scaled(size).bmp()
      else
        await picture.scaled(size).png(),
  ];
  final header = ByteData(6 + 16 * sizes.length)
    ..setUint16(2, 1, Endian.little)
    ..setUint16(4, sizes.length, Endian.little);
  var start = header.lengthInBytes;
  for (final (i, size) in sizes.indexed) {
    header
      // 0 stands for 256.
      ..setUint8(6 + 16 * i, size % 256)
      ..setUint8(7 + 16 * i, size % 256)
      ..setUint16(10 + 16 * i, 1, Endian.little)
      ..setUint16(12 + 16 * i, 32, Endian.little)
      ..setUint32(14 + 16 * i, images[i].length, Endian.little)
      ..setUint32(18 + 16 * i, start, Endian.little);
    start += images[i].length;
  }
  final out = BytesBuilder()..add(header.buffer.asUint8List());
  images.forEach(out.add);
  return out.takeBytes();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('icons', () async {
    final rounded = await _Picture.open('sharelink-icon-rounded-1024.png');
    final adaptive = await _Picture.open('sharelink-icon-adaptive-1024.png');
    final mono = await _Picture.open('sharelink-icon-monochrome-1024.png');

    const old = {
      'mdpi': 48,
      'hdpi': 72,
      'xhdpi': 96,
      'xxhdpi': 144,
      'xxxhdpi': 192,
    };
    for (final MapEntry(key: density, value: size) in old.entries) {
      await _write(
        '$_res/mipmap-$density/ic_launcher.png',
        await rounded.scaled(size).png(),
      );
    }
    // 108 dp. One density is enough, and keeps the app small.
    await _write(
      '$_res/drawable-xxxhdpi/ic_launcher_foreground.png',
      await adaptive.scaled(432).png(),
    );
    await _write(
      '$_res/drawable-xxxhdpi/ic_launcher_monochrome.png',
      await mono.scaled(432).png(),
    );

    for (final size in [16, 32, 64, 128, 256, 512, 1024]) {
      await _write('$_mac/app_icon_$size.png', await rounded.scaled(size).png());
    }
    await _write(
      'windows/runner/resources/app_icon.ico',
      await _ico(rounded, [16, 24, 32, 48, 64, 128, 256]),
    );
    await _write(
      'linux/runner/resources/sharelink.png',
      await rounded.scaled(256).png(),
    );
    // At the top of the app, where it is 36 dp wide. Its tile has the color of
    // the dark header. The large one is only to look at.
    final square = await _Picture.open('sharelink-icon-square-1024.png');
    final logo = square.onTile(logoTile);
    await _write('assets/logo.png', await logo.scaled(128).png());
    await _write(
      '../target/screenshots/logo-large.png',
      await logo.scaled(576).png(),
    );
  });
}
