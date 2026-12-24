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
import 'start_problem.dart';

void main() => runApp(const StartScreen());

/// Starts the core, and shows the error if that fails.
class StartScreen extends StatefulWidget {
  const StartScreen({super.key});

  @override
  State<StartScreen> createState() => _StartScreenState();
}

class _StartScreenState extends State<StartScreen> {
  static bool _loaded = false;
  late Future<AppState> _state = _start();

  Future<AppState> _start() async {
    if (!_loaded) {
      await RustLib.init(externalLibrary: await _library());
      _loaded = true;
    }
    final state = Platform.isAndroid
        ? await _startOnAndroid()
        : AppState(
            await AppEngine.start(),
            openFolder: Platform.isLinux ? _openFolder : null,
          );
    await state.refreshDevices();
    return state;
  }

  /// The default would first look in a folder relative to the current one,
  /// where someone else could have put a library.
  Future<ExternalLibrary> _library() async => loadExternalLibrary(
    const ExternalLibraryLoaderConfig(
      stem: 'sharelink_bridge',
      ioDirectory: null,
      webPrefix: null,
    ),
  );

  Future<AppState> _startOnAndroid() async {
    final files = await AndroidFiles.open();
    final engine = await AppEngine.startSealed(
      dataFolder: files.dataFolder,
      seal: files.sealKey,
      open: files.openKey,
    );
    if (engine.settings().folder != files.receiveFolder) {
      // The first start. The user can change the name later.
      final settings = AppSettings(
        name: files.deviceName,
        folder: files.receiveFolder,
      );
      await engine.setSettings(settings: settings);
    }
    final state = AppState(
      engine,
      pickFiles: files.pickFiles,
      pickFolder: files.pickFolder,
      canChangeReceiveFolder: false,
      publish: files.publish,
      cleanCopies: files.clean,
      showTransferring: files.showTransferring,
      takeShared: files.takeShared,
    );
    files.onShared(state.loadShared);
    return state;
  }

  /// Opens the folder, never a file: those come from another device.
  Future<void> _openFolder(String path) async {
    await Process.start('xdg-open', [path], mode: ProcessStartMode.detached);
  }

  void _retry() => setState(() {
    _state = _start();
  });

  void _startOver() => setState(() {
    _state = _deleteKey().then((_) => _start());
  });

  Future<void> _deleteKey() async {
    final files = Platform.isAndroid ? await AndroidFiles.open() : null;
    await AppEngine.startOver(dataFolder: files?.dataFolder);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _state,
      builder: (context, snapshot) {
        final state = snapshot.data;
        if (state != null) return SharelinkApp(state: state);
        return MaterialApp(
          theme: appTheme(Brightness.light),
          darkTheme: appTheme(Brightness.dark),
          home: Scaffold(
            body: Center(
              child:
                  snapshot.hasError
                      // While it tries again, the old error is still there.
                      &&
                      snapshot.connectionState == ConnectionState.done
                  ? StartProblem(
                      error: snapshot.error!,
                      onRetry: _retry,
                      onStartOver: _startOver,
                    )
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
      color: colors.surfaceContainerLowest,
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
    return MaterialApp(
      title: 'Sharelink',
      // It covers a button.
      debugShowCheckedModeBanner: false,
      theme: appTheme(Brightness.light),
      darkTheme: appTheme(Brightness.dark),
      // Questions appear above every screen.
      builder: (context, child) => QuestionLayer(state: state, child: child!),
      home: SharedFilesLayer(
        state: state,
        child: HomeScreen(state: state),
      ),
    );
  }
}
