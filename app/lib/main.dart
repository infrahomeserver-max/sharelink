import 'dart:async';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:material_ui/material_ui.dart';

import 'android_files.dart';
import 'app_state.dart';
import 'home_screen.dart';
import 'questions.dart';
import 'send_sheet.dart';
import 'src/rust/api/engine.dart';
import 'src/rust/frb_generated.dart';
import 'start_attempt.dart';
import 'start_problem.dart';

void main() => runApp(const StartScreen());

// The core has no lock on its data, so there must never be two of them. These
// also outlive an attempt that the user gave up.
final _library = Once<void>();
final _engine = Once<AppEngine>();
final _app = Once<AppState>();

/// Starts the core, and everything that the screens need.
Future<AppState> startApp(StartAttempt attempt) async {
  attempt.begin('Loading the core');
  await _library(
    () async => RustLib.init(externalLibrary: await _findLibrary()),
  );
  final state = Platform.isAndroid
      ? await _startOnAndroid(attempt)
      : await _startOnDesktop(attempt);
  attempt.begin('Reading the paired devices');
  await state.refreshDevices();
  return state;
}

/// The default would first look in a folder relative to the current one,
/// where someone else could have put a library.
Future<ExternalLibrary> _findLibrary() async => loadExternalLibrary(
  const ExternalLibraryLoaderConfig(
    stem: 'sharelink_bridge',
    ioDirectory: null,
    webPrefix: null,
  ),
);

Future<AppState> _startOnDesktop(StartAttempt attempt) async {
  attempt.begin('Starting the core');
  final engine = await _engine(AppEngine.start);
  attempt.begin('Preparing the screens');
  return _app(() async => AppState(engine));
}

Future<AppState> _startOnAndroid(StartAttempt attempt) async {
  attempt.begin('Asking Android for the folders');
  final files = await AndroidFiles.open();
  // Only the time that Android takes, never the key.
  Future<Uint8List> timed(String what, Future<Uint8List> result) async {
    attempt.log('Android begins to $what the key');
    final data = await result;
    attempt.log(data.isEmpty ? 'Android could not' : 'Android is done');
    return data;
  }

  attempt.begin('Starting the core');
  final engine = await _engine(
    () => AppEngine.startSealed(
      dataFolder: files.dataFolder,
      seal: (key) => timed('encrypt', files.sealKey(key)),
      open: (sealed) => timed('decrypt', files.openKey(sealed)),
    ),
  );
  attempt.begin('Preparing the screens');
  if (engine.settings().folder != files.receiveFolder) {
    // The first start. The user can change the name later.
    final settings = AppSettings(
      name: files.deviceName,
      folder: files.receiveFolder,
      reduceAnimations: false,
      lanAccess: false,
    );
    await engine.setSettings(settings: settings);
  }
  return _app(() async {
    final state = AppState(
      engine,
      pickFiles: files.pickFiles,
      pickFolder: files.pickFolder,
      canChangeReceiveFolder: false,
      publish: files.publish,
      cleanCopies: files.clean,
      showTransferring: files.showTransferring,
      showDownloads: files.showDownloads,
      openPage: files.openPage,
      takeShared: files.takeShared,
      camera: const AndroidCamera(),
    );
    files.onShared(state.loadShared);
    return state;
  });
}

Future<void> _deleteKey() async {
  final files = Platform.isAndroid ? await AndroidFiles.open() : null;
  await AppEngine.startOver(dataFolder: files?.dataFolder);
}

/// Starts the app. Shows the error if that fails, and offers to try again if
/// it takes too long.
class StartScreen extends StatefulWidget {
  const StartScreen({
    this.start = startApp,
    this.deleteKey = _deleteKey,
    super.key,
  });

  final Future<AppState> Function(StartAttempt attempt) start;
  final Future<void> Function() deleteKey;

  /// Far longer than a slow phone needs.
  static const patience = Duration(seconds: 20);

  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  int _attempts = 0;
  late StartAttempt _attempt;
  late Future<AppState> _state;
  Timer? _timer;
  bool _slow = false;

  /// Later attempts wait for this, so that the key is never deleted while the
  /// core runs.
  Future<void> _deleting = Future.value();

  @override
  void initState() {
    super.initState();
    _begin();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _begin() {
    final attempt = _attempt = StartAttempt(++_attempts);
    _slow = false;
    _timer?.cancel();
    final timer = _timer = Timer(StartScreen.patience, () {
      attempt.log('slow, still at: ${attempt.step}');
      setState(() => _slow = true);
    });
    // It can fail before the screen listens, which still shows the error then.
    _state = _run(attempt, timer)..ignore();
  }

  Future<AppState> _run(StartAttempt attempt, Timer timer) async {
    try {
      await _deleting;
      final state = await widget.start(attempt);
      attempt.log('Ready');
      return state;
    } catch (e) {
      attempt.log('failed with ${e.runtimeType} during: ${attempt.step}');
      rethrow;
    } finally {
      timer.cancel();
    }
  }

  void _retry() => setState(() {
    _attempt.abandon();
    _begin();
  });

  void _startOver() => setState(() {
    final deleting = _deleting = widget.deleteKey();
    _begin();
    // If it fails, the attempt that waits shows why. The next one starts anew.
    deleting.catchError((_) => _deleting = Future.value()).ignore();
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _state,
      builder: (context, snapshot) {
        final state = snapshot.data;
        if (state != null) return SharelinkApp(state: state);
        // While it tries again, the old error is still there.
        final ended = snapshot.connectionState == ConnectionState.done;
        return MaterialApp(
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child: ended && snapshot.hasError
                  ? StartProblem(
                      error: snapshot.error!,
                      onRetry: _retry,
                      onStartOver: _startOver,
                    )
                  : _slow
                  ? SlowStart(step: _attempt.step, onRetry: _retry)
                  : const CircularProgressIndicator(),
            ),
          ),
        );
      },
    );
  }
}

ThemeData appTheme(Brightness brightness) {
  final colors = ColorScheme.fromSeed(
    seedColor: const Color(0xFF00696E),
    brightness: brightness,
  );
  return ThemeData(
    colorScheme: colors,
    scaffoldBackgroundColor: colors.surfaceContainerLow,
    appBarTheme: AppBarTheme(
      backgroundColor: colors.surfaceContainerLow,
      scrolledUnderElevation: 0,
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      // Lighter than the page in both themes, so that cards stand out.
      color: brightness == Brightness.dark
          ? colors.surfaceContainerHigh
          : colors.surfaceContainerLowest,
      margin: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: colors.outlineVariant),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}

class SharelinkApp extends StatelessWidget {
  const SharelinkApp({required this.state, super.key});

  final AppState state;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: state.reduceAnimations,
      builder: (context, chosen, home) {
        final reduce = chosen || MediaQuery.disableAnimationsOf(context);
        ThemeData theme(Brightness brightness) => reduce
            ? appTheme(brightness).copyWith(pageTransitionsTheme: _still)
            : appTheme(brightness);
        return MaterialApp(
          title: 'Sharelink',
          // It covers a button.
          debugShowCheckedModeBanner: false,
          theme: theme(Brightness.light),
          darkTheme: theme(Brightness.dark),
          // Questions appear above every screen.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
            child: QuestionLayer(state: state, child: child!),
          ),
          home: home,
        );
      },
      child: SharedFilesLayer(
        state: state,
        child: HomeScreen(state: state),
      ),
    );
  }
}

final _still = PageTransitionsTheme(
  builders: {for (final p in TargetPlatform.values) p: const _NoTransition()},
);

/// Shows the next screen at once.
class _NoTransition extends PageTransitionsBuilder {
  const _NoTransition();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => child;
}
