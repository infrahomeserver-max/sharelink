// Typing a pairing link on a phone, as the test in the emulator does it: it taps in the middle of
// what the screen reader calls the text field.
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';

import 'app_test.dart' show FakeCamera, emit, event, open, openPairing, phone;

/// Where a screen reader sees this.
Rect placeOf(SemanticsNode node) {
  var place = node.rect;
  for (SemanticsNode? n = node; n != null; n = n.parent) {
    final transform = n.transform;
    if (transform != null) place = MatrixUtils.transformRect(transform, place);
  }
  return place;
}

void main() {
  testWidgets('the link field takes the focus and keeps it', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    // With a camera, there is a button above the field, as on a phone.
    final engine = await open(tester, paired: [], camera: FakeCamera());
    await openPairing(tester);

    final field = find.byType(EditableText);
    bool focused() => tester.widget<EditableText>(field).focusNode.hasFocus;
    await Scrollable.ensureVisible(tester.element(field), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(focused(), false);

    final node = tester.getSemantics(field);
    expect(node.flagsCollection.isTextField, true);
    expect(node.label, 'Pairing link', reason: 'without the heading');
    final drawn = tester.getRect(find.byType(TextField));
    expect(
      drawn.inflate(1).contains(placeOf(node).topLeft) &&
          drawn.inflate(1).contains(placeOf(node).bottomRight),
      true,
      reason: '${placeOf(node)} is not inside the field, $drawn',
    );
    await tester.tapAt(placeOf(node).center);
    await tester.pump();
    expect(focused(), true, reason: 'after a tap');
    expect(tester.testTextInput.isVisible, true, reason: 'with a keyboard');

    // A device that appears nearby moves the field.
    await emit(tester, engine, event(EventKind.nearby, devices: [phone]));
    expect(find.text('Phone', skipOffstage: false), findsOneWidget);
    expect(focused(), true, reason: 'after a change of the list');

    await tester.enterText(field, 'sharelink://pair/1/a/b/192.168.1.20:1');
    await tester.ensureVisible(find.text('Pair'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pair'));
    await tester.pump();
    expect(
      engine.calls,
      contains('link sharelink://pair/1/a/b/192.168.1.20:1'),
    );
    semantics.dispose();
  });

  testWidgets('a small phone shows why a link does not work', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    await open(tester, paired: [], camera: FakeCamera());
    await openPairing(tester);
    await tester.enterText(find.byType(TextField), 'nonsense');
    final pair = find.widgetWithText(FilledButton, 'Pair');
    // At the bottom, where the start of the list is far away.
    await Scrollable.ensureVisible(tester.element(pair), alignment: 0);
    await tester.pumpAndSettle();
    await tester.tap(pair);
    await tester.pumpAndSettle();
    expect(
      find.textContaining('not a valid pairing link').hitTestable(),
      findsOneWidget,
    );
    // It is still there to be corrected.
    expect(find.text('nonsense', skipOffstage: false), findsOneWidget);
  });

  testWidgets('a screen reader reads a nearby device by itself', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final engine = await open(tester, paired: []);
    await openPairing(tester);
    await emit(tester, engine, event(EventKind.nearby, devices: [phone]));
    expect(tester.getSemantics(find.text('Phone')).label, 'Phone');
    expect(
      tester.getSemantics(find.text('Nearby devices')).label,
      'Nearby devices',
    );
    semantics.dispose();
  });
}
