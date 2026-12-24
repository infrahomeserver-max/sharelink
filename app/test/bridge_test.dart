import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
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

/// Uses the real Rust core, to prove that both sides of the bridge fit.
void main() {
  test('the app can talk to the Rust core', () async {
    final folder = await Directory.systemTemp.createTemp('sharelink-app');
    addTearDown(() => folder.delete(recursive: true));
    await RustLib.init(externalLibrary: ExternalLibrary.open(libraryPath()));

    final engine = await AppEngine.start(dataFolder: folder.path);
    expect(engine.id(), hasLength(64));
    expect(await engine.devices(), isEmpty);

    final settings = AppSettings(
      name: 'Büro',
      folder: folder.path,
      reduceAnimations: true,
    );
    await engine.setSettings(settings: settings);
    expect(engine.settings().name, 'Büro');
    expect(engine.settings().reduceAnimations, true);
    const missing = AppSettings(
      name: 'x',
      folder: '/does/not/exist',
      reduceAnimations: false,
    );
    await expectLater(
      engine.setSettings(settings: missing),
      throwsA(contains('does not exist')),
    );

    final own = await engine.beginPairing();
    expect(own.name, isNot(contains('Büro')));
    expect(own.link, startsWith('sharelink://pair/1/${engine.id()}/'));
    await expectLater(
      engine.pairWithLink(link: 'nonsense'),
      throwsA(contains('not a valid pairing link')),
    );
    await engine.stop();
  });
}
