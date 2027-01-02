import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:sharelink_app/app_state.dart';
import 'package:sharelink_app/device_info.dart';
import 'package:sharelink_app/device_list.dart';
import 'package:sharelink_app/help_screen.dart';
import 'package:sharelink_app/main.dart';
import 'package:sharelink_app/notifications.dart';
import 'package:sharelink_app/pair_screen.dart';
import 'package:sharelink_app/progress.dart';
import 'package:sharelink_app/scan_screen.dart';
import 'package:sharelink_app/src/rust/api/engine.dart';
import 'package:sharelink_app/start_attempt.dart';
import 'package:sharelink_app/start_problem.dart';
import 'package:sharelink_app/transfer_tile.dart';

const noUpdate = Updates(automatic: true, told: true, newer: '', page: '');
const newVersion = Updates(
  automatic: true,
  told: true,
  newer: '0.1.4',
  page: 'https://example.com/v0.1.4',
);

class FakeCamera implements QrCamera {
  final calls = <String>[];
  final pictures = StreamController<CameraPicture?>();
  late final _next = StreamIterator(pictures.stream);

  /// Why it does not open.
  String? problem;

  @override
  Future<void> open() async {
    calls.add('open');
    if (problem case final problem?) throw problem;
  }

  @override
  Future<CameraPicture?> next() async {
    await _next.moveNext();
    return _next.current;
  }

  @override
  Future<void> close() async => calls.add('close');

  /// See [FakeEngine.codes].
  void see(int width) => pictures.add(
    CameraPicture(
      grey: Uint8List(width * 2),
      width: width,
      height: 2,
      quarterTurns: 1,
    ),
  );
}

/// Stands in for the Rust core, and records what the app asks of it.
class FakeEngine implements AppEngine {
  final sink = StreamController<AppEvent>();
  final calls = <String>[];
  List<Device> paired = [];

  @override
  Stream<AppEvent> events() => sink.stream;

  @override
  Future<List<Device>> devices() async => paired;

  @override
  Future<OwnInvite> beginPairing() async {
    calls.add('begin');
    return const OwnInvite(
      link: 'sharelink://pair/1/abc/def',
      name: 'Blue Falcon 42',
    );
  }

  @override
  Future<void> endPairing() async => calls.add('end');

  @override
  Future<void> answer({required int question, required bool yes}) async =>
      calls.add('answer $question $yes');

  @override
  Future<int> send({required String to, required List<String> paths}) async {
    calls.add('send $to $paths');
    return 1;
  }

  @override
  Future<void> cancel({required int transfer}) async =>
      calls.add('cancel $transfer');

  @override
  Future<void> pause({required int transfer}) async =>
      calls.add('pause $transfer');

  @override
  Future<void> resume({required int transfer}) async =>
      calls.add('resume $transfer');

  @override
  Future<void> refresh() async => calls.add('refresh');

  /// Completes when the core has closed its connections.
  Future<void> closing = Future.value();

  @override
  Future<void> stop() {
    calls.add('stop');
    return closing;
  }

  Diagnostics found = const Diagnostics(
    problem: '',
    interfaces: [],
    records: 0,
  );

  @override
  Future<Diagnostics> diagnostics() async => found;

  Updates known = noUpdate;

  /// What GitHub would answer. A text is an error.
  Object onGitHub = noUpdate;

  @override
  Updates updates() => known;

  @override
  Future<void> setAutomaticUpdates({required bool enabled}) async {
    calls.add('automatic updates $enabled');
    known = Updates(
      automatic: enabled,
      told: true,
      newer: known.newer,
      page: known.page,
    );
  }

  /// Like the core, an automatic check asks only if it may.
  @override
  Future<Updates> checkForUpdate({required bool automatic}) async {
    if (automatic && !(known.told && known.automatic)) return known;
    asked++;
    await waitForGitHub?.future;
    final answer = onGitHub;
    if (answer is! Updates) throw answer;
    return known = answer;
  }

  /// GitHub answers once this completes. Null for at once.
  Completer<void>? waitForGitHub;

  /// How often GitHub was asked.
  int asked = 0;

  @override
  Future<void> unpair({required String id}) async {
    calls.add('unpair $id');
    paired = [...paired.where((d) => d.id != id)];
  }

  @override
  Future<String> pairWithLink({required String link}) async {
    calls.add('link $link');
    throw 'this is not a valid pairing link';
  }

  /// What the core finds in pictures, by their width.
  static const codes = {
    2: ScannedCode(found: false, link: ''),
    4: ScannedCode(found: true, link: ''),
    6: ScannedCode(found: true, link: 'sharelink://scanned'),
  };

  @override
  Future<ScannedCode> readCode({
    required List<int> grey,
    required int width,
    required int height,
  }) async => codes[width]!;

  @override
  Future<String> pairNearby({required String id}) async {
    calls.add('nearby $id');
    return 'x';
  }

  List<String> unsent = [];

  @override
  Future<List<String>> unsentPaths() async => unsent;

  List<LastSeen> seen = [];

  @override
  List<LastSeen> lastSeen() => seen;

  List<HistoryItem> ended = [];

  @override
  Future<List<HistoryItem>> history() async => ended;

  @override
  Future<void> clearHistory() async {
    calls.add('clear history');
    ended = [];
  }

  @override
  Future<void> showInFolder({required String path}) async {
    if (path.contains('gone')) throw 'the file was moved or deleted';
    calls.add('show $path');
  }

  @override
  String version() => '0.1.1 (build 1234567)';

  @override
  Future<void> openPage({required String url}) async => calls.add('open $url');

  bool lanAccess = false;
  Appearance appearance = Appearance.system;
  TransferView transferView = TransferView.cards;

  @override
  AppSettings settings() => AppSettings(
    name: 'Desk',
    folder: '/in',
    reduceAnimations: false,
    lanAccess: lanAccess,
    appearance: appearance,
    transferView: transferView,
  );

  @override
  Future<void> setSettings({required AppSettings settings}) async {
    if (settingsProblem.isNotEmpty) throw settingsProblem;
    lanAccess = settings.lanAccess;
    appearance = settings.appearance;
    transferView = settings.transferView;
    final theme = appearance == Appearance.system ? '' : ' ${appearance.name}';
    final table = transferView == TransferView.table ? ' table' : '';
    calls.add(
      'settings ${settings.name} ${settings.folder} '
      '${settings.reduceAnimations}${lanAccess ? ' lan' : ''}$theme$table',
    );
  }

  /// Why settings cannot be saved. Empty if they can.
  String settingsProblem = '';

  LanInfo lanInfo = const LanInfo(
    active: false,
    port: 29417,
    problem: '',
    addresses: [],
  );

  @override
  Future<LanInfo> lan() async => lanInfo;

  String address = '';

  /// Why the device does not answer at its address.
  String? silent;

  @override
  Future<String> savedAddress({required String id}) async => address;

  @override
  Future<void> setAddress({required String id, required String address}) async {
    if (address == 'nonsense') throw 'this is not an address';
    calls.add('address $id $address');
    this.address = address.isEmpty ? '' : '$address:29417';
  }

  @override
  Future<void> tryAddress({required String id}) async {
    calls.add('try $id');
    if (silent case final silent?) throw silent;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

AppEvent event(
  EventKind kind, {
  int number = 0,
  String peer = '',
  String text = '',
  List<String> items = const [],
  int count = 0,
  int bytes = 0,
  bool incoming = false,
  bool canResume = false,
  List<Device> devices = const [],
  List<Link> links = const [],
}) => AppEvent(
  canResume: canResume,
  kind: kind,
  links: links,
  number: number,
  peer: peer,
  text: text,
  items: items,
  count: count,
  bytes: bytes,
  incoming: incoming,
  devices: devices,
);

/// Without an address, for a device that is only seen.
Link link(
  Medium medium, {
  String address = '',
  double roundTripMs = 4.25,
  int bytesPerSecond = 0,
  Limit limit = Limit.unclear,
}) => Link(
  medium: medium,
  address: address,
  roundTripMs: roundTripMs,
  shortestRoundTripMs: 4.25,
  lostPercent: 0.13,
  bytesPerSecond: bytesPerSecond,
  limit: limit,
);

const phone = Device(id: 'id1', name: 'Phone');

HistoryItem ended(
  String label, {
  required DateTime time,
  bool incoming = true,
  String error = '',
  Device device = phone,
  String path = '',
}) => HistoryItem(
  time: time.millisecondsSinceEpoch ~/ 1000,
  incoming: incoming,
  error: error,
  total: 2000000,
  peer: device.name,
  peerId: device.id,
  label: label,
  path: path,
);

class FakeNotifications implements PhoneNotifications {
  /// Presses a button of a notification.
  late void Function(String button, int number) press;

  List<TransferNote> transfers = const [];
  List<OfferNote> offers = const [];

  /// How often the transfers were shown anew.
  int updates = 0;

  /// What kept the phone awake, without the progress. Null for nothing.
  final List<String?> services = [];

  /// Whether Android would have to ask the user.
  bool missing = false;
  final List<bool> answers = [];

  @override
  Future<void> showTransfers(List<TransferNote> notes) async {
    transfers = notes;
    updates++;
    final text = notes.isEmpty
        ? null
        : notes.map((n) => '${n.title} ${n.text}').join(', ');
    if (services.isEmpty || services.last != text) services.add(text);
  }

  @override
  Future<void> showOffers(List<OfferNote> notes) async => offers = notes;

  @override
  Future<bool> mustAsk() async => missing;

  @override
  Future<void> answer({required bool yes}) async {
    answers.add(yes);
    missing = false;
  }
}

/// In a window where devices and transfers are side by side, unless the test has
/// set another size.
Future<FakeEngine> open(
  WidgetTester tester, {
  List<Device> paired = const [phone],
  Future<void> Function(List<String>)? publish,
  FakeNotifications? notifications,
  Future<void> Function(List<String>)? cleanCopies,
  Future<void> Function()? showDownloads,
  DateTime Function() now = DateTime.now,
  Future<List<String>> Function()? pickFiles,
  Future<List<String>> Function()? takeShared,
  void Function(AppState)? onState,
  Updates known = noUpdate,
  Object onGitHub = noUpdate,
  QrCamera? camera,
}) async {
  if (tester.view.physicalSize == const Size(800, 600) * 3) {
    tester.view.physicalSize = const Size(1180, 760) * 3;
    addTearDown(tester.view.resetPhysicalSize);
  }
  final engine = FakeEngine()
    ..paired = paired
    ..known = known
    ..onGitHub = onGitHub;
  final state = AppState(
    engine,
    cleanCopies: cleanCopies,
    showDownloads: showDownloads,
    now: now,
    pickFiles: pickFiles ?? () async => ['/a', '/b'],
    pickFolder: () async => '/new',
    canChangeReceiveFolder: publish == null,
    publish: publish,
    notifications: notifications,
    takeShared: takeShared,
    camera: camera,
  );
  notifications?.press = state.notificationPressed;
  onState?.call(state);
  addTearDown(state.dispose);
  // Like the real start, which shows the app only once the devices are known.
  await state.refreshDevices();
  await tester.pumpWidget(SharelinkApp(state: state));
  await tester.pump();
  return engine;
}

Future<void> emit(WidgetTester tester, FakeEngine engine, AppEvent e) async {
  engine.sink.add(e);
  await tester.pump();
  await tester.pump();
}

Future<void> openTab(WidgetTester tester, String name) async {
  final tab = find.widgetWithText(Tab, name);
  await tester.ensureVisible(tab);
  await tester.pumpAndSettle();
  // With huge text, a tab can be wider than the window.
  final window = tester.view.physicalSize / tester.view.devicePixelRatio;
  final visible = (Offset.zero & window).intersect(tester.getRect(tab));
  await tester.tapAt(visible.center);
  await tester.pumpAndSettle();
}

/// Opens the settings and scrolls to a group.
Future<void> openSettings(WidgetTester tester, String group) async {
  await tester.tap(find.byTooltip('Settings'));
  await tester.pumpAndSettle();
  await tester.ensureVisible(find.text(group));
  await tester.pumpAndSettle();
}

Future<void> openDiagnostics(WidgetTester tester) async {
  await openSettings(tester, 'Network');
  await tester.ensureVisible(find.text('Diagnostics'));
  await tester.tap(find.text('Diagnostics'));
  await tester.pumpAndSettle();
}

Future<void> openPairing(WidgetTester tester) async {
  await tester.tap(find.text('Pair a device'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('without devices, offers to pair', (tester) async {
    final engine = await open(tester, paired: []);
    await openPairing(tester);
    expect(find.byType(PairScreen), findsOneWidget);
    expect(engine.calls, ['begin']);
    expect(find.textContaining('"Blue Falcon 42"'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(engine.calls, ['begin', 'end'], reason: 'pairing is off again');
  });

  testWidgets('sends chosen files and shows progress', (tester) async {
    final engine = await open(tester);
    await tester.tap(find.text('Send'));
    await tester.pump();
    expect(engine.calls, ['send id1 [/a, /b]']);

    final started = event(
      EventKind.started,
      number: 1,
      peer: 'Phone',
      text: '2 files',
      bytes: 2000000,
    );
    final progress = event(EventKind.progress, number: 1, bytes: 500000);
    await emit(tester, engine, started);
    await emit(tester, engine, progress);
    const details = 'To Phone · 500 kB of 2.0 MB';
    expect(find.text(details), findsOneWidget);
    final bar = tester.widget<ProgressBar>(find.byType(ProgressBar));
    expect(bar.fraction, 0.25);

    await emit(tester, engine, event(EventKind.waiting, number: 1));
    expect(
      find.byTooltip('Interrupted at 500 kB of 2.0 MB. Waiting for Phone'),
      findsOneWidget,
    );
    await emit(tester, engine, started);
    expect(find.text(details), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel 2 files'));
    expect(engine.calls.last, 'cancel 1');

    await emit(tester, engine, event(EventKind.finished, number: 1));
    expect(find.text('To Phone · 2.0 MB'), findsOneWidget);
    for (final (button, left) in [
      ('Cancel', findsOneWidget),
      ('Clear', findsNothing),
    ]) {
      await tester.tap(find.text('Clear finished'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      expect(find.text('2 files'), left);
    }
  });

  testWidgets('the receiver can ask the sender to continue', (tester) async {
    final engine = await open(tester);
    final resume = find.byTooltip('Continue a.zip');
    const at = '500 kB of 2.0 MB';
    for (final next in [
      event(
        EventKind.started,
        number: 1,
        peer: 'Laptop',
        text: 'a.zip',
        bytes: 2000000,
        incoming: true,
      ),
      event(EventKind.progress, number: 1, bytes: 500000),
      event(EventKind.paused, number: 1, canResume: true),
    ]) {
      await emit(tester, engine, next);
    }
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('From Laptop · $at'), findsOneWidget);
    expect(find.byTooltip('Paused at $at'), findsOneWidget);
    await tester.tap(resume);
    expect(engine.calls.last, 'resume 1');

    // It is being tried, which only the X ends.
    await emit(tester, engine, event(EventKind.waiting, number: 1));
    expect(find.text('Waiting for Laptop'), findsOneWidget);
    expect(
      find.byTooltip('Interrupted at $at. Waiting for Laptop'),
      findsOneWidget,
    );
    expect(resume, findsNothing);
    expect(find.byTooltip('Cancel a.zip'), findsOneWidget);

    // What the sender answered.
    for (final (text, canResume) in [
      ('Paused on Laptop', true),
      ('Laptop no longer has it. Send it again on Laptop', false),
    ]) {
      await emit(
        tester,
        engine,
        event(EventKind.paused, number: 1, text: text, canResume: canResume),
      );
      expect(find.text(text), findsOneWidget);
      expect(find.byTooltip('$at. $text'), findsOneWidget);
      expect(resume, canResume ? findsOneWidget : findsNothing);
    }

    // After a lost connection too.
    await emit(
      tester,
      engine,
      event(EventKind.waiting, number: 1, canResume: true),
    );
    expect(resume, findsOneWidget);
    await emit(
      tester,
      engine,
      event(EventKind.progress, number: 1, bytes: 600000),
    );
    expect(resume, findsNothing);
  });

  testWidgets('a receiver cannot ask an older sender', (tester) async {
    final engine = await open(tester);
    for (final incoming in [false, true]) {
      final number = incoming ? 2 : 1;
      final started = event(
        EventKind.started,
        number: number,
        peer: 'Phone',
        text: 'file $number',
        bytes: 2000000,
        incoming: incoming,
      );
      await emit(tester, engine, started);
      await emit(
        tester,
        engine,
        event(EventKind.progress, number: number, bytes: 500000),
      );
      await tester.tap(find.byTooltip('Pause file $number'));
      expect(engine.calls.last, 'pause $number');
      await emit(
        tester,
        engine,
        event(EventKind.paused, number: number, canResume: !incoming),
      );
      expect(find.byTooltip('Pause file $number'), findsNothing);
      if (incoming) {
        expect(find.byTooltip('Continue file 2'), findsNothing);
        expect(
          find.text('From Phone · continues when it is sent again'),
          findsOneWidget,
        );
        expect(
          find.byTooltip(
            'Paused at 500 kB of 2.0 MB. Continues when Phone sends it again',
          ),
          findsOneWidget,
        );
      } else {
        await tester.tap(find.byTooltip('Continue file 1'));
        expect(engine.calls.last, 'resume 1');
      }
      expect(find.byTooltip('Cancel file $number'), findsOneWidget);
    }
  });

  testWidgets('tells the user that old unfinished files were deleted', (
    tester,
  ) async {
    final engine = await open(tester);
    final removed = event(EventKind.removedOld, count: 2, bytes: 3000000);
    await emit(tester, engine, removed);
    expect(find.textContaining('Deleted 2 files (3.0 MB)'), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pump();
    expect(find.textContaining('Deleted'), findsNothing);
  });

  testWidgets('asks before receiving, without a preselected answer', (
    tester,
  ) async {
    final engine = await open(tester);
    final offer = event(
      EventKind.offerQuestion,
      number: 7,
      peer: 'Phone',
      items: ['one.jpg', 'two.jpg'],
      count: 5,
      bytes: 1234567,
    );
    await emit(tester, engine, offer);
    expect(find.text('Phone wants to send you 5 files'), findsOneWidget);
    expect(find.text('1.2 MB in total'), findsOneWidget);
    expect(find.text('and 3 more'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    expect(engine.calls, isEmpty);

    await tester.tap(find.text('Accept'));
    await tester.pump();
    expect(engine.calls, ['answer 7 true']);
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('questions wait their turn, and close with the other device', (
    tester,
  ) async {
    final engine = await open(tester);
    for (final n in [1, 2]) {
      final question = event(
        EventKind.pairQuestion,
        number: n,
        peer: 'Device $n',
      );
      await emit(tester, engine, question);
    }
    expect(find.text('Pair with "Device 1"?'), findsOneWidget);
    await emit(tester, engine, event(EventKind.questionClosed, number: 1));
    expect(find.text('Pair with "Device 2"?'), findsOneWidget);
    await tester.tap(find.text('Do not pair'));
    await tester.pump();
    expect(engine.calls, ['answer 2 false']);
  });

  testWidgets('pairs with a nearby device by comparing a code', (tester) async {
    final engine = await open(tester, paired: []);
    await openPairing(tester);
    await emit(tester, engine, event(EventKind.nearby, devices: [phone]));
    await tester.tap(find.text('Phone'));
    await tester.pump();
    expect(engine.calls, ['begin', 'nearby id1']);
    await emit(
      tester,
      engine,
      event(EventKind.pairQuestion, number: 3, peer: 'Phone', text: '123 456'),
    );
    expect(find.text('123 456'), findsOneWidget);
    await tester.tap(find.text('It matches'));
    expect(engine.calls.last, 'answer 3 true');

    engine.paired = [phone];
    await emit(tester, engine, event(EventKind.paired, peer: 'Phone'));
    await tester.pumpAndSettle();
    expect(find.byType(PairScreen), findsNothing);
    expect(find.text('Paired with Phone'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('shows why a link does not work', (tester) async {
    await open(tester, paired: []);
    await openPairing(tester);
    await tester.enterText(find.byType(TextField), 'nonsense');
    await tester.tap(find.widgetWithText(FilledButton, 'Pair'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('not a valid pairing link'), findsOneWidget);
  });

  testWidgets('computers have no scanner', (tester) async {
    await open(tester, paired: []);
    await openPairing(tester);
    expect(find.text('Scan QR'), findsNothing);
  });

  /// The scanner shows a moving circle until the first picture is drawn, so
  /// this cannot wait until nothing moves.
  Future<void> openScanner(WidgetTester tester) async {
    await tester.tap(find.text('Scan QR'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('uses the camera only from "Scan QR" until it has a link', (
    tester,
  ) async {
    final camera = FakeCamera();
    final engine = await open(tester, paired: [], camera: camera);
    await openPairing(tester);
    expect(camera.calls, isEmpty);

    await openScanner(tester);
    expect(camera.calls, ['open']);
    camera.see(2);
    await tester.pump();
    expect(find.textContaining('Point the camera'), findsOneWidget);
    camera.see(4);
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('not a pairing code'), findsOneWidget);
    expect(engine.calls, ['begin']);

    camera.see(6);
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsNothing);
    expect(camera.calls, ['open', 'close']);
    expect(engine.calls, ['begin', 'link sharelink://scanned']);
    // What the core says about the link is shown like for a typed one.
    expect(find.textContaining('not a valid pairing link'), findsOneWidget);
  });

  testWidgets('leaving the scanner turns the camera off', (tester) async {
    final camera = FakeCamera();
    final engine = await open(tester, paired: [], camera: camera);
    await openPairing(tester);
    await openScanner(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 10));
    expect(find.byType(ScanScreen), findsOneWidget, reason: 'still moving');
    expect(camera.calls, ['open', 'close'], reason: 'at once');
    await tester.pumpAndSettle();
    // Not again, since the scanner could be open again by now.
    expect(camera.calls, ['open', 'close']);
    // A picture that was on its way.
    camera.see(6);
    await tester.pumpAndSettle();
    expect(find.byType(PairScreen), findsOneWidget);
    expect(engine.calls, ['begin']);
  });

  testWidgets('the scanner closes when the camera does', (tester) async {
    final camera = FakeCamera();
    await open(tester, paired: [], camera: camera);
    await openPairing(tester);
    await openScanner(tester);
    camera.pictures.add(null);
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsNothing);
    expect(find.byType(PairScreen), findsOneWidget);
  });

  testWidgets('says why the camera cannot be used', (tester) async {
    final camera = FakeCamera()..problem = 'Sharelink may not use the camera';
    await open(tester, paired: [], camera: camera);
    await openPairing(tester);
    await openScanner(tester);
    expect(find.text('Sharelink may not use the camera'), findsOneWidget);
  });

  testWidgets('pairing from the other side closes the scanner too', (
    tester,
  ) async {
    final camera = FakeCamera();
    final engine = await open(tester, paired: [], camera: camera);
    await openPairing(tester);
    await openScanner(tester);
    engine.paired = [phone];
    await emit(tester, engine, event(EventKind.paired, peer: 'Phone'));
    await tester.pumpAndSettle();
    expect(find.byType(ScanScreen), findsNothing);
    expect(find.byType(PairScreen), findsNothing);
    expect(find.text('Send'), findsOneWidget);
    expect(camera.calls, ['open', 'close']);
  });

  group('pairing a device with a name that is known', () {
    const old = Device(id: '0ld0000000ff', name: 'Phone');
    const fresh = Device(id: 'fre5h00000ff', name: 'Phone');
    const other = Device(id: '07her00000ff', name: 'Laptop');
    const question = 'This looks like your old Phone. Replace it?';

    Future<FakeEngine> pair(
      WidgetTester tester, {
      List<Device> known = const [old, other],
      List<String> nearby = const [],
      DateTime Function() now = DateTime.now,
    }) async {
      final engine = await open(tester, paired: known, now: now);
      final seen = event(
        EventKind.reachable,
        items: nearby,
        links: [for (final _ in nearby) link(Medium.wifi)],
      );
      await emit(tester, engine, seen);
      engine.paired = [...known.where((d) => d.id != fresh.id), fresh];
      await emit(
        tester,
        engine,
        event(EventKind.paired, peer: 'Phone', items: [fresh.id]),
      );
      await tester.pumpAndSettle();
      return engine;
    }

    testWidgets('replaces the old one only if the user agrees', (tester) async {
      final engine = await pair(tester);
      expect(find.text(question), findsOneWidget);
      expect(engine.calls, isEmpty);
      await tester.tap(find.text('Replace'));
      await tester.pumpAndSettle();
      expect(engine.calls, ['unpair ${old.id}']);
      expect(find.text(question), findsNothing);
      expect(find.text('Phone'), findsOneWidget);
    });

    testWidgets('keeps both otherwise', (tester) async {
      final engine = await pair(tester);
      await tester.tap(find.text('Keep both'));
      await tester.pumpAndSettle();
      expect(engine.calls, isEmpty);
      expect(find.text(question), findsNothing);
      expect(find.text('Phone'), findsNWidgets(2));
      expect(find.textContaining('ID '), findsNothing);
      // Tells them apart.
      final shown = <String>{};
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('More for Phone').at(i));
        await tester.pumpAndSettle();
        final id = tester.widget<Text>(find.textContaining('ID '));
        shown.add(id.data!);
        await tester.tapAt(Offset.zero);
        await tester.pumpAndSettle();
      }
      expect(shown, {'ID 0ld00000', 'ID fre5h000'});
    });

    testWidgets('does not ask if the other one is there', (tester) async {
      var now = DateTime(2026);
      final engine = await pair(tester, nearby: [old.id], now: () => now);
      expect(find.text(question), findsNothing);
      // Nor when it leaves much later, since both are in use.
      now = now.add(const Duration(minutes: 4));
      await emit(tester, engine, event(EventKind.reachable));
      await tester.pumpAndSettle();
      expect(find.text(question), findsNothing);
    });

    testWidgets('asks once the old one is found to be gone', (tester) async {
      var now = DateTime(2026);
      final engine = await pair(tester, nearby: [old.id], now: () => now);
      expect(find.text(question), findsNothing);
      now = now.add(const Duration(minutes: 2));
      await emit(tester, engine, event(EventKind.reachable));
      expect(find.text(question), findsOneWidget);
    });

    testWidgets('does not ask about the same device or another name', (
      tester,
    ) async {
      await pair(tester, known: [fresh, other]);
      expect(find.text(question), findsNothing);
    });

    testWidgets('stops asking when the old one appears', (tester) async {
      final engine = await pair(tester);
      final seen = event(
        EventKind.reachable,
        items: [old.id],
        links: [link(Medium.wifi)],
      );
      await emit(tester, engine, seen);
      expect(find.text(question), findsNothing);
      await emit(tester, engine, event(EventKind.reachable));
      expect(find.text(question), findsNothing);
      expect(engine.calls, isEmpty);
    });
  });

  testWidgets('removes all offline devices only after asking', (tester) async {
    final engine = await open(
      tester,
      paired: const [
        Device(id: 'here', name: 'Here'),
        Device(id: 'off1', name: 'Old one'),
        Device(id: 'off2', name: 'Old two'),
      ],
    );
    Future<void> nearby(List<String> ids) async {
      final links = [for (final _ in ids) link(Medium.wifi)];
      final seen = event(EventKind.reachable, items: ids, links: links);
      await emit(tester, engine, seen);
      await tester.pumpAndSettle();
    }

    Future<void> choose() async {
      await tester.tap(find.byTooltip('More for Here'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove all offline devices'));
      await tester.pumpAndSettle();
    }

    await nearby(['here']);
    await choose();
    expect(find.text('Remove 2 offline devices?'), findsOneWidget);
    expect(find.textContaining('Old one, Old two'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty);

    // One comes back while the question is open. It must stay.
    await choose();
    await nearby(['here', 'off2']);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['unpair off1']);

    // Nothing is left to remove.
    await choose();
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('removes a device only after asking', (tester) async {
    final engine = await open(tester);
    await tester.tap(find.byTooltip('More for Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove device'));
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['unpair id1']);
    expect(find.text('Pair your first device'), findsOneWidget);
  });

  testWidgets('keeps a device that removed this one, but sends nothing to it', (
    tester,
  ) async {
    const phone = Device(id: 'id1', name: 'Phone');
    const gone = Device(id: 'id1', name: 'Phone', removedUs: true);
    const laptop = Device(id: 'id2', name: 'Laptop');
    final engine = await open(tester, paired: [phone, laptop]);
    final removed = find.text('Removed you');
    expect(removed, findsNothing);

    // Also if it was already chosen.
    await tester.tap(find.text('Send to several'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Phone'));
    engine.paired = [gone, laptop];
    await emit(tester, engine, event(EventKind.devicesChanged));
    await tester.pumpAndSettle();
    final choose = find.widgetWithText(FilledButton, 'Choose files');
    expect(tester.widget<FilledButton>(choose).onPressed, isNull);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(removed, findsOneWidget);
    final send = find.widgetWithText(FilledButton, 'Send');
    final buttons = tester.widgetList<FilledButton>(send);
    // The laptop comes first, by name.
    expect(buttons.map((b) => b.onPressed != null), [true, false]);

    // Until the user removes it.
    await tester.tap(find.byTooltip('More for Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove device'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['unpair id1']);
  });

  testWidgets('shows the system, version and new name of a device', (
    tester,
  ) async {
    final engine = await open(tester);
    expect(find.byIcon(Icons.devices), findsOneWidget, reason: 'not known');
    const icons = {
      DeviceSystem.linux: Icons.terminal,
      DeviceSystem.windows: Icons.window,
      DeviceSystem.macOs: Icons.laptop_mac,
      DeviceSystem.android: Icons.android,
    };
    for (final MapEntry(key: system, value: icon) in icons.entries) {
      engine.paired = [
        Device(id: 'id1', name: 'New', system: system, version: '0.1.0-rc.2'),
      ];
      await emit(tester, engine, event(EventKind.devicesChanged));
      expect(find.byIcon(icon), findsOneWidget);
    }
    // In words too, since not everyone knows each icon.
    expect(find.text('Android · not seen yet'), findsOneWidget);
    expect(find.text('New'), findsOneWidget);
    final here = event(
      EventKind.reachable,
      items: ['id1'],
      links: [link(Medium.wifi)],
    );
    await emit(tester, engine, here);
    expect(find.text('Android · Nearby'), findsOneWidget);
    await tester.tap(find.byTooltip('More for New'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Android'), findsOneWidget);
    expect(find.text('0.1.0-rc.2'), findsOneWidget);
    expect(find.text('Not known yet'), findsNothing);
  });

  testWidgets('reduces animations at once', (tester) async {
    await open(tester);
    await openSettings(tester, 'Look');
    await tester.ensureVisible(find.text('Reduce animations'));
    await tester.pump();
    await tester.tap(find.text('Reduce animations'));
    await tester.pumpAndSettle();
    final context = tester.element(find.text('Reduce animations'));
    expect(MediaQuery.disableAnimationsOf(context), true);
  });

  Future<void> switchLan(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Connect by address'));
    await tester.pump();
    await tester.tap(find.text('Connect by address'));
    await tester.pumpAndSettle();
  }

  testWidgets('connecting by address is off until it is turned on', (
    tester,
  ) async {
    final engine = await open(tester);
    await openSettings(tester, 'Network');
    expect(find.textContaining('29417'), findsNothing);
    expect(engine.calls, isEmpty);
    await switchLan(tester);
    // Says what the next start opens.
    expect(find.textContaining('UDP port 29417'), findsOneWidget);
    expect(find.textContaining('Only paired devices'), findsOneWidget);
    expect(find.textContaining('after a restart'), findsOneWidget);
    expect(engine.calls, ['settings Desk /in false lan']);
    await switchLan(tester);
    expect(find.textContaining('29417'), findsNothing);
    expect(engine.calls.last, 'settings Desk /in false');
  });

  testWidgets('shows the address of this device for copying', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    final engine = await open(tester);
    engine
      ..lanAccess = true
      ..lanInfo = const LanInfo(
        active: true,
        port: 29417,
        problem: '',
        addresses: ['192.168.1.20:29417'],
      );
    await openSettings(tester, 'Network');
    expect(find.text('192.168.1.20:29417'), findsOneWidget);
    expect(find.textContaining('after a restart'), findsNothing);
    final copy = find.byTooltip('Copy 192.168.1.20:29417');
    await tester.ensureVisible(copy);
    await tester.pump();
    await tester.tap(copy);
    await tester.pump();
    expect(copied, '192.168.1.20:29417');

    // The port stays open until the restart.
    await switchLan(tester);
    expect(find.textContaining('after a restart'), findsOneWidget);
  });

  testWidgets('says why this device has no address', (tester) async {
    final engine = await open(tester);
    engine
      ..lanAccess = true
      ..lanInfo = const LanInfo(
        active: false,
        port: 29417,
        problem: 'UDP port 29417 cannot be used',
        addresses: [],
      );
    await openSettings(tester, 'Network');
    expect(find.textContaining('cannot be used'), findsOneWidget);
  });

  Future<void> openDetails(WidgetTester tester) async {
    await tester.tap(find.byTooltip('More for Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
  }

  testWidgets('takes the address of a paired device, and tries it', (
    tester,
  ) async {
    final engine = await open(tester);
    await openDetails(tester);
    expect(find.text('Save and try'), findsNothing, reason: 'it is off');
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    engine.lanAccess = true;
    await openDetails(tester);
    Future<void> save(String address) async {
      await tester.enterText(find.byType(TextField), address);
      await tester.ensureVisible(find.text('Save and try'));
      await tester.pump();
      await tester.tap(find.text('Save and try'));
      await tester.pumpAndSettle();
    }

    await save('nonsense');
    expect(find.text('this is not an address'), findsOneWidget);
    expect(engine.calls, isEmpty);

    await save('10.0.0.7');
    expect(engine.calls, ['address id1 10.0.0.7', 'try id1']);
    expect(find.text('Saved. Phone answers there.'), findsOneWidget);
    // As it was understood, with the port.
    expect(find.text('10.0.0.7:29417'), findsOneWidget);

    engine.silent = 'the device does not answer at this address';
    await save('10.0.0.8');
    expect(find.textContaining('Saved, but the device'), findsOneWidget);

    engine.calls.clear();
    await save('');
    expect(engine.calls, ['address id1 '], reason: 'nothing to try');
    expect(find.text('Address removed'), findsOneWidget);
  });

  testWidgets('helps when a device is not seen', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final engine = await open(tester, paired: []);
    await tester.ensureVisible(find.text('Pair a device'));
    await tester.pumpAndSettle();
    await openPairing(tester);
    await tester.ensureVisible(find.byType(HelpButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(HelpButton));
    await tester.pumpAndSettle();
    for (final title in [
      'Are both on the same network?',
      'Does a firewall block it?',
      'Does the Wi-Fi keep devices apart?',
      'Pair with the code or link',
      'Connect by address',
      'Show diagnostics',
    ]) {
      await tester.scrollUntilVisible(
        find.text(title),
        200,
        scrollable: find.byType(Scrollable).last,
      );
    }
    // It only explains, and changes nothing.
    expect(engine.calls, ['begin']);
  });

  testWidgets('progress glides, at most 30 times a second', (tester) async {
    var builds = 0;
    final shown = <double>[];
    Future<void> show(double value, {bool still = false}) => tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(disableAnimations: still),
        child: SmoothValue(
          value: value,
          closeEnough: 0.001,
          builder: (_, value) {
            builds++;
            shown.add(value);
            return const SizedBox();
          },
        ),
      ),
    );
    await show(0);
    await show(1);
    builds = 0;
    // A screen with 120 frames per second, for half a second.
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(microseconds: 8333));
    }
    expect(builds, inInclusiveRange(5, 15));
    await tester.pumpAndSettle();
    expect(shown.last, 1);
    expect(shown, [...shown]..sort(), reason: 'never goes back or too far');
    expect(shown.any((v) => v > 0.1 && v < 0.9), true);

    shown.clear();
    await show(0.5, still: true);
    expect(shown, [0.5], reason: 'jumps without animations');
    expect(tester.binding.hasScheduledFrame, false);
  });

  test('a percentage has two decimals', () {
    expect(formatPercent(0), '0.00%');
    expect(formatPercent(0.199), '19.90%');
    expect(formatPercent(0.0705), '7.05%');
    // 100.00% only once everything is there, and no rounding errors.
    expect(formatPercent(0.999999), '99.99%');
    expect(formatPercent(1), '100.00%');
    expect(formatPercent(0.29), '29.00%');
    expect(formatPercent(1.5), '100.00%');
  });

  testWidgets('progress is shown 4 times a second, without the rest', (
    tester,
  ) async {
    late AppState state;
    final engine = await open(tester, onState: (s) => state = s);
    final started = event(EventKind.started, number: 1, bytes: 10000);
    await emit(tester, engine, started);
    // The first one follows the start, which changes the whole screen.
    engine.sink.add(event(EventKind.progress, number: 1, bytes: 1));
    await tester.pump(const Duration(seconds: 1));

    var all = 0;
    state.addListener(() => all++);
    final shown = <String>{};
    for (var i = 1; i <= 40; i++) {
      engine.sink.add(event(EventKind.progress, number: 1, bytes: 100 * i));
      await tester.pump(const Duration(milliseconds: 50));
      final percent = find.descendant(
        of: find.byType(TransferTile),
        matching: find.textContaining('%'),
      );
      final text = tester.widget<Text>(percent);
      expect(text.style!.fontFeatures, [const FontFeature.tabularFigures()]);
      shown.add(text.data!);
    }
    expect(all, 0, reason: 'the list and the devices are not rebuilt');
    expect(shown.length, inInclusiveRange(7, 10), reason: 'in 2 seconds');
    // The last one is shown, although nothing follows it.
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('40.00%'), findsOneWidget);
  });

  test('devices nearby come first, then those seen last', () {
    Device device(String name, [String? id]) =>
        Device(id: id ?? name, name: name);
    final day = DateTime(2026, 12, 25);
    final sorted = sortDevices(
      [
        device('never b'),
        device('Never a'),
        device('old'),
        device('same time b'),
        device('same time a'),
        device('recent'),
        device('zebra here'),
        device('Apple here'),
        device('twin', '2'),
        device('twin', '1'),
      ],
      isOnline: (d) => d.name.endsWith('here'),
      lastSeen: {
        'old': day.subtract(const Duration(days: 9)),
        'recent': day,
        'same time a': day.subtract(const Duration(days: 2)),
        'same time b': day.subtract(const Duration(days: 2)),
        // Among those nearby, only the name counts.
        'zebra here': day.add(const Duration(days: 1)),
      },
    );
    expect(sorted.map((d) => d.name).toList(), [
      'Apple here',
      'zebra here',
      'recent',
      'same time a',
      'same time b',
      'old',
      'Never a',
      'never b',
      'twin',
      'twin',
    ]);
    expect(sorted.last.id, '2', reason: 'always the same order');
  });

  group('the list of devices', () {
    const paired = [Device(id: 'a', name: 'Aa'), Device(id: 'b', name: 'Bb')];
    final seen = event(
      EventKind.reachable,
      items: ['b'],
      links: [link(Medium.wifi)],
    );
    double top(WidgetTester tester, String name) =>
        tester.getTopLeft(find.text(name)).dy;

    testWidgets('moves a device that appears to the top', (tester) async {
      final engine = await open(tester, paired: paired);
      final (a, b) = (top(tester, 'Aa'), top(tester, 'Bb'));
      expect(a, lessThan(b));
      await emit(tester, engine, seen);
      await tester.pump(const Duration(milliseconds: 100));
      expect(top(tester, 'Bb'), allOf(greaterThan(a), lessThan(b)));
      await tester.pumpAndSettle();
      expect(top(tester, 'Bb'), a);
      expect(top(tester, 'Aa'), greaterThan(a));
    });

    testWidgets('jumps if animations are reduced', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final engine = await open(tester, paired: paired);
      final a = top(tester, 'Aa');
      await emit(tester, engine, seen);
      expect(top(tester, 'Bb'), a);
    });

    testWidgets('stays still while a finger is on it', (tester) async {
      final engine = await open(tester, paired: paired);
      final (a, b) = (top(tester, 'Aa'), top(tester, 'Bb'));
      final finger = await tester.startGesture(
        tester.getCenter(find.text('Aa')),
      );
      await emit(tester, engine, seen);
      await tester.pump(const Duration(seconds: 3));
      expect(top(tester, 'Bb'), b);
      await finger.up();
      await tester.pump(const Duration(milliseconds: 100));
      expect(top(tester, 'Bb'), b, reason: 'a second tap may follow');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(top(tester, 'Bb'), a);
    });

    testWidgets('stays still while a menu is open', (tester) async {
      final engine = await open(tester, paired: paired);
      final (a, b) = (top(tester, 'Aa'), top(tester, 'Bb'));
      await tester.tap(find.byTooltip('More for Aa'));
      await tester.pumpAndSettle();
      await emit(tester, engine, seen);
      await tester.pump(const Duration(seconds: 5));
      expect(top(tester, 'Bb'), b);
      // Closes the menu.
      await tester.tapAt(const Offset(1, 1));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(top(tester, 'Bb'), a);
    });

    testWidgets('shows new and removed devices at once', (tester) async {
      final engine = await open(tester, paired: paired);
      final finger = await tester.startGesture(
        tester.getCenter(find.text('Aa')),
      );
      engine.paired = const [
        Device(id: 'b', name: 'Bb'),
        Device(id: 'c', name: 'Cc'),
      ];
      await emit(tester, engine, event(EventKind.devicesChanged));
      await tester.pump();
      expect(find.text('Aa'), findsNothing);
      expect(top(tester, 'Bb'), lessThan(top(tester, 'Cc')));
      await finger.up();
      await tester.pump(const Duration(seconds: 1));
    });
  });

  testWidgets('shows ended transfers, and clears them only after asking', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final engine = await open(tester, now: () => DateTime(2026, 12, 24, 18));
    engine.ended = [
      ended('now.jpg', time: DateTime(2026, 12, 24, 9)),
      ended('new.jpg', time: DateTime(2026, 12, 23, 14, 5)),
      ended(
        'x' * 300,
        time: DateTime(2026, 12, 23, 14),
        incoming: false,
        error: 'cancelled',
      ),
      ended('old.jpg', time: DateTime(2026, 12, 20)),
    ];
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    expect(find.text('From Phone · 2.0 MB · 2:05 PM'), findsOneWidget);
    expect(
      find.text('To Phone · Stopped: cancelled · 2:00 PM'),
      findsOneWidget,
    );
    for (final day in ['Today', 'Yesterday', 'Sunday, December 20, 2026']) {
      expect(find.text(day), findsOneWidget, reason: 'one heading per day');
    }

    await tester.tap(find.byTooltip('Clear history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty);
    await tester.tap(find.byTooltip('Clear history'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['clear history']);
    expect(find.textContaining('No transfers yet'), findsOneWidget);
    expect(find.byTooltip('Clear history'), findsNothing);
  });

  testWidgets('finds transfers by name, direction, device and type', (
    tester,
  ) async {
    const twin = Device(id: 'id2', name: 'Phone');
    const removed = Device(id: 'id3', name: 'Tablet');
    final engine = await open(tester);
    final time = DateTime(2026, 12, 23);
    engine.ended = [
      ended('beach.JPG', time: time),
      ended('report.pdf', time: time, incoming: false),
      ended('12 files', time: time, device: twin),
      ended('song.mp3', time: time, device: removed),
      // From before IDs were kept.
      ended(
        'old.txt',
        time: time,
        device: const Device(id: '', name: 'Phone'),
      ),
    ];
    const all = ['beach.JPG', 'report.pdf', '12 files', 'song.mp3', 'old.txt'];
    void shows(List<String> expected) {
      for (final label in all) {
        final wanted = expected.contains(label) ? findsOneWidget : findsNothing;
        expect(find.text(label), wanted, reason: '$label in $expected');
      }
    }

    // The history of one device, from its menu.
    await tester.tap(find.byTooltip('More for Phone'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    shows(['beach.JPG', 'report.pdf', 'old.txt']);
    await tester.tap(find.text('Show all transfers'));
    await tester.pumpAndSettle();
    shows(all);
    expect(find.text('Show all transfers'), findsNothing);

    Future<void> choose(String menu, String choice) async {
      await tester.tap(find.widgetWithText(FilterChip, menu));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(MenuItemButton, choice));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.widgetWithText(FilterChip, 'Sent'));
    await tester.pumpAndSettle();
    shows(['report.pdf']);
    await tester.tap(find.widgetWithText(FilterChip, 'Received'));
    await tester.pumpAndSettle();
    shows(['beach.JPG', '12 files', 'song.mp3', 'old.txt']);
    await choose('Type', 'Documents');
    shows(['old.txt']);
    await choose('Documents', 'Several files');
    shows(['12 files']);
    await choose('Several files', 'All types');
    await choose('Device', 'Tablet');
    shows(['song.mp3']);

    await tester.tap(find.text('Show all transfers'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), ' BEACH ');
    await tester.pumpAndSettle();
    shows(['beach.JPG']);
    await tester.enterText(find.byType(TextField), 'tablet');
    await tester.pumpAndSettle();
    shows(['song.mp3']);
    await tester.enterText(find.byType(TextField), 'nothing like this');
    await tester.pumpAndSettle();
    expect(find.text('Nothing found'), findsOneWidget);
  });

  testWidgets('builds only the history rows on the screen', (tester) async {
    final engine = await open(tester);
    final start = DateTime(2026, 12, 23);
    engine.ended = [
      for (var i = 0; i < 5000; i++)
        ended('file $i.jpg', time: start.subtract(Duration(hours: i))),
    ];
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    expect(find.text('file 0.jpg'), findsOneWidget);
    expect(tester.widgetList(find.byType(ListTile)).length, lessThan(40));
    await tester.enterText(find.byType(TextField), 'file 4999');
    await tester.pumpAndSettle();
    expect(find.text('file 4999.jpg'), findsOneWidget);
  });

  testWidgets('shows when a device was last seen', (tester) async {
    var now = DateTime(2026);
    final engine = await open(tester, now: () => now);
    Future<void> shows(DateTime at, DateTime time, String text) async {
      now = at;
      final seconds = time.millisecondsSinceEpoch ~/ 1000;
      engine.seen = [LastSeen(id: 'id1', time: seconds)];
      await emit(tester, engine, event(EventKind.reachable));
      expect(find.text(text), findsOneWidget, reason: '$time, at $at');
    }

    final evening = DateTime(2026, 12, 24, 18);
    for (final (at, time, text) in [
      (evening, DateTime(2026, 12, 24, 14, 5), '2:05 PM'),
      (evening, DateTime(2026, 12, 24), '12:00 AM'),
      (evening, DateTime(2026, 12, 23, 23, 59), 'Yesterday'),
      (evening, DateTime(2026, 12, 23), 'Yesterday'),
      (evening, DateTime(2026, 12, 22, 23, 59), 'Dec 22'),
      // Just after midnight, and over the start of a year.
      (
        DateTime(2026, 12, 25, 0, 1),
        DateTime(2026, 12, 24, 23, 59),
        'Yesterday',
      ),
      (DateTime(2027), DateTime(2026, 12, 31, 9), 'Yesterday'),
      // Days that are not 24 hours long in many places.
      (DateTime(2026, 3, 30, 0, 30), DateTime(2026, 3, 29, 0, 10), 'Yesterday'),
      (
        DateTime(2026, 10, 26, 0, 30),
        DateTime(2026, 10, 25, 0, 10),
        'Yesterday',
      ),
    ]) {
      await shows(at, time, text);
    }

    // In full for a screen reader and in "Details".
    final semantics = tester.ensureSemantics();
    await shows(evening, DateTime(2026, 12, 22, 23, 59), 'Dec 22');
    expect(
      find.bySemanticsLabel(RegExp('Last seen on Tue, Dec 22')),
      findsOneWidget,
    );
    semantics.dispose();
    await openDetails(tester);
    expect(find.text('Last seen on Tue, Dec 22'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    engine.paired = [
      const Device(id: 'id1', name: 'Phone', system: DeviceSystem.linux),
    ];
    await emit(tester, engine, event(EventKind.devicesChanged));
    now = evening;
    await shows(evening, DateTime(2026, 12, 23, 12), 'Linux · yesterday');
    engine.paired = [
      const Device(
        id: 'id1',
        name: 'Phone',
        system: DeviceSystem.linux,
        removedUs: true,
      ),
    ];
    await emit(tester, engine, event(EventKind.devicesChanged));
    expect(find.text('Linux · Removed you'), findsOneWidget);
  });

  testWidgets('looks for devices when the app is shown again', (tester) async {
    final engine = await open(tester);
    // What Android reports when the user changes to another app and back.
    const away = [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ];
    away.forEach(tester.binding.handleAppLifecycleStateChanged);
    await tester.pump();
    expect(engine.calls, isEmpty);
    const back = [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ];
    back.forEach(tester.binding.handleAppLifecycleStateChanged);
    await tester.pump();
    expect(engine.calls, ['refresh']);
  });

  testWidgets('on a computer, a button looks for devices again', (
    tester,
  ) async {
    final engine = await open(tester);
    final button = find.byTooltip('Look for devices again');
    await tester.tap(button);
    await tester.pump();
    expect(engine.calls, ['refresh']);
    await tester.tap(button);
    await tester.pump();
    expect(engine.calls, ['refresh'], reason: 'it is still looking');
    await tester.pump(const Duration(seconds: 2));
    await tester.tap(button);
    await tester.pump();
    expect(engine.calls, ['refresh', 'refresh']);
    await tester.pump(const Duration(seconds: 2));

    await openPairing(tester);
    expect(find.byTooltip('Look for devices again'), findsOneWidget);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets('on Android, pulling the list looks for devices again', (
    tester,
  ) async {
    final engine = await open(tester);
    expect(find.byTooltip('Look for devices again'), findsNothing);
    await tester.fling(find.text('Phone'), const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(engine.calls, ['refresh']);

    await openPairing(tester);
    engine.calls.clear();
    await tester.fling(find.text('Nearby devices'), const Offset(0, 300), 1000);
    await tester.pumpAndSettle();
    expect(engine.calls, ['refresh']);
  });

  const notTold = Updates(automatic: true, told: false, newer: '', page: '');

  testWidgets('asks nobody about updates before the user was told', (
    tester,
  ) async {
    final engine = await open(tester, known: notTold, onGitHub: newVersion);
    expect(find.textContaining('asks GitHub once a day'), findsOneWidget);
    expect(find.textContaining('your IP address'), findsOneWidget);
    expect(engine.asked, 0);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['automatic updates true']);
    expect(engine.asked, 1);
    expect(find.textContaining('once a day'), findsNothing);
    expect(find.textContaining('Version 0.1.4 is available'), findsOneWidget);
  });

  testWidgets('the automatic update check can be refused', (tester) async {
    final engine = await open(tester, known: notTold, onGitHub: newVersion);
    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['automatic updates false']);
    expect(engine.asked, 0);
    expect(find.byType(MaterialBanner), findsNothing);
  });

  testWidgets('the notice about updates fits a small screen with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final engine = await open(tester, known: notTold);
    await tester.ensureVisible(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['automatic updates true']);
  });

  testWidgets('tells about a new version until the user hides it', (
    tester,
  ) async {
    final engine = await open(tester, onGitHub: newVersion);
    await tester.pump();
    final settings = find.byTooltip('Settings, new version available');
    expect(settings, findsOneWidget);
    expect(find.textContaining('Check the SHA256SUMS'), findsOneWidget);
    await tester.tap(find.text('Download'));
    await tester.pump();
    expect(engine.calls, ['open https://example.com/v0.1.4']);
    await tester.tap(find.text('Later'));
    await tester.pump();
    expect(find.byType(MaterialBanner), findsNothing);
    expect(settings, findsOneWidget, reason: 'the dot stays');
  });

  testWidgets('a failed automatic update check is not shown', (tester) async {
    final engine = await open(tester, onGitHub: 'GitHub cannot be reached');
    await tester.pumpAndSettle();
    expect(engine.asked, 1);
    expect(find.byType(MaterialBanner), findsNothing);
    expect(find.textContaining('GitHub'), findsNothing);
  });

  testWidgets('checks for updates in Settings', (tester) async {
    final engine = await open(tester);
    await openSettings(tester, 'Updates and About');
    expect(find.text('Sharelink 0.1.1 (build 1234567)'), findsOneWidget);

    Future<void> check(Object answer) async {
      engine.onGitHub = answer;
      await tester.ensureVisible(find.text('Check for updates'));
      await tester.tap(find.text('Check for updates'));
      await tester.pumpAndSettle();
    }

    await check(noUpdate);
    expect(find.text('You have the latest version'), findsOneWidget);
    await check('GitHub cannot be reached');
    expect(
      find.text('Could not check: GitHub cannot be reached'),
      findsOneWidget,
    );
    expect(find.text('You have the latest version'), findsNothing);

    final answer = engine.waitForGitHub = Completer<void>();
    await tester.tap(find.text('Check for updates'));
    await tester.pump();
    expect(find.text('Checking…'), findsOneWidget);
    expect(find.textContaining('Could not check'), findsNothing);
    engine.onGitHub = newVersion;
    answer.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('Version 0.1.4 is available'), findsOneWidget);
    expect(find.text('You have the latest version'), findsNothing);

    await tester.ensureVisible(find.text('Download'));
    await tester.tap(find.text('Download'));
    await tester.pump();
    expect(engine.calls, ['open https://example.com/v0.1.4']);
  });

  testWidgets('shows how it looks for devices', (tester) async {
    final day = DateTime(2026, 12, 25, 14, 30);
    final engine = await open(tester, now: () => day);
    await openDiagnostics(tester);
    expect(find.text('This device is on no network.'), findsOneWidget);
    expect(find.text('Not yet'), findsNWidgets(2));

    final time = DateTime(2026, 12, 25, 14, 5, 9);
    engine.found = Diagnostics(
      problem: '',
      interfaces: const [
        NetworkInterface(
          name: 'wlan0',
          addresses: ['192.168.1.20'],
          problem: '',
        ),
        NetworkInterface(
          name: 'docker0',
          addresses: ['172.17.0.1'],
          problem: 'no such device',
        ),
      ],
      records: 3,
      lastAnnouncement: time.millisecondsSinceEpoch ~/ 1000,
    );
    // It keeps itself up to date.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.text('192.168.1.20'), findsOneWidget);
    expect(find.textContaining('Cannot listen here: no such'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('14:05:09'), findsOneWidget);
    expect(find.text('Not yet'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Phone'), 100);
    expect(find.text('Phone'), findsOneWidget);
  });

  testWidgets('diagnostics can be copied as text', (tester) async {
    final engine = await open(tester);
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    await openDiagnostics(tester);
    await emit(
      tester,
      engine,
      event(
        EventKind.started,
        number: 1,
        peer: 'Phone',
        text: 'film.mkv',
        items: ['id1'],
        bytes: 100,
      ),
    );
    final slow = link(
      Medium.wifi,
      roundTripMs: 554,
      bytesPerSecond: 1300000,
      limit: Limit.network,
    );
    await emit(tester, engine, event(EventKind.link, number: 1, links: [slow]));
    await tester.tap(find.byTooltip('Copy as text'));
    await tester.pump();
    expect(find.text('Diagnostics copied'), findsOneWidget);
    for (final part in [
      'Sharelink ',
      'Transfers',
      'Transfer 1',
      '1.3 MB/s',
      '554 ms, at best 4.3 ms',
      'Limited by the network',
      'This device is on no network.',
      // Also what is further down than the screen shows.
      'Phone',
    ]) {
      expect(copied, contains(part));
    }
    expect(copied, isNot(contains('film.mkv')), reason: 'nobody needs it');
  });

  testWidgets('says what holds a transfer up', (tester) async {
    final engine = await open(tester);
    await openDiagnostics(tester);
    expect(find.text('Transfers'), findsNothing);

    await emit(
      tester,
      engine,
      event(
        EventKind.started,
        number: 1,
        peer: 'Phone',
        text: 'film.mkv',
        items: ['id1'],
        bytes: 100,
      ),
    );
    Future<void> runs(Link link) =>
        emit(tester, engine, event(EventKind.link, number: 1, links: [link]));

    await runs(link(Medium.wifi));
    expect(find.text('film.mkv'), findsOneWidget);
    expect(find.textContaining('Wi-Fi on this device'), findsOneWidget);
    expect(find.textContaining('Not measured yet'), findsOneWidget);
    expect(find.textContaining('may be sleeping'), findsNothing);

    const mb = 1300000;
    await runs(
      link(
        Medium.wifi,
        roundTripMs: 554,
        bytesPerSecond: mb,
        limit: Limit.network,
      ),
    );
    expect(find.textContaining('1.3 MB/s'), findsOneWidget);
    expect(find.textContaining('554 ms, at best 4.3 ms'), findsOneWidget);
    expect(find.textContaining('Limited by the network'), findsOneWidget);
    expect(find.textContaining('may be sleeping'), findsOneWidget);

    for (final (limit, text) in [
      (Limit.thisDevice, 'Limited by this device'),
      (Limit.otherDevice, 'Limited by the other device'),
      (Limit.networkOrOther, 'Limited by the network or the other device'),
      (Limit.unclear, 'No clear limit'),
    ]) {
      await runs(link(Medium.cable, bytesPerSecond: mb, limit: limit));
      expect(find.textContaining(text), findsOneWidget);
      expect(find.textContaining('may be sleeping'), findsNothing);
    }
  });

  testWidgets('says which side does not hear the other', (tester) async {
    final engine = await open(tester);
    const wifi = NetworkInterface(
      name: 'wlan0',
      addresses: ['192.168.1.20'],
      problem: '',
    );
    Future<void> shows(String text) async {
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await tester.scrollUntilVisible(find.textContaining(text), 100);
      expect(find.textContaining(text), findsOneWidget);
    }

    await openDiagnostics(tester);
    await shows('does not hear it, since searching does not work here');

    engine.found = const Diagnostics(
      problem: '',
      interfaces: [wifi],
      records: 0,
    );
    await shows('does not hear it, nor any other');

    engine.found = const Diagnostics(
      problem: '',
      interfaces: [wifi],
      records: 2,
    );
    await shows('does not hear it, but hears others');

    final seen = event(
      EventKind.reachable,
      items: ['id1'],
      links: [link(Medium.wifi)],
    );
    await emit(tester, engine, seen);
    await shows('the other side is the one that does not hear');
    expect(find.textContaining('This device does not hear'), findsNothing);
  });

  testWidgets('shows which devices are nearby', (tester) async {
    final engine = await open(tester);
    expect(find.text('Not seen yet'), findsOneWidget);
    bool dot() => tester.widget<DeviceIcon>(find.byType(DeviceIcon)).reachable;
    expect(dot(), false);
    for (final (medium, details) in [
      (Medium.unknown, 'Nearby'),
      (Medium.wifi, 'Nearby · Wi-Fi'),
      (Medium.cable, 'Nearby · cable'),
    ]) {
      final seen = event(
        EventKind.reachable,
        items: ['id1'],
        links: [link(medium)],
      );
      await emit(tester, engine, seen);
      expect(find.text('Nearby'), findsOneWidget);
      expect(dot(), true);
      // Only there, how it is connected.
      await openDetails(tester);
      final dialog = find.byType(AlertDialog);
      expect(
        find.descendant(of: dialog, matching: find.text(details)),
        findsOneWidget,
      );
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
    }
    await emit(tester, engine, event(EventKind.reachable));
    expect(find.text('Not seen yet'), findsOneWidget);
    expect(dot(), false);
    await tester.tap(find.text('Not seen yet'));
    await tester.pumpAndSettle();
    expect(find.textContaining('another network'), findsOneWidget);
  });

  testWidgets('shows how a transfer is connected, also when that changes', (
    tester,
  ) async {
    // Room for two devices and two transfers, since lists build only what is
    // visible.
    tester.view.physicalSize = const Size(1200, 1200) * 3;
    addTearDown(tester.view.reset);
    const twin = Device(id: 'id2', name: 'Phone');
    final engine = await open(tester, paired: [phone, twin]);
    Future<void> connected(int number, Medium medium, String address) => emit(
      tester,
      engine,
      event(
        EventKind.link,
        number: number,
        links: [link(medium, address: address)],
      ),
    );
    for (final incoming in [false, true]) {
      final started = event(
        EventKind.started,
        number: incoming ? 2 : 1,
        peer: 'Phone',
        items: ['id1'],
        bytes: 1000,
        incoming: incoming,
      );
      await emit(tester, engine, started);
    }
    await connected(1, Medium.wifi, '192.168.1.20');
    expect(find.text('Wi-Fi · 4.3 ms'), findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('Not seen yet'), findsOneWidget, reason: 'the twin');
    await tester.tap(find.byTooltip('More for Phone').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Connected · direct, 192.168.1.20'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    // Green also if the network hides the device from discovery.
    final icons = tester.widgetList<DeviceIcon>(find.byType(DeviceIcon));
    expect(icons.map((icon) => icon.reachable), [true, false]);

    // The path changes, and the transfer goes on.
    await emit(tester, engine, event(EventKind.progress, number: 1, bytes: 9));
    await connected(1, Medium.cable, '192.168.1.21');
    expect(find.text('cable · 4.3 ms'), findsOneWidget);
    expect(find.text('To Phone · 9 B of 1.0 kB'), findsOneWidget);

    await connected(2, Medium.unknown, '192.168.1.20');
    expect(find.text('4.3 ms'), findsOneWidget);

    await emit(tester, engine, event(EventKind.finished, number: 1));
    await emit(tester, engine, event(EventKind.waiting, number: 2));
    await connected(2, Medium.wifi, '192.168.1.20');
    expect(find.textContaining(' ms'), findsNothing);
    expect(find.textContaining('Connected'), findsNothing);
  });

  testWidgets('sends to several devices at once', (tester) async {
    const others = [
      phone,
      Device(id: 'id2', name: 'Tablet'),
      Device(id: 'id3', name: 'Laptop'),
    ];
    final engine = await open(tester, paired: others);
    await tester.tap(find.text('Send to several'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose files'));
    await tester.pumpAndSettle();
    expect(engine.calls, isEmpty, reason: 'no device chosen yet');
    for (final name in ['Phone', 'Laptop']) {
      await tester.tap(find.widgetWithText(CheckboxListTile, name));
      await tester.pump();
    }
    await tester.tap(find.text('Choose files'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['send id1 [/a, /b]', 'send id3 [/a, /b]']);
  });

  testWidgets('shows speed and time left', (tester) async {
    var now = DateTime(2026);
    final engine = await open(tester, now: () => now);
    final started = event(EventKind.started, number: 1, bytes: 100000000);
    Future<void> progress(int bytes) async {
      final moved = event(EventKind.progress, number: 1, bytes: bytes);
      await emit(tester, engine, moved);
      await tester.pump(Paced.every);
    }

    await emit(tester, engine, started);
    expect(find.text('0.00%'), findsOneWidget);
    await progress(0);
    now = now.add(const Duration(seconds: 2));
    await progress(20000000);
    expect(find.text('20.00%'), findsOneWidget);
    expect(find.text('10 MB/s'), findsOneWidget);
    expect(find.text('8 s left'), findsOneWidget);

    // What it was before an interruption says nothing.
    await emit(tester, engine, event(EventKind.waiting, number: 1));
    now = now.add(const Duration(minutes: 1));
    await progress(30000000);
    expect(find.text('30.00%'), findsOneWidget);
    expect(find.textContaining('left'), findsNothing);
  });

  testWidgets('offers to continue after the app was closed', (tester) async {
    final engine = await open(tester);
    await emit(
      tester,
      engine,
      event(EventKind.started, number: 1, peer: 'Phone', text: 'a.jpg'),
    );
    await emit(
      tester,
      engine,
      event(
        EventKind.paused,
        number: 1,
        text: 'the app was closed',
        canResume: true,
      ),
    );
    // Without a number, since only the other device knows it by now.
    expect(find.text('To Phone · the app was closed'), findsOneWidget);
    expect(
      find.byTooltip('Interrupted, since the app was closed'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Continue a.jpg'));
    expect(engine.calls, ['resume 1']);
  });

  testWidgets('says how far it got when a device cannot be reached', (
    tester,
  ) async {
    final engine = await open(tester);
    const why = 'the other device could not be reached';
    for (final next in [
      event(EventKind.started, number: 1, text: 'a.jpg', bytes: 2000000),
      event(EventKind.progress, number: 1, bytes: 500000),
      event(EventKind.paused, number: 1, text: why),
    ]) {
      await emit(tester, engine, next);
    }
    expect(
      find.byTooltip('Interrupted at 500 kB of 2.0 MB, since $why'),
      findsOneWidget,
    );
  });

  testWidgets('closes its connections before the window closes', (
    tester,
  ) async {
    final engine = await open(tester);
    expect(await tester.binding.handleRequestAppExit(), AppExitResponse.exit);
    expect(engine.calls, ['stop']);

    // A core that hangs must not keep the window open.
    engine.closing = Completer<void>().future;
    AppExitResponse? answer;
    unawaited(tester.binding.handleRequestAppExit().then((a) => answer = a));
    await tester.pump(const Duration(milliseconds: 1900));
    expect(answer, isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(answer, AppExitResponse.exit);
  });

  testWidgets('shows where received files are', (tester) async {
    final engine = await open(tester);
    for (final incoming in [true, false]) {
      final number = incoming ? 1 : 2;
      final started = event(
        EventKind.started,
        number: number,
        incoming: incoming,
      );
      final finished = event(
        EventKind.finished,
        number: number,
        items: [if (incoming) '/in/a.jpg'],
      );
      await emit(tester, engine, started);
      await emit(tester, engine, finished);
    }
    await tester.tap(find.byTooltip('Show in folder'));
    expect(engine.calls, ['show /in/a.jpg']);

    engine.ended = [
      ended('b.jpg', time: DateTime(2026), path: '/in/b.jpg'),
      ended('c.jpg', time: DateTime(2026), path: '/in/gone.jpg'),
      ended('sent.jpg', time: DateTime(2026), incoming: false),
    ];
    await tester.tap(find.byTooltip('History'));
    await tester.pumpAndSettle();
    final buttons = find.byTooltip('Show in folder');
    expect(buttons, findsNWidgets(2));
    await tester.tap(buttons.first);
    await tester.tap(buttons.last);
    await tester.pumpAndSettle();
    expect(engine.calls.last, 'show /in/b.jpg');
    expect(find.text('the file was moved or deleted'), findsOneWidget);
  });

  testWidgets('on Android, shows Downloads instead of a file', (tester) async {
    var shown = 0;
    final engine = await open(
      tester,
      publish: (_) async {},
      showDownloads: () async => shown++,
    );
    final started = event(EventKind.started, number: 1, incoming: true);
    final done = event(EventKind.finished, number: 1, items: ['/private/a']);
    await emit(tester, engine, started);
    await emit(tester, engine, done);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show in folder'));
    expect(shown, 1);
    expect(engine.calls, isEmpty);
  });

  testWidgets('on Android, keeps only the copies still needed', (tester) async {
    final kept = <List<String>>[];
    final chosen = Completer<List<String>>();
    final engine = await open(
      tester,
      cleanCopies: (needed) async => kept.add(needed),
      pickFiles: () => chosen.future,
    );
    expect(kept, [<String>[]], reason: 'left over from an earlier run');
    engine.unsent = ['/copy/2'];
    final done = event(EventKind.finished, number: 1);
    await emit(tester, engine, done);
    expect(kept.last, ['/copy/2']);

    // The core does not know files that are just being chosen.
    await tester.tap(find.text('Send'));
    await tester.pump();
    await emit(tester, engine, done);
    expect(kept, hasLength(2));
    chosen.complete(['/copy/3']);
    await tester.pump();
    await emit(tester, engine, done);
    expect(kept, hasLength(3));
  });

  testWidgets('on Android, sends what another app shares', (tester) async {
    final kept = <List<String>>[];
    var waiting = ['/copy/1/a.jpg'];
    late AppState state;
    final engine = await open(
      tester,
      onState: (s) => state = s,
      cleanCopies: (needed) async => kept.add(needed),
      takeShared: () async {
        final files = waiting;
        waiting = [];
        return files;
      },
    );
    await tester.pumpAndSettle();
    expect(find.text('a.jpg'), findsOneWidget);
    expect(kept, isEmpty, reason: 'the copy is still needed');
    // The one in the sheet, in front of the one of the device.
    await tester.tap(find.text('Send').last);
    await tester.pump();
    expect(engine.calls, isEmpty, reason: 'no device chosen yet');
    await tester.tap(find.widgetWithText(CheckboxListTile, 'Phone'));
    await tester.pump();
    await tester.tap(find.text('Send').last);
    await tester.pumpAndSettle();
    expect(engine.calls, ['send id1 [/copy/1/a.jpg]']);
    expect(find.text('Send to'), findsNothing);

    // While the app is running, above any screen. Closing it sends nothing.
    await openPairing(tester);
    engine.calls.clear();
    waiting = ['/copy/2/b.jpg', '/copy/2/c.jpg'];
    await state.loadShared();
    await tester.pumpAndSettle();
    expect(find.text('2 files'), findsOneWidget);
    expect(kept, isEmpty);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    expect(find.text('Send to'), findsNothing);
    expect(engine.calls, isEmpty);
    expect(kept, hasLength(1), reason: 'the copies are deleted');
  });

  testWidgets('says why shared files cannot be sent', (tester) async {
    var works = true;
    late AppState state;
    final engine = await open(
      tester,
      paired: [],
      onState: (s) => state = s,
      takeShared: () async => works ? ['/copy/a'] : throw 'only files work',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('Pair a device first'), findsOneWidget);
    works = false;
    await state.loadShared();
    await tester.pumpAndSettle();
    expect(find.textContaining('only files work'), findsOneWidget);
    expect(engine.calls, isEmpty);
  });

  testWidgets('puts devices and transfers side by side on a wide screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await open(tester);
    final devices = tester.getTopLeft(find.text('Devices'));
    final transfers = tester.getTopLeft(find.text('Transfers'));
    // The wide test font makes one heading wrap.
    expect(transfers.dy, closeTo(devices.dy, 20));
    expect(transfers.dx, greaterThan(devices.dx + 300));
  });

  testWidgets('on Android, stays awake only while files are transferred', (
    tester,
  ) async {
    final phone = FakeNotifications();
    final shown = phone.services;
    final engine = await open(tester, notifications: phone);
    AppEvent started(int number) => event(
      EventKind.started,
      number: number,
      peer: 'Phone',
      text: 'a.jpg',
      bytes: 1000,
    );
    Future<void> send(EventKind kind, int number) =>
        emit(tester, engine, event(kind, number: number));

    expect(shown, isEmpty);
    await emit(tester, engine, started(1));
    await send(EventKind.progress, 1);
    expect(shown, ['a.jpg to Phone'], reason: 'progress changes nothing');
    await emit(tester, engine, started(2));
    await send(EventKind.finished, 1);
    await send(EventKind.failed, 2);
    expect(shown.skip(1), [
      'a.jpg to Phone, a.jpg to Phone',
      'a.jpg to Phone',
      null,
    ]);

    shown.clear();
    await emit(tester, engine, started(3));
    await send(EventKind.paused, 3);
    expect(shown, ['a.jpg to Phone', null]);

    // A lost connection is waited for, but not forever.
    shown.clear();
    await emit(tester, engine, started(4));
    await send(EventKind.waiting, 4);
    await tester.pump(const Duration(minutes: 5));
    expect(shown, ['a.jpg to Phone', 'a.jpg waits for Phone']);
    await tester.pump(const Duration(minutes: 2));
    expect(shown.last, null);
    await send(EventKind.progress, 4);
    expect(shown.last, 'a.jpg to Phone');
    await send(EventKind.finished, 4);
    expect(shown.last, null);
  });

  group('notifications on Android', () {
    final offer = event(
      EventKind.offerQuestion,
      number: 7,
      peer: 'Laptop',
      items: ['a.jpg', 'b.jpg'],
      bytes: 3000,
      count: 5,
    );
    final started = event(
      EventKind.started,
      number: 1,
      peer: 'Laptop',
      text: 'a.jpg',
      bytes: 1000,
      incoming: true,
    );

    testWidgets('offer files with the sender and their number', (tester) async {
      final phone = FakeNotifications();
      final engine = await open(tester, notifications: phone);
      await emit(tester, engine, offer);
      expect(phone.offers.single, (
        number: 7,
        title: 'Laptop wants to send you 5 files',
        text: '3.0 kB in total: a.jpg, b.jpg and 3 more',
      ));
      phone.press('accept', 7);
      await tester.pump();
      expect(engine.calls, ['answer 7 true']);
      expect(phone.offers, isEmpty);
      expect(find.text('Accept'), findsNothing);

      // Twice, or too late.
      phone.press('decline', 7);
      expect(engine.calls, ['answer 7 true']);
    });

    testWidgets('decline, and go away with the other device', (tester) async {
      final phone = FakeNotifications();
      final engine = await open(tester, notifications: phone);
      await emit(tester, engine, offer);
      phone.press('decline', 7);
      await tester.pump();
      expect(engine.calls, ['answer 7 false']);
      await emit(tester, engine, offer);
      expect(phone.offers, hasLength(1));
      await emit(tester, engine, event(EventKind.questionClosed, number: 7));
      expect(phone.offers, isEmpty);
    });

    testWidgets('never answer a question about pairing', (tester) async {
      final phone = FakeNotifications();
      final engine = await open(tester, notifications: phone);
      final question = event(EventKind.pairQuestion, number: 3, peer: 'Laptop');
      await emit(tester, engine, question);
      expect(phone.offers, isEmpty);
      phone.press('accept', 3);
      await tester.pump();
      expect(engine.calls, isEmpty);
      expect(find.text('Do not pair'), findsOneWidget);
    });

    testWidgets('show a new state at once, although progress waits', (
      tester,
    ) async {
      final phone = FakeNotifications();
      final engine = await open(tester, notifications: phone);
      await emit(tester, engine, started);
      await emit(
        tester,
        engine,
        event(EventKind.progress, number: 1, bytes: 100),
      );
      expect(phone.transfers.single.percent, 10);
      final before = phone.updates;
      await emit(
        tester,
        engine,
        event(EventKind.progress, number: 1, bytes: 200),
      );
      await emit(tester, engine, event(EventKind.nearby));
      expect(phone.updates, before);
      expect(phone.transfers.single.percent, 10);

      await emit(tester, engine, event(EventKind.waiting, number: 1));
      expect(phone.updates, before + 1);
      expect(phone.transfers.single.text, 'waits for Laptop');
      expect(phone.transfers.single.percent, null);
      await emit(tester, engine, event(EventKind.failed, number: 1));
      expect(phone.transfers, isEmpty);
    });

    testWidgets('show progress every 5 seconds, and pause and cancel', (
      tester,
    ) async {
      final phone = FakeNotifications();
      final engine = await open(tester, notifications: phone);
      await emit(tester, engine, started);
      final before = phone.updates;
      // 16 seconds, in which other devices come and go.
      for (var i = 1; i <= 40; i++) {
        engine.sink
          ..add(event(EventKind.progress, number: 1, bytes: i * 10))
          ..add(event(EventKind.nearby));
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(phone.updates - before, inInclusiveRange(3, 4));
      await tester.pump(AppState.progressEvery);
      expect(phone.transfers.single, (
        number: 1,
        title: 'a.jpg',
        text: 'from Laptop',
        percent: 40,
        canPause: true,
        canCancel: true,
      ));
      phone.press('pause', 1);
      phone.press('cancel', 1);
      phone.press('cancel', 9);
      expect(engine.calls, ['pause 1', 'cancel 1']);

      // There is nothing left to stop.
      await emit(tester, engine, event(EventKind.failed, number: 1));
      phone.press('pause', 1);
      phone.press('cancel', 1);
      expect(engine.calls, ['pause 1', 'cancel 1']);
    });

    testWidgets('are asked for when first needed, with a reason', (
      tester,
    ) async {
      final phone = FakeNotifications()..missing = true;
      final engine = await open(tester, notifications: phone);
      await tester.pumpAndSettle();
      expect(find.text('Show notifications?'), findsNothing);
      await emit(tester, engine, offer);
      await tester.pumpAndSettle();
      // The other device waits for this one.
      expect(find.text('Show notifications?'), findsNothing);
      await tester.tap(find.text('Accept'));
      await tester.pump();
      expect(find.text('Show notifications?'), findsOneWidget);
      expect(find.textContaining('accept or decline'), findsOneWidget);
      expect(phone.answers, isEmpty);
      await tester.tap(find.text('Continue'));
      await tester.pump();
      expect(phone.answers, [true]);
      expect(find.text('Show notifications?'), findsNothing);

      // Only once.
      await emit(tester, engine, started);
      expect(find.text('Show notifications?'), findsNothing);
    });

    testWidgets('can be refused', (tester) async {
      final phone = FakeNotifications()..missing = true;
      final engine = await open(tester, notifications: phone);
      await emit(tester, engine, started);
      await tester.pump();
      await tester.tap(find.text('Not now'));
      await tester.pump();
      expect(phone.answers, [false]);
      expect(find.text('Show notifications?'), findsNothing);
    });
  });

  testWidgets('on Android, moves received files to Downloads', (tester) async {
    final published = <List<String>>[];
    var works = true;
    final engine = await open(
      tester,
      publish: (paths) async {
        published.add(paths);
        if (!works) throw 'the storage is full';
      },
    );
    expect(published, [<String>[]], reason: 'left over from an earlier run');
    for (final number in [1, 2]) {
      works = number == 1;
      final started = event(
        EventKind.started,
        number: number,
        peer: 'Phone',
        text: 'a.jpg',
        bytes: 1000,
        incoming: true,
      );
      await emit(tester, engine, started);
      final paths = ['/received/$number'];
      final finished = event(EventKind.finished, number: number, items: paths);
      await emit(tester, engine, finished);
      expect(published.last, paths);
    }
    expect(
      find.text('From Phone · 1.0 kB, in Downloads/Sharelink'),
      findsOneWidget,
    );
    expect(find.textContaining('the storage is full'), findsOneWidget);

    await tester.tap(find.byTooltip('More for Phone'));
    await tester.pumpAndSettle();
    expect(find.text('Remove device'), findsOneWidget);
    await tester.tap(find.text('Send a folder'));
    await tester.pumpAndSettle();
    expect(engine.calls, ['send id1 [/new]']);

    // The folder picker is only for sending there.
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Downloads/Sharelink'), findsOneWidget);
    expect(find.text('Change'), findsNothing);
  });

  testWidgets('on Android, says that a received file is being saved', (
    tester,
  ) async {
    final saved = Completer<void>();
    final phone = FakeNotifications();
    final shown = phone.services;
    final engine = await open(
      tester,
      publish: (paths) => paths.isEmpty ? Future.value() : saved.future,
      notifications: phone,
    );
    final started = event(
      EventKind.started,
      number: 1,
      peer: 'Phone',
      text: 'a.jpg',
      bytes: 1000,
      incoming: true,
    );
    await emit(tester, engine, started);
    await emit(tester, engine, event(EventKind.progress, number: 1, bytes: 5));
    await emit(
      tester,
      engine,
      event(EventKind.finished, number: 1, items: ['/received/a.jpg']),
    );
    // Everything arrived, so it must not look like it is still arriving.
    expect(
      find.text('From Phone · saving in Downloads/Sharelink'),
      findsOneWidget,
    );
    expect(find.byType(Percent), findsNothing);
    expect(find.byTooltip('Pause a.jpg'), findsNothing);
    expect(find.byTooltip('Cancel a.jpg'), findsNothing);
    // The phone must stay awake.
    expect(shown, ['a.jpg from Phone', 'a.jpg is being saved']);
    expect(phone.transfers.single.canCancel, false);

    saved.complete();
    await tester.pumpAndSettle();
    expect(
      find.text('From Phone · 1.0 kB, in Downloads/Sharelink'),
      findsOneWidget,
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(shown.last, null);
  });

  testWidgets('fits a small phone with large text', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final engine = await open(tester);
    await emit(
      tester,
      engine,
      event(EventKind.started, number: 1, peer: 'Phone', text: 'x' * 80),
    );
    await openPairing(tester);
    await tester.drag(
      find.byType(SingleChildScrollView).last,
      const Offset(0, -600),
    );
    // Anything that does not fit fails the test by itself.
    await tester.pumpAndSettle();
  });

  testWidgets('starts over with a new key only after asking', (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final calls = <String>[];
    Future<void> show(Object error) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StartProblem(
            error: error,
            onRetry: () => calls.add('retry'),
            onStartOver: () => calls.add('start over'),
          ),
        ),
      ),
    );

    // Another problem must not cost the user the paired devices.
    await show(const StartError(message: 'no space', keyUnreadable: false));
    expect(find.text('no space'), findsOneWidget);
    expect(find.text('Start over'), findsNothing);

    await show(const StartError(message: 'damaged', keyUnreadable: true));
    expect(find.text('This device needs to be paired again'), findsOneWidget);
    expect(find.text('damaged'), findsOneWidget);
    await tester.tap(find.text('Try again'));
    expect(calls, ['retry']);
    await tester.tap(find.text('Start over'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls, ['retry']);
    await tester.tap(find.text('Start over'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Start over'));
    await tester.pumpAndSettle();
    expect(calls, ['retry', 'start over']);
  });

  testWidgets('offers to try again if the start takes too long', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final state = AppState(FakeEngine());
    addTearDown(state.dispose);
    final waits = <Completer<void>>[];
    final finished = <int>[];
    await tester.pumpWidget(
      StartScreen(
        start: (attempt) async {
          final wait = Completer<void>();
          waits.add(wait);
          attempt.begin('First step');
          await wait.future;
          attempt.begin('Second step');
          finished.add(attempt.number);
          return state;
        },
      ),
    );
    await tester.pump(const Duration(seconds: 19));
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Try again'), findsNothing);

    await tester.pump(const Duration(seconds: 2));
    expect(
      find.text('Sharelink takes longer than usual to start'),
      findsOneWidget,
    );
    expect(find.text('The slow step: First step'), findsOneWidget);

    // The time starts again with each attempt.
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(waits, hasLength(2));

    // The attempt that was given up does nothing more.
    waits[0].complete();
    await tester.pump();
    await tester.pump();
    expect(finished, isEmpty);
    expect(find.text('Sharelink could not start'), findsNothing);

    // The newest one opens the app, even after the message has appeared.
    await tester.pump(const Duration(seconds: 21));
    expect(find.text('Try again'), findsOneWidget);
    waits[1].complete();
    await tester.pump();
    await tester.pump();
    expect(finished, [2]);
    expect(find.text('Pair your first device'), findsOneWidget);
  });

  testWidgets('starts again only once the old key is deleted', (tester) async {
    final state = AppState(FakeEngine());
    addTearDown(state.dispose);
    final deleted = Completer<void>();
    var starts = 0;
    await tester.pumpWidget(
      StartScreen(
        deleteKey: () => deleted.future,
        start: (attempt) async {
          if (++starts == 1) {
            throw const StartError(message: 'damaged', keyUnreadable: true);
          }
          return state;
        },
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Start over'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Start over'));
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    // Trying again must not start the core while the key may still go.
    await tester.tap(find.text('Try again'));
    await tester.pump();
    expect(starts, 1);
    deleted.complete();
    await tester.pump();
    await tester.pump();
    expect(starts, greaterThan(1));
    expect(find.text('Pair your first device'), findsOneWidget);
  });

  testWidgets('can try again after the key could not be deleted', (
    tester,
  ) async {
    final state = AppState(FakeEngine());
    addTearDown(state.dispose);
    var starts = 0;
    await tester.pumpWidget(
      StartScreen(
        deleteKey: () async =>
            throw const StartError(message: 'disk error', keyUnreadable: false),
        start: (attempt) async {
          if (++starts == 1) {
            throw const StartError(message: 'damaged', keyUnreadable: true);
          }
          return state;
        },
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Start over'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Start over'));
    await tester.pumpAndSettle();
    expect(find.text('disk error'), findsOneWidget);
    expect(starts, 1);
    await tester.tap(find.text('Try again'));
    await tester.pump();
    await tester.pump();
    expect(find.text('Pair your first device'), findsOneWidget);
  });

  test('makes something only once, unless it fails', () async {
    final once = Once<int>();
    final wait = Completer<int>();
    final first = once(() => wait.future);
    final second = once(() async => 2);
    wait.complete(1);
    expect(await first, 1);
    expect(await second, 1);
    expect(await once(() async => 3), 1);

    final failing = Once<int>();
    await expectLater(failing(() async => throw 'no'), throwsA('no'));
    expect(await failing(() async => 4), 4);
  });

  test('sizes are easy to read', () {
    expect(formatBytes(0), '0 B');
    expect(formatBytes(999), '999 B');
    expect(formatBytes(1500), '1.5 kB');
    expect(formatBytes(999999), '1.0 MB');
    expect(formatBytes(25000000), '25 MB');
    expect(formatBytes(4200000000000), '4.2 TB');
  });
}
