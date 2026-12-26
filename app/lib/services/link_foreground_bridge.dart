import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class LinkForegroundBridge {
  LinkForegroundBridge._() {
    _channel.setMethodCallHandler(_handleCall);
  }

  static final LinkForegroundBridge instance = LinkForegroundBridge._();
  static const MethodChannel _channel =
      MethodChannel('dev.ghost.ghost_app/link');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  VoidCallback? onDisconnectRequested;

  Future<dynamic> _handleCall(MethodCall call) async {
    if (call.method == 'disconnect') {
      onDisconnectRequested?.call();
    }
  }

  Future<bool> requestNotificationPermission() async {
    if (!_isAndroid) return true;
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestNotificationPermission');
      return granted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> startOrUpdate({
    required String title,
    required String body,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
        'startOrUpdate',
        {'title': title, 'body': body},
      );
    } on MissingPluginException {
      // Ignored in tests / non-Android.
    } on PlatformException {
      // Ignored.
    }
  }

  Future<void> stop() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      // Ignored in tests / non-Android.
    } on PlatformException {
      // Ignored.
    }
  }
}
