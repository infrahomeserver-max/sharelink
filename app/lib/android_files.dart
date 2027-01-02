import 'package:flutter/services.dart';

import 'app_update.dart';
import 'notifications.dart';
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

/// The notifications, through Notifications.kt.
class AndroidNotifications implements PhoneNotifications {
  const AndroidNotifications();

  @override
  Future<void> showTransfers(List<TransferNote> notes) =>
      AndroidFiles._channel.invokeMethod<void>('showTransfers', [
        for (final note in notes)
          {
            'number': note.number,
            'title': note.title,
            'text': note.text,
            'percent': note.percent,
            'canPause': note.canPause,
            'canCancel': note.canCancel,
          },
      ]);

  @override
  Future<void> showOffers(List<OfferNote> notes) =>
      AndroidFiles._channel.invokeMethod<void>('showOffers', [
        for (final note in notes)
          {'number': note.number, 'title': note.title, 'text': note.text},
      ]);

  @override
  Future<bool> mustAsk() async =>
      await AndroidFiles._channel.invokeMethod<bool>('mustAskToNotify') ??
      false;

  @override
  Future<void> answer({required bool yes}) =>
      AndroidFiles._channel.invokeMethod<void>('answerToNotify', yes);
}

/// Updates, through Updater.kt.
class AndroidInstaller implements PhoneInstaller {
  const AndroidInstaller();

  @override
  Future<bool> mustAllow() async =>
      await AndroidFiles._channel.invokeMethod<bool>('mustAllowInstalling') ??
      false;

  @override
  Future<bool> allow(String version) async {
    try {
      return await AndroidFiles._channel.invokeMethod<bool>(
            'allowInstalling',
            version,
          ) ??
          false;
    } on PlatformException catch (e) {
      throw e.message ?? 'Android could not show the page';
    }
  }

  @override
  Future<String> allowedMeanwhile() async =>
      await AndroidFiles._channel.invokeMethod<String>('allowedMeanwhile') ??
      '';

  @override
  Future<void> install(String path, String version) async {
    try {
      await AndroidFiles._channel.invokeMethod<void>('install', [
        path,
        version,
      ]);
    } on PlatformException catch (e) {
      throw e.message ?? 'Android could not install the update';
    }
  }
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

  /// Calls [onShared] when another app shares files while this one is running,
  /// [onPressed] for a button in a notification, and [onNotInstalled] when
  /// Android has not installed an update.
  void listen({
    required Future<void> Function() onShared,
    required void Function(String button, int number) onPressed,
    required void Function(String why) onNotInstalled,
  }) {
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'shared':
          await onShared();
        case 'pressed':
          final [button as String, number as int] = call.arguments as List;
          onPressed(button, number);
        case 'notInstalled':
          onNotInstalled(call.arguments as String);
      }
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

  /// Shows Downloads/Sharelink in the phone's file manager.
  Future<void> showDownloads() async {
    try {
      await _channel.invokeMethod<void>('showDownloads');
    } on PlatformException catch (e) {
      throw e.message ?? 'could not show the folder';
    }
  }

  /// Makes the phone's bars and the window fit the app's theme.
  Future<void> showTheme({required bool dark}) =>
      _channel.invokeMethod<void>('showTheme', dark);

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
