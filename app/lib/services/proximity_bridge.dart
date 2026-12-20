import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class ProximityBridge {
  ProximityBridge._() {
    _channel.setMethodCallHandler(_handleCall);
  }

  static final ProximityBridge instance = ProximityBridge._();
  static const MethodChannel _channel =
      MethodChannel('dev.ghost.ghost_app/proximity');

  static bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  VoidCallback? onStopRequested;
  VoidCallback? onConfirmUnlockRequested;
  VoidCallback? onDismissUnlockRequested;

  Future<dynamic> _handleCall(MethodCall call) async {
    switch (call.method) {
      case 'stop':
        onStopRequested?.call();
      case 'confirmUnlock':
        onConfirmUnlockRequested?.call();
      case 'dismissUnlock':
        onDismissUnlockRequested?.call();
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
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  Future<void> showUnlockPrompt({
    required String title,
    required String body,
  }) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>(
        'showUnlockPrompt',
        {'title': title, 'body': body},
      );
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }

  Future<void> cancelUnlockPrompt() async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('cancelUnlockPrompt');
    } on MissingPluginException {
      // Ignored.
    } on PlatformException {
      // Ignored.
    }
  }
}
