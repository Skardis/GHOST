import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ShareBridge {
  ShareBridge._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final ShareBridge instance = ShareBridge._();

  static const MethodChannel _channel =
      MethodChannel('dev.ghost.ghost_app/share');

  final StreamController<String> _sharedText =
      StreamController<String>.broadcast();
  final StreamController<String> _deepLinks =
      StreamController<String>.broadcast();

  Stream<String> get onSharedText => _sharedText.stream;
  Stream<String> get onDeepLink => _deepLinks.stream;

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'sharedText') {
      final text = call.arguments as String?;
      if (text != null && text.isNotEmpty) {
        _sharedText.add(text);
      }
    } else if (call.method == 'deepLink') {
      final uri = call.arguments as String?;
      if (uri != null && uri.isNotEmpty) {
        _deepLinks.add(uri);
      }
    }
    return null;
  }

  Future<String?> consumePendingSharedText() async {
    if (!_isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<String>('getPendingSharedText');
      if (res == null || res.isEmpty) return null;
      return res;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<String?> consumePendingDeepLink() async {
    if (!_isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<String>('getPendingDeepLink');
      if (res == null || res.isEmpty) return null;
      return res;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
