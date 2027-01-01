import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';

import 'src/rust/api/engine.dart';
import 'theme.dart';

/// A grey picture, with one byte for each pixel.
class CameraPicture {
  const CameraPicture({
    required this.grey,
    required this.width,
    required this.height,
    required this.quarterTurns,
  });

  final Uint8List grey;
  final int width;
  final int height;

  /// To the right, until it is upright on the screen.
  final int quarterTurns;
}

abstract interface class QrCamera {
  /// Asks the user for permission, if needed. Throws a text if it fails.
  Future<void> open();

  /// The next picture. Null once the camera is closed.
  Future<CameraPicture?> next();

  Future<void> close();
}

/// Shows what the camera sees until there is a pairing code in it. Returns the
/// link. The core reads the code, and nothing of the pictures is kept.
class ScanScreen extends StatefulWidget {
  const ScanScreen({required this.engine, required this.camera, super.key});

  final AppEngine engine;
  final QrCamera camera;

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  ui.Image? _shown;
  int _quarterTurns = 0;
  bool _drawing = false;
  bool _otherCode = false;
  bool _watched = false;
  bool _closed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_scan());
  }

  /// Not only in [dispose], which waits until the screen has moved away. Until
  /// then, the camera would stay on, and the scanner can be opened again.
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_watched) return;
    _watched = true;
    final left = ModalRoute.of(context)?.popped;
    if (left != null) unawaited(left.then((_) => _close()));
  }

  /// Only once, or it would close the camera of a scanner opened after this.
  void _close() {
    if (_closed) return;
    _closed = true;
    unawaited(widget.camera.close().catchError((_) {}));
  }

  @override
  void dispose() {
    _close();
    _shown?.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    try {
      await widget.camera.open();
      while (!_closed) {
        final picture = await widget.camera.next();
        if (_closed) return;
        // The app was hidden, or another one took the camera.
        if (picture == null) return _leave(null);
        _show(picture);
        final code = await widget.engine.readCode(
          grey: picture.grey,
          width: picture.width,
          height: picture.height,
        );
        if (_closed) return;
        if (code.link.isNotEmpty) return _leave(code.link);
        if (code.found && !_otherCode) setState(() => _otherCode = true);
      }
    } catch (e) {
      if (!_closed) setState(() => _error = '$e');
    }
  }

  /// A question can be on top, so this closes only the scanner.
  void _leave(String? link) {
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    Navigator.of(context).removeRoute(route, link);
  }

  /// Skips pictures while an earlier one is still being prepared.
  void _show(CameraPicture picture) {
    if (_drawing) return;
    _drawing = true;
    // Half the size is enough to aim.
    final width = picture.width ~/ 2;
    final height = picture.height ~/ 2;
    final colors = Uint32List(width * height);
    for (var y = 0, at = 0; y < height; y++) {
      final row = y * 2 * picture.width;
      for (var x = 0; x < width; x++, at++) {
        colors[at] = 0xFF000000 | picture.grey[row + x * 2] * 0x010101;
      }
    }
    ui.decodeImageFromPixels(
      colors.buffer.asUint8List(),
      width,
      height,
      ui.PixelFormat.rgba8888,
      (image) {
        _drawing = false;
        if (!mounted) return image.dispose();
        final old = _shown;
        setState(() {
          _shown = image;
          _quarterTurns = picture.quarterTurns;
        });
        old?.dispose();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final error = _error;
    return Scaffold(
      appBar: AppBar(title: const Text('Scan QR')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Center(
                child: error != null
                    ? Padding(
                        padding: const EdgeInsets.all(Gap.huge),
                        child: Text(
                          error,
                          textAlign: TextAlign.center,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      )
                    : _shown == null
                    ? const CircularProgressIndicator()
                    : RotatedBox(
                        quarterTurns: _quarterTurns,
                        child: Semantics(
                          label: 'Camera picture',
                          image: true,
                          child: RawImage(image: _shown, fit: BoxFit.contain),
                        ),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(Gap.large),
              child: Text(
                _otherCode
                    ? 'This is not a pairing code of Sharelink. Choose "Pair '
                          'a device" on the other device, and scan the code '
                          'there.'
                    : 'Point the camera at the code on the other device. '
                          'Pictures are neither stored nor sent.',
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
