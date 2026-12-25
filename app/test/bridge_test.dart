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

    // Nothing was agreed to yet, so this asks nobody.
    final updates = await engine.checkForUpdate(automatic: true);
    expect(updates, engine.updates());
    expect((updates.automatic, updates.told), (true, false));
    await engine.setAutomaticUpdates(enabled: false);
    expect(engine.updates().automatic, false);
    expect(engine.updates().told, true);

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
    await engine.stop();
  });
}
