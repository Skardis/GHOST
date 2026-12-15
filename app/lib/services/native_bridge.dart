import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class PickedPhoneFile {
  const PickedPhoneFile({required this.name, required this.bytes});

  final String name;
  final Uint8List bytes;
}

class InstalledAppVersion {
  const InstalledAppVersion({
    required this.versionName,
    required this.versionCode,
  });

  final String versionName;
  final int versionCode;
}

class NativeBridge {
  static const MethodChannel _wifiChannel =
      MethodChannel('dev.ghost.ghost_app/wifi');
  static const MethodChannel _filesChannel =
      MethodChannel('dev.ghost.ghost_app/files');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> connectWifiAp(String ssid, String password) async {
    if (!_isAndroid) return false;
    try {
      final ok = await _wifiChannel.invokeMethod<bool>(
        'connectWifiAp',
        {'ssid': ssid, 'password': password},
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  static Future<void> disconnectWifiAp() async {
    if (!_isAndroid) return;
    try {
      await _wifiChannel.invokeMethod<void>('disconnectWifiAp');
    } on MissingPluginException {
      // Ignored in tests.
    } on PlatformException {
      // Ignored.
    }
  }

  static Future<String?> getAppFilesDir() async {
    if (!_isAndroid) return null;
    try {
      return await _filesChannel.invokeMethod<String>('getAppFilesDir');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<String?> getAppCacheDir() async {
    if (!_isAndroid) return null;
    try {
      return await _filesChannel.invokeMethod<String>('getAppCacheDir');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<InstalledAppVersion?> getAppVersion() async {
    if (!_isAndroid) return null;
    try {
      final raw =
          await _filesChannel.invokeMapMethod<String, dynamic>('getAppVersion');
      if (raw == null) return null;
      final name = (raw['versionName'] as String?)?.trim();
      final code = (raw['versionCode'] as num?)?.toInt() ?? 0;
      if (name == null || name.isEmpty) return null;
      return InstalledAppVersion(versionName: name, versionCode: code);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<String> installApk(String path) async {
    if (!_isAndroid) return 'unsupported';
    try {
      return (await _filesChannel.invokeMethod<String>(
            'installApk',
            {'path': path},
          )) ??
          'failed';
    } on MissingPluginException {
      return 'unsupported';
    } on PlatformException catch (e) {
      return 'error:${e.message ?? e.code}';
    }
  }

  static Future<PickedPhoneFile?> pickFile() async {
    if (!_isAndroid) return null;
    try {
      final raw =
          await _filesChannel.invokeMapMethod<String, dynamic>('pickFile');
      if (raw == null) return null;
      final name = (raw['name'] as String?) ?? 'file.bin';
      final bytes = raw['bytes'] as Uint8List?;
      if (bytes == null) return null;
      return PickedPhoneFile(name: name, bytes: bytes);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<bool> saveFile(String name, Uint8List bytes) async {
    if (!_isAndroid) return false;
    try {
      final ok = await _filesChannel.invokeMethod<bool>(
        'saveFile',
        {'name': name, 'bytes': bytes},
      );
      return ok ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
