// That much fits on one screen, and that fingers still hit every button.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/compact.dart';
import 'package:sharelink_app/device_info.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/theme.dart';
import 'package:sharelink_app/transfer_tile.dart';

import 'app_test.dart' show FakeEngine, emit, event, link, open, openTab;

const _phone = Size(390, 844);
const _computer = Size(1280, 720);

final _devices = [
  for (var i = 10; i < 40; i++)
    Device(
      id: 'id$i',
      name: 'Living room computer $i',
      system: DeviceSystem.linux,
    ),
];

Future<FakeEngine> _open(
  WidgetTester tester,
  Size size, {
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.view.reset);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  final now = DateTime(2026, 12, 24, 18);
  final engine = await open(tester, paired: _devices, now: () => now);
  final yesterday = now.subtract(const Duration(days: 1));
  engine.seen = [
    for (final device in _devices)
      LastSeen(id: device.id, time: yesterday.millisecondsSinceEpoch ~/ 1000),
  ];
  await emit(
    tester,
    engine,
    event(EventKind.reachable, items: ['id10'], links: [link(Medium.wifi)]),
  );
  return engine;
}

Future<void> _start(WidgetTester tester, FakeEngine engine, int count) async {
  for (var i = 1; i <= count; i++) {
    await emit(
      tester,
      engine,
      event(
        EventKind.started,
        number: i,
        peer: 'Office laptop',
        items: ['id11'],
        text: 'Holiday video $i.mp4',
        bytes: 3400000000,
        incoming: true,
      ),
    );
  }
  await tester.pumpAndSettle();
}

/// How many of these are on the screen as a whole.
int _whole(WidgetTester tester, Finder cards) {
  final height = tester.view.physicalSize.height;
  return [
    for (final card in cards.evaluate())
      tester.getRect(find.byWidget(card.widget)),
  ].where((r) => r.top >= 0 && r.bottom <= height).length;
}

void main() {
  for (final (where, size, devices, transfers, system) in [
    ('a phone', _phone, 11, 7, TargetPlatform.android),
    ('a computer', _computer, 12, 6, TargetPlatform.linux),
  ]) {
    testWidgets(
      '$where shows many devices and transfers',
      variant: TargetPlatformVariant({system}),
      (tester) async {
        final engine = await _open(tester, size);
        await _start(tester, engine, 12);
        final tiles = find.ancestor(
          of: find.byType(DeviceStatus),
          matching: find.byType(CompactCard),
        );
        expect(_whole(tester, tiles), greaterThanOrEqualTo(devices));
        if (size == _phone) await openTab(tester, 'Transfers');
        await tester.pumpAndSettle();
        final cards = find.byType(TransferTile);
        expect(_whole(tester, cards), greaterThanOrEqualTo(transfers));
      },
    );
  }

  testWidgets('a device is one row with a short status', (tester) async {
    await _open(tester, const Size(360, 740));
    expect(find.text('Linux · yesterday').hitTestable(), findsWidgets);
    final status = find.byType(DeviceStatus).first;
    expect(tester.getSize(status).height, lessThan(20));
    final tile = find.ancestor(of: status, matching: find.byType(CompactCard));
    expect(tester.getSize(tile).height, lessThanOrEqualTo(64));
  });

  testWidgets('a card of a transfer has at most three lines', (tester) async {
    final engine = await _open(tester, _phone);
    await openTab(tester, 'Transfers');
    await _start(tester, engine, 1);
    const long = 'the other device could not be reached for a long time now';
    int lines() => {
      for (final text
          in find
              .descendant(
                of: find.byType(TransferTile),
                matching: find.byWidgetPredicate((w) => w is RichText),
              )
              .evaluate())
        if (text.findAncestorWidgetOfExactType<Icon>() == null)
          tester.getRect(find.byWidget(text.widget)).center.dy.round() ~/ 10,
    }.length;
    for (final next in [
      event(EventKind.progress, number: 1, bytes: 1100000000),
      event(EventKind.waiting, number: 1),
      event(EventKind.paused, number: 1, text: long, canResume: true),
      event(EventKind.finished, number: 1),
    ]) {
      await emit(tester, engine, next);
      await tester.pumpAndSettle();
      expect(lines(), lessThanOrEqualTo(3), reason: next.kind.name);
      final card = tester.getSize(find.byType(TransferTile));
      expect(card.height, lessThanOrEqualTo(110), reason: next.kind.name);
    }
    final theme = Theme.of(tester.element(find.byType(TransferTile)));
    final sizes = [
      theme.textTheme.displaySmall,
      theme.textTheme.headlineMedium,
      theme.textTheme.bodySmall,
    ].map((s) => s!.fontSize!).toList();
    expect(sizes, [...sizes]..sort((a, b) => b.compareTo(a)));
    expect(sizes.first, lessThan(30));
  });

  testWidgets('fingers can hit everything on a phone', (tester) async {
    final engine = await _open(tester, _phone);
    await _start(tester, engine, 1);
    void check(Iterable<Finder> buttons) {
      for (final button in buttons) {
        expect(button, findsOneWidget);
        // The space around a button counts too.
        final touched = tester.getSize(button);
        expect(touched.height, greaterThanOrEqualTo(48), reason: '$button');
      }
    }

    final send = find.ancestor(
      of: find.text('Send').first,
      matching: find.bySubtype<FilledButton>(),
    );
    final name = find.ancestor(
      of: find.text('Living room computer 10'),
      matching: find.byType(InkWell),
    );
    check([
      find.widgetWithText(OutlinedButton, 'Send to several'),
      find.ancestor(
        of: find.text('Pair a device'),
        matching: find.bySubtype<FilledButton>(),
      ),
      send,
      name,
      for (final name in [
        'Settings',
        'History',
        'More for Living room computer 10',
      ])
        find.ancestor(
          of: find.byTooltip(name),
          matching: find.byType(IconButton),
        ),
      for (final name in ['Devices', 'Transfers'])
        find.widgetWithText(Tab, name),
    ]);
    await openTab(tester, 'Transfers');
    check([
      for (final icon in [Icons.pause, Icons.close])
        find.widgetWithIcon(IconButton, icon),
    ]);
  });

  testWidgets('empty lists are one line', (tester) async {
    await _open(tester, _phone);
    await openTab(tester, 'Transfers');
    final text = find.text('No transfers yet. Send a file to start.');
    final row = find.ancestor(of: text, matching: find.byType(Row)).first;
    expect(tester.getSize(row).height, lessThanOrEqualTo(Sizes.touch));
    expect(
      find.descendant(of: row, matching: find.byType(Mark)),
      findsOneWidget,
    );
  });

  testWidgets('large text moves the buttons below the name', (tester) async {
    final engine = await _open(tester, _phone, textScale: 2);
    await _start(tester, engine, 1);
    final name = tester.getRect(find.byType(DeviceStatus).first);
    final send = tester.getRect(find.text('Send').first);
    expect(send.top, greaterThan(name.bottom));
    await openTab(tester, 'Transfers');
    final details = find.text('From Office laptop · 0 B of 3.4 GB');
    expect(tester.widget<Text>(details).maxLines, null, reason: 'not cut off');
  });
}
