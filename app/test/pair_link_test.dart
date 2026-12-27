// Typing a pairing link on a phone, as the test in the emulator does it: it taps in the middle of
// what the screen reader calls the text field.
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';

import 'app_test.dart' show emit, event, open, openPairing, phone;

void main() {
  testWidgets('the link field takes the focus and keeps it', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final semantics = tester.ensureSemantics();
    final engine = await open(tester, paired: []);
    await openPairing(tester);

    final field = find.byType(EditableText);
    bool focused() => tester.widget<EditableText>(field).focusNode.hasFocus;
    await Scrollable.ensureVisible(tester.element(field), alignment: 0.5);
    await tester.pumpAndSettle();
    expect(focused(), false);

    var node = tester.getSemantics(field);
    expect(node.flagsCollection.isTextField, true);
    var place = node.rect;
    for (; node.parent != null; node = node.parent!) {
      final transform = node.transform;
      if (transform != null) {
        place = MatrixUtils.transformRect(transform, place);
      }
    }
    await tester.tapAt(place.center);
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
}
