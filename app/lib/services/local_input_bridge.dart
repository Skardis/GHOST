import 'dart:io';

import 'package:flutter/services.dart';

import '../hid/keymap.dart';

class LocalInputResult {
  const LocalInputResult({
    required this.ok,
    required this.code,
    required this.detail,
  });

  final bool ok;
  final String code;
  final String detail;
}

class LocalInputBridge {
  LocalInputBridge._();

  static final LocalInputBridge instance = LocalInputBridge._();

  static const _channel = MethodChannel('dev.ghost.ghost_app/local_input');

  Future<bool> isAccessibilityEnabled() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isAccessibilityEnabled') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> isServiceConnected() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('isServiceConnected') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<String?> getDeviceModel() async {
    if (!Platform.isAndroid) return null;
    try {
      final res = await _channel.invokeMethod<String>('getDeviceModel');
      final trimmed = res?.trim() ?? '';
      return trimmed.isEmpty ? null : trimmed;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> openAccessibilitySettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAccessibilitySettings') ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<bool> openAppDetailsSettings() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _channel.invokeMethod<bool>('openAppDetailsSettings') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<LocalInputResult> typeText(
    String text, {
    bool pressEnter = false,
  }) async {
    if (!Platform.isAndroid) {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local direct input is only available on Android',
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'typeText',
        {'text': text, 'pressEnter': pressEnter},
      );
      return _parseResult(raw);
    } on MissingPluginException {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local input bridge unavailable',
      );
    } on PlatformException catch (e) {
      return LocalInputResult(
        ok: false,
        code: e.code,
        detail: e.message ?? 'Local typeText failed',
      );
    }
  }

  Future<LocalInputResult> sendKeystrokes(List<HidKeystroke> keystrokes) async {
    if (!Platform.isAndroid) {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local direct input is only available on Android',
      );
    }
    final bytes = Uint8List(keystrokes.length * 2);
    for (var i = 0; i < keystrokes.length; i++) {
      bytes[i * 2] = keystrokes[i].modifier & 0xFF;
      bytes[i * 2 + 1] = keystrokes[i].keycode & 0xFF;
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'sendKeystrokes',
        {'bytes': bytes},
      );
      return _parseResult(raw);
    } on MissingPluginException {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local input bridge unavailable',
      );
    } on PlatformException catch (e) {
      return LocalInputResult(
        ok: false,
        code: e.code,
        detail: e.message ?? 'Local sendKeystrokes failed',
      );
    }
  }

  Future<LocalInputResult> sendConsumerKey(int usageId) async {
    if (!Platform.isAndroid) {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local media keys are only available on Android',
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>(
        'sendConsumerKey',
        {'usageId': usageId},
      );
      return _parseResult(raw);
    } on MissingPluginException {
      return const LocalInputResult(
        ok: false,
        code: 'unsupported',
        detail: 'Local input bridge unavailable',
      );
    } on PlatformException catch (e) {
      return LocalInputResult(
        ok: false,
        code: e.code,
        detail: e.message ?? 'Local consumer key failed',
      );
    }
  }

  LocalInputResult _parseResult(Map<String, dynamic>? raw) {
    if (raw == null) {
      return const LocalInputResult(
        ok: false,
        code: 'error',
        detail: 'No response from Android input service',
      );
    }
    return LocalInputResult(
      ok: raw['ok'] == true,
      code: (raw['code'] as String?) ?? (raw['ok'] == true ? 'ok' : 'error'),
      detail: (raw['detail'] as String?) ?? '',
    );
  }
}
