// Draws the real screens with invented data, to look at the design without a
// device. Run it with scripts/screenshots.sh.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/app_update.dart';
import 'package:sharelink_app/home_screen.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/theme.dart';

import '../test/app_test.dart'
    show FakeEngine, ended, event, link, openSettings, openTab;

/// Set by scripts/screenshots.sh.
final _out = Platform.environment['SCREENSHOTS'] ?? '../target/screenshots';
const _phone = Size(390, 844);
const _phoneFlat = Size(844, 390);
const _desktop = Size(1180, 760);
const _smallWindow = Size(480, 420);

Future<void> _loadFonts() async {
  final fonts =
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts';
  Future<ByteData> read(String name) async =>
      ByteData.sublistView(await File('$fonts/$name').readAsBytes());
  final roboto = FontLoader('Roboto');
  for (final weight in ['Regular', 'Medium', 'Bold']) {
    roboto.addFont(read('Roboto-$weight.ttf'));
  }
  await roboto.load();
  // Stands in for the system's own font for commands, which tests do not have.
  final code = FontLoader('monospace')..addFont(read('Roboto-Regular.ttf'));
  await code.load();
  final icons = FontLoader('MaterialIcons')
    ..addFont(read('MaterialIcons-Regular.otf'));
  await icons.load();
}

final _logos = [
  for (final mode in Brightness.values)
    for (final large in [false, true]) Mark.picture(mode, large: large),
];

/// The artwork as the owner gave it.
ImageProvider _artwork(String name) =>
    FileImage(File('../assets/icon/$name.png'));

/// What scripts/icons.sh made for Android.
ImageProvider _layer(String name) => FileImage(
  File('android/app/src/main/res/drawable-xxxhdpi/ic_launcher_$name.png'),
);

/// An icon as Android puts it together: of 108 dp, the 72 in the middle are
/// shown, in the shape that the launcher likes.
Widget _launcherIcon(List<Widget> layers, BorderRadius corners) => ClipRRect(
  borderRadius: corners,
  child: SizedBox.square(
    dimension: 160,
    child: OverflowBox(
      maxWidth: 240,
      maxHeight: 240,
      child: Stack(fit: StackFit.expand, children: layers),
    ),
  ),
);

/// Pictures are read in real time, which tests do not wait for by themselves.
/// Call it before the first screen: one that a screen has begun to read never
/// gets ready.
Future<void> _loadPictures(WidgetTester tester, List<ImageProvider> pictures) =>
    tester.runAsync(() async {
      for (final picture in pictures) {
        final ready = Completer<void>();
        picture
            .resolve(ImageConfiguration.empty)
            .addListener(
              ImageStreamListener(
                (_, _) => ready.complete(),
                onError: ready.completeError,
              ),
            );
        await ready.future;
      }
    });

Future<void> _save(WidgetTester tester, GlobalKey key, String name) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await File('$_out/$name.png').writeAsBytes(data!.buffer.asUint8List());
  });
}

void _screen(
  String name,
  Size size,
  Future<void> Function(WidgetTester tester, FakeEngine engine) prepare, {
  List<Device> paired = const [
    Device(id: 'id1', name: 'Pixel 9', system: DeviceSystem.android),
    Device(id: 'id2', name: 'Office laptop', system: DeviceSystem.windows),
    Device(id: 'id3', name: 'Living room tablet'),
  ],
  Brightness brightness = Brightness.light,
  double textScale = 1,
  bool table = false,
}) {
  testWidgets(name, (tester) async {
    debugDisableShadows = false;
    if (size == _desktop || size == _smallWindow) {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    }
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    tester.view.physicalSize = size * 2;
    tester.view.devicePixelRatio = 2;
    tester.platformDispatcher.platformBrightnessTestValue = brightness;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    var now = DateTime(2026);
    final engine = FakeEngine()..paired = paired;
    if (table) engine.transferView = TransferView.table;
    final state = AppState(
      engine,
      pickFiles: () async => [],
      now: () => now = now.add(const Duration(seconds: 2)),
    );
    addTearDown(state.dispose);
    final key = GlobalKey();
    await _loadPictures(tester, _logos);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: SharelinkApp(state: state),
      ),
    );
    await state.refreshDevices();
    await prepare(tester, engine);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 2);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/$name.png').writeAsBytes(data!.buffer.asUint8List());
      // How much of the screen has the accent, give or take smooth edges.
      final raw = (await image.toByteData())!.buffer.asUint8List();
      final accent = appTheme(brightness).colorScheme.primary;
      final parts = [accent.r, accent.g, accent.b];
      var count = 0;
      for (var at = 0; at < raw.length; at += 4) {
        var near = true;
        for (var c = 0; c < 3; c++) {
          near &= (raw[at + c] - parts[c] * 255).abs() < 24;
        }
        if (near) count++;
      }
      final share = count * 400 / raw.length;
      await File('$_out/accent.txt').writeAsString(
        '${share.toStringAsFixed(2)}% $name\n',
        mode: FileMode.append,
      );
      expect(share, lessThan(5), reason: 'the accent is only for a few things');
    });
    debugDisableShadows = true;
    debugDefaultTargetPlatformOverride = null;
  });
}

Future<void> _transfers(WidgetTester tester, FakeEngine engine) async {
  void add(AppEvent e) => engine.sink.add(e);
  void start(int n, String peer, String text, int bytes, {bool? incoming}) =>
      add(
        event(
          EventKind.started,
          number: n,
          peer: peer,
          text: text,
          items: [
            switch (peer) {
              'Pixel 9' => 'id1',
              'Office laptop' => 'id2',
              _ => 'id3',
            },
          ],
          bytes: bytes,
          incoming: incoming ?? false,
        ),
      );
  add(
    event(
      EventKind.reachable,
      items: ['id1', 'id2'],
      links: [link(Medium.wifi), link(Medium.wifi)],
    ),
  );
  start(1, 'Office laptop', 'report-2026.pdf', 4200000, incoming: true);
  add(event(EventKind.finished, number: 1, items: ['/in/report-2026.pdf']));
  start(2, 'Living room tablet', '214 files', 1900000000);
  add(event(EventKind.progress, number: 2, bytes: 640000000));
  add(
    event(
      EventKind.paused,
      number: 2,
      text: 'the app was closed',
      canResume: true,
    ),
  );
  start(3, 'Office laptop', 'backup.tar', 88000000000);
  add(event(EventKind.failed, number: 3, text: 'the receiver declined'));
  start(4, 'Pixel 9', 'Holiday video.mp4', 3400000000, incoming: true);
  add(
    event(
      EventKind.link,
      number: 4,
      links: [link(Medium.wifi, address: '192.168.1.20')],
    ),
  );
  add(event(EventKind.progress, number: 4, bytes: 900000000));
  add(event(EventKind.progress, number: 4, bytes: 1100000000));
  await tester.pump();
  await tester.pump();
}

void main() {
  setUpAll(() async {
    await _loadFonts();
    await Directory(_out).create(recursive: true);
  });

  // The header in both modes in its real size, and its logo 8 times as large.
  testWidgets('logo', (tester) async {
    tester.view.physicalSize = const Size(390, 748) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await _loadPictures(tester, [
      ..._logos,
      for (final mode in Brightness.values)
        _artwork('logo-header-${mode.name}'),
    ]);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: Column(
            children: [
              for (final brightness in [Brightness.dark, Brightness.light])
                MediaQuery(
                  data: const MediaQueryData(),
                  child: Theme(
                    data: appTheme(brightness),
                    child: SizedBox(
                      height: Sizes.header,
                      child: AppBar(
                        title: const Row(
                          spacing: Gap.medium,
                          children: [
                            Mark(),
                            Text(
                              'Sharelink',
                              style: TextStyle(fontWeight: strong),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              for (final mode in [Brightness.dark, Brightness.light])
                ColoredBox(
                  color: appTheme(mode).colorScheme.surface,
                  child: SizedBox(
                    width: 390,
                    height: 318,
                    child: Center(
                      child: SizedBox.square(
                        dimension: Sizes.logo * 8,
                        child: Image(
                          image: _artwork('logo-header-${mode.name}'),
                          filterQuality: FilterQuality.medium,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    await _save(tester, key, 'logo');
  });

  // Android takes the two colors of a themed icon from the wallpaper. These are
  // like the ones in the owner's preview.
  testWidgets('launcher', (tester) async {
    tester.view.physicalSize = const Size(400, 220) * 2;
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    final [back, front, mono] = [
      for (final name in ['background', 'foreground', 'monochrome'])
        _layer(name),
    ];
    await _loadPictures(tester, [back, front, mono]);
    Widget layer(ImageProvider image, {Color? color}) =>
        Image(image: image, color: color, filterQuality: FilterQuality.medium);
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          home: ColoredBox(
            color: const Color(0xFF47474A),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _launcherIcon([
                  layer(back),
                  layer(front),
                ], BorderRadius.circular(80)),
                _launcherIcon([
                  const ColoredBox(color: Color(0xFF264134)),
                  layer(mono, color: const Color(0xFFBFE8D1)),
                ], BorderRadius.circular(40)),
              ],
            ),
          ),
        ),
      ),
    );
    await _save(tester, key, 'launcher');
  });

  _screen('welcome', _phone, (_, _) async {}, paired: []);
  _screen('phone', _phone, _transfers);
  _screen('phone-dark', _phone, _transfers, brightness: Brightness.dark);
  _screen('desktop', _desktop, _transfers);
  _screen('desktop-dark', _desktop, _transfers, brightness: Brightness.dark);
  Future<void> transfersTab(WidgetTester tester, FakeEngine engine) async {
    await _transfers(tester, engine);
    await openTab(tester, 'Transfers');
  }

  for (final (end, brightness) in [
    ('', Brightness.light),
    ('-dark', Brightness.dark),
  ]) {
    _screen('cards-phone$end', _phone, transfersTab, brightness: brightness);
    for (final (name, size, prepare) in [
      ('table-phone', _phone, transfersTab),
      ('table-desktop', _desktop, _transfers),
    ]) {
      _screen('$name$end', size, prepare, brightness: brightness, table: true);
    }
  }
  _screen(
    'table-phone-large-text',
    _phone,
    transfersTab,
    table: true,
    textScale: 2,
  );
  _screen('send', _phone, (tester, engine) async {
    await _transfers(tester, engine);
    await tester.tap(find.text('Send to several'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Pixel 9'));
  });
  _screen('history', _phone, (tester, engine) async {
    const pixel = Device(id: 'id1', name: 'Pixel 9');
    const laptop = Device(id: 'id2', name: 'Office laptop');
    final today = DateTime(2026, 1, 1, 14, 5);
    final before = DateTime(2025, 12, 30, 9, 30);
    engine.ended = [
      ended('Holiday video.mp4', time: today, device: pixel, path: '/in/a'),
      ended('report-2026.pdf', time: today, device: laptop, path: '/in/b'),
      ended('214 files', time: today, device: laptop, incoming: false),
      ended(
        'backup.tar',
        time: before,
        device: laptop,
        incoming: false,
        error: 'the receiver declined',
      ),
      ended('IMG_2041.jpg', time: before, device: pixel, path: '/in/c'),
      ended('Song.flac', time: before, device: pixel, path: '/in/d'),
    ];
    await tester.pump();
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
  });
  _screen('pair', _phone, (tester, engine) async {
    await tester.pump();
    await tester.tap(find.text('Pair a device'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    const found = [Device(id: 'id9', name: 'Amber Otter 17')];
    engine.sink.add(event(EventKind.nearby, devices: found));
    await tester.pump();
  });
  // The screen of the emulator in CI, without the system's bars, to see what
  // scripts/android-smoke.sh has to scroll to.
  _screen('pair-emulator', const Size(320, 568), (tester, engine) async {
    await tester.tap(find.text('Pair a device'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }, paired: []);
  for (final (end, size, brightness) in [
    ('phone', _phone, Brightness.light),
    ('phone-dark', _phone, Brightness.dark),
    ('desktop', _desktop, Brightness.light),
  ]) {
    _screen('get-$end', size, brightness: brightness, (tester, engine) async {
      await tester.tap(find.text('Pair a device'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Get Sharelink on another device'));
      await tester.pumpAndSettle();
    });
  }
  _screen('help', _phone, (tester, engine) async {
    await tester.tap(find.text('Pair a device'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text("Can't see your device?"));
    await tester.pumpAndSettle();
  });
  void lan(FakeEngine engine) => engine
    ..lanAccess = true
    ..address = '192.168.1.20'
    ..lanInfo = const LanInfo(
      active: true,
      port: 29417,
      problem: '',
      addresses: ['192.168.1.31:29417', '[fd00::1f]:29417'],
    );
  _screen('settings-address', _phone, (tester, engine) async {
    lan(engine);
    await openSettings(tester, 'Network');
    await tester.ensureVisible(find.text('Diagnostics'));
    await tester.pumpAndSettle();
  });
  Future<void> settings(WidgetTester tester, FakeEngine engine) =>
      openSettings(tester, 'Device');

  const dark = Brightness.dark;
  for (final (where, size) in [('phone', _phone), ('desktop', _desktop)]) {
    _screen('settings-$where-dark', size, settings, brightness: dark);
  }
  _screen('settings-desktop', _desktop, settings);
  _screen('settings-small-window', _smallWindow, settings);
  _screen('settings-large-text', _desktop, settings, textScale: 2);
  _screen('settings-phone', _phone, settings);
  _screen('settings-phone-landscape', _phoneFlat, settings);

  _screen('diagnostics', _phone, (tester, engine) async {
    await _transfers(tester, engine);
    engine.found = Diagnostics(
      problem: '',
      interfaces: const [
        NetworkInterface(
          name: 'wlan0',
          addresses: ['192.168.1.20'],
          problem: '',
        ),
      ],
      records: 2,
      lastRecord: DateTime(2026, 1, 1, 14, 5, 9).millisecondsSinceEpoch ~/ 1000,
    );
    await openSettings(tester, 'Network');
    await tester.ensureVisible(find.text('Diagnostics'));
    await tester.tap(find.text('Diagnostics'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).last, const Offset(0, -250));
    await tester.pumpAndSettle();
  });
  _screen('no-transfers', _desktop, (_, _) async {});
  _screen('no-transfers-dark', _desktop, (_, _) async {}, brightness: dark);
  _screen('no-devices', _desktop, _transfers, paired: []);
  _screen(
    'welcome-dark',
    _phone,
    (_, _) async {},
    paired: [],
    brightness: dark,
  );
  _screen('pair-dark', _phone, brightness: dark, (tester, engine) async {
    await tester.pump();
    await tester.tap(find.text('Pair a device'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  });
  _screen('details-address', _phone, (tester, engine) async {
    lan(engine);
    await tester.pump();
    await tester.tap(find.byTooltip('More for Pixel 9'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save and try'));
    await tester.pumpAndSettle();
  });
  // The line about updates: offered, running, ready, failed and the question.
  Future<void> newer(WidgetTester tester, FakeEngine engine) async {
    await _transfers(tester, engine);
    engine.onGitHub = const Updates(
      automatic: true,
      told: true,
      newer: '0.2.3',
      page: '',
      canInstall: true,
      installCommand: '',
    );
    final state = tester.widget<HomeScreen>(find.byType(HomeScreen)).state;
    await state.checkForUpdate();
    await tester.pump();
  }

  for (final (end, brightness) in [
    ('', Brightness.light),
    ('-dark', Brightness.dark),
  ]) {
    for (final (where, size) in [('phone', _phone), ('desktop', _desktop)]) {
      _screen('update-$where$end', size, newer, brightness: brightness);
    }
  }
  void step(String name, void Function(AppState state) change) =>
      _screen('update-$name', _phone, brightness: dark, (tester, engine) async {
        await newer(tester, engine);
        change(tester.widget<HomeScreen>(find.byType(HomeScreen)).state);
      });
  step(
    'downloading',
    (state) => state.update
      ..step = UpdateStep.downloading
      ..done = 9000000
      ..total = 24000000
      ..failed(''),
  );
  step(
    'ready',
    (state) => state.update
      ..step = UpdateStep.ready
      ..failed(''),
  );
  step(
    'failed',
    (state) => state.update.failed('Sharelink may not install updates'),
  );
  step('question', (state) {
    state
      ..updates = const Updates(
        automatic: true,
        told: false,
        newer: '',
        page: '',
        canInstall: false,
        installCommand: '',
      )
      ..notice =
          'Deleted 2 files (3.0 MB) that stopped arriving more than 7 days ago'
      ..hideNewVersion();
  });
  _screen('code', _phone, (tester, engine) async {
    engine.sink.add(
      event(
        EventKind.pairQuestion,
        number: 1,
        peer: 'Amber Otter 17',
        text: '482 913',
      ),
    );
    await tester.pump();
  });
}
