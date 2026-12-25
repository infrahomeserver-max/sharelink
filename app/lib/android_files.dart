import 'package:flutter/services.dart';

import 'scan_screen.dart';

/// The camera, through QrCamera.kt.
class AndroidCamera implements QrCamera {
  const AndroidCamera();

  @override
  Future<void> open() async {
    try {
      await AndroidFiles._channel.invokeMethod<void>('openCamera');
    } on PlatformException catch (e) {
      throw e.message ?? 'the camera could not be opened';
    }
  }

  @override
  Future<CameraPicture?> next() async {
    final picture = await AndroidFiles._channel.invokeMapMethod<String, Object>(
      'nextPicture',
    );
    if (picture == null) return null;
    return CameraPicture(
      grey: picture['grey']! as Uint8List,
      width: picture['width']! as int,
      height: picture['height']! as int,
      quarterTurns: picture['turns']! as int,
    );
  }

  @override
  Future<void> close() =>
      AndroidFiles._channel.invokeMethod<void>('closeCamera');
}

/// Files on Android, where apps get no paths to shared files.
/// The other side is MainActivity.kt.
class AndroidFiles {
  AndroidFiles._(this.dataFolder, this.receiveFolder, this.deviceName);

  static const _channel = MethodChannel('sharelink/files');

  final String dataFolder;

  /// Private to the app. [publish] moves finished files on from here.
  final String receiveFolder;
  final String deviceName;

  static Future<AndroidFiles> open() async {
    final folders = await _channel.invokeMapMethod<String, String>('folders');
    return AndroidFiles._(
      folders!['data']!,
      folders['received']!,
      folders['name']!,
    );
  }

  /// Encrypts this device's key with Android's key store. Like [openKey], only
  /// carries the bytes from the core to Android and back. Empty if it fails.
  Future<Uint8List> sealKey(Uint8List key) => _crypt('sealKey', key);

  Future<Uint8List> openKey(Uint8List sealed) => _crypt('openKey', sealed);

  Future<Uint8List> _crypt(String method, Uint8List data) async {
    try {
      return await _channel.invokeMethod<Uint8List>(method, data) ??
          Uint8List(0);
    } on PlatformException {
      return Uint8List(0);
    }
  }

  /// Copies the chosen files, and returns the paths of the copies.
  Future<List<String>> pickFiles() async {
    try {
      return await _channel.invokeListMethod<String>('pick') ?? const [];
    } on PlatformException catch (e) {
      throw e.message ?? 'could not open the files';
    }
  }

  /// Copies the chosen folder, and returns the path of the copy. Null if the
  /// user chose none.
  Future<String?> pickFolder() async {
    try {
      return await _channel.invokeMethod<String>('pickFolder');
    } on PlatformException catch (e) {
      throw e.message ?? 'could not open the folder';
    }
  }

  /// Calls [then] when another app shares files while this one is running.
  void onShared(Future<void> Function() then) {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shared') await then();
    });
  }

  /// Copies the files that another app shared, and returns the paths of the
  /// copies. Empty if there are none, or if they were taken before.
  Future<List<String>> takeShared() async {
    try {
      return await _channel.invokeListMethod<String>('takeShared') ?? const [];
    } on PlatformException catch (e) {
      throw e.message ?? 'could not open the files';
    }
  }

  /// Deletes the copies made for sending, except those in [needed].
  Future<void> clean(List<String> needed) =>
      _channel.invokeMethod<void>('clean', needed);

  /// Keeps the app running in the background, with [text] in a notification,
  /// until called with null.
  Future<void> showTransferring(String? text) =>
      _channel.invokeMethod<void>('transferring', text);

  /// Shows Downloads/Sharelink in the phone's file manager.
  Future<void> showDownloads() async {
    try {
      await _channel.invokeMethod<void>('showDownloads');
    } on PlatformException catch (e) {
      throw e.message ?? 'could not show the folder';
    }
  }

  /// Opens a page in the browser.
  Future<void> openPage(String url) async {
    try {
      await _channel.invokeMethod<void>('openPage', url);
    } on PlatformException catch (e) {
      throw e.message ?? 'could not open the browser';
    }
  }

  /// Moves received files to Downloads/Sharelink, also those left over from
  /// an earlier run.
  Future<void> publish(List<String> paths) async {
    try {
      await _channel.invokeMethod<void>('publish', paths);
    } on PlatformException catch (e) {
      throw e.message ?? 'could not save the files in Downloads';
    }
  }
}
