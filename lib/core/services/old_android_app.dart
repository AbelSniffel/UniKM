/// UniKM 1.3.0 and older on Android, which used the app ID
/// "com.example.unikm". Their signing key is lost, so from 1.4.0 the app has
/// its own ID: it installs beside the old app instead of over it, and starts
/// with an empty library while the old one keeps its own.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract final class OldAndroidApp {
  static const _channel = MethodChannel('unikm/old_app');

  /// Whether the old app is still installed on this phone; false on other
  /// platforms.
  static Future<bool> isInstalled() async =>
      await _invoke<bool>('isInstalled') ?? false;

  /// Opens the old app, so its library can be exported. False when it
  /// could not be opened.
  static Future<bool> open() async => await _invoke<bool>('open') ?? false;

  /// Lets the user pick the old app's export in the system's file picker,
  /// which opens in the phone's Download folder. Returns a copy of the file
  /// in this app's cache, or null when nothing was picked.
  ///
  /// Throws a [PlatformException] when the file couldn't be read.
  static Future<String?> pickExport() async {
    if (!_isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('pickExport');
    } on MissingPluginException {
      return null;
    }
  }

  /// Asks the system to uninstall the old app, which confirms with the user
  /// first. Returns whether it's gone, or null when the uninstall couldn't be
  /// opened.
  static Future<bool?> uninstall() => _invoke<bool>('uninstall');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<T?> _invoke<T>(String method) async {
    if (!_isAndroid) return null;
    try {
      return await _channel.invokeMethod<T>(method);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
