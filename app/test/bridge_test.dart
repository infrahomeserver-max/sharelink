import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr/qr.dart';
import 'package:sharelink_app/pair_screen.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/src/rust/frb_generated.dart';

/// Tests cannot load the library by name. This file says where the build put it.
String libraryPath() {
  final system = Platform.operatingSystem;
  final file = File('build/native_assets/$system/native_assets.json');
  final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final systems = json['native-assets'] as Map<String, dynamic>;
  final assets = systems.values.single as Map<String, dynamic>;
  return (assets.values.single as List<dynamic>).last as String;
}

/// A grey picture, 960 by 720, of the app's QR code on a grey table: turned,
/// and a little out of focus.
Future<Uint8List> photo(String data, double angle) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawColor(const Color(0xFF808080), BlendMode.src)
    ..saveLayer(
      null,
      Paint()..imageFilter = ui.ImageFilter.blur(sigmaX: 1.5, sigmaY: 1.5),
    )
    ..translate(480, 360)
    ..rotate(angle)
    ..translate(-240, -240);
  final code = QrImage(QrCode(payload: QrPayload.fromString(data)));
  QrPainter(code).paint(canvas, const Size.square(480));
  canvas.restore();
  final image = await recorder.endRecording().toImage(960, 720);
  final bytes = (await image.toByteData())!;
  image.dispose();
  // Red, green, blue and opacity. It is grey, so any color will do.
  return Uint8List.fromList([
    for (var i = 0; i < bytes.lengthInBytes; i += 4) bytes.getUint8(i),
  ]);
}

/// Uses the real Rust core, to prove that both sides of the bridge fit.
void main() {
  test('the app can talk to the Rust core', () async {
    final folder = await Directory.systemTemp.createTemp('sharelink-app');
    addTearDown(() => folder.delete(recursive: true));
    await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath()));

    final engine = await AppEngine.start(dataFolder: folder.path);
    expect(engine.id(), hasLength(64));
    expect(await engine.devices(), isEmpty);

    // The library is built like the one in the app, so this also shows that
    // the version gets through Flutter's build.
    final form = RegExp(
      r'^\d+\.\d+\.\d+(-rc\.\d+|-dev)? \(build ([0-9a-f]{7,})\)$',
    );
    final match = form.firstMatch(engine.version());
    expect(match, isNotNull, reason: engine.version());
    final github = Platform.environment;
    if (github['GITHUB_ACTIONS'] == 'true') {
      expect(github['GITHUB_SHA'], startsWith(match!.group(2)!));
      final tagged = github['GITHUB_REF_TYPE'] == 'tag';
      final name = 'v${engine.version().split(' ').first}';
      expect(name, tagged ? github['GITHUB_REF_NAME'] : endsWith('-dev'));
    }

    final settings = AppSettings(
      name: 'Büro',
      folder: folder.path,
      reduceAnimations: true,
      lanAccess: true,
      appearance: Appearance.light,
      transferView: TransferView.table,
    );
    expect(engine.settings().transferView, TransferView.cards);
    expect(engine.settings().lanAccess, false, reason: 'off by default');
    expect(engine.settings().appearance, Appearance.dark);
    await engine.setSettings(settings: settings);
    expect(engine.settings().name, 'Büro');
    expect(engine.settings().reduceAnimations, true);
    expect(engine.settings().lanAccess, true);
    expect(engine.settings().appearance, Appearance.light);
    expect(engine.settings().transferView, TransferView.table);
    // Only from the next start on.
    final lan = await engine.lan();
    expect((lan.active, lan.port, lan.addresses.length), (false, 29417, 0));
    expect(await engine.savedAddress(id: engine.id()), '');
    await expectLater(
      engine.setAddress(id: engine.id(), address: '192.168.1.20'),
      throwsA(contains('not paired')),
    );
    const missing = AppSettings(
      name: 'x',
      folder: '/does/not/exist',
      reduceAnimations: false,
      lanAccess: false,
      appearance: Appearance.system,
      transferView: TransferView.cards,
    );
    await expectLater(
      engine.setSettings(settings: missing),
      throwsA(contains('does not exist')),
    );

    // Nothing was agreed to yet, so this asks nobody.
    final updates = await engine.checkForUpdate(automatic: true);
    expect(updates, engine.updates());
    expect((updates.automatic, updates.told), (true, false));
    await engine.setAutomaticUpdates(enabled: false);
    expect(engine.updates().automatic, false);
    expect(engine.updates().told, true);
    // No newer version is known, so this asks nobody either.
    expect(engine.updates().canInstall, false);
    final download = await engine.getUpdate().toList();
    expect(download.single.stage, UpdateStage.failed);
    expect(download.single.text, contains('no newer version'));
    await engine.cancelUpdate();
    await expectLater(
      engine.beginUpdate(),
      throwsA(contains('no newer version')),
    );
    expect(await engine.startedWell(), '');
    expect(engine.isUpdateTest(), false);

    // Not every build machine has a network, so only that the answer arrives.
    final found = await engine.diagnostics();
    expect(found.records, greaterThanOrEqualTo(0));

    final own = await engine.beginPairing();
    expect(own.name, isNot(contains('Büro')));
    expect(own.link, startsWith('sharelink://pair/1/${engine.id()}/'));
    await expectLater(
      engine.pairWithLink(link: 'nonsense'),
      throwsA(contains('not a valid pairing link')),
    );

    // The scanner reads the codes that the app draws. A single picture of a
    // code with many addresses is read about every second time, depending on
    // the exact angle. So this holds the code like a hand does, for less than
    // a second of pictures. The links are fixed, so that each run is the same.
    const host = '192.168.1.20:50000,[fd00::1234:5678:9abc:def0]:50000';
    final link = 'sharelink://pair/1/58${'66' * 31}/${'0a' * 16}';
    for (final link in [link, '$link/$host', '$link/$host,$host,$host']) {
      for (final angle in [0.0, 0.2, pi / 2, pi, 4.0]) {
        var read = '';
        for (var i = 0; i < 8 && read.isEmpty; i++) {
          final seen = await photo(link, angle + i * 0.02);
          final code = await engine.readCode(
            grey: seen,
            width: 960,
            height: 720,
          );
          read = code.link;
        }
        expect(read, link, reason: 'turned by $angle');
      }
    }
    final other = await photo('https://example.com', 0);
    final code = await engine.readCode(grey: other, width: 960, height: 720);
    expect((code.found, code.link), (true, ''));
    await engine.stop();
  });
}
