import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../models/macro_preset.dart';

class WidgetBridge {
  WidgetBridge._() {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  static final WidgetBridge instance = WidgetBridge._();

  static const MethodChannel _channel =
      MethodChannel('dev.ghost.ghost_app/widget');

  final StreamController<String> _triggered =
      StreamController<String>.broadcast();

  Stream<String> get onPresetTriggered => _triggered.stream;

  Future<String> Function(String presetId)? silentHandler;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'triggerPreset') {
      final id = call.arguments as String?;
      if (id != null && id.isNotEmpty) {
        _triggered.add(id);
      }
    } else if (call.method == 'runPresetSilent') {
      final id = call.arguments as String?;
      if (id == null || id.isEmpty) return 'Invalid preset';
      final handler = silentHandler;
      if (handler == null) {
        throw PlatformException(code: 'NOT_READY', message: 'App not ready');
      }
      return await handler(id);
    }
    return null;
  }

  bool get _isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<void> syncPresets(List<MacroPreset> presets) async {
    if (!_isAndroid) return;
    final payload = jsonEncode(
      presets
          .where((p) => p.showOnWidget)
          .map((p) => p.toWidgetMetadataJson())
          .toList(),
    );
    try {
      await _channel.invokeMethod<void>('updateWidget', {'presetsJson': payload});
    } on MissingPluginException {
      // Headless / test environment without native channel.
    } on PlatformException {
      // Ignore launcher-side errors so app startup never fails.
    }
  }

  Future<String?> consumePendingPresetId() async {
    if (!_isAndroid) return null;
    try {
      return await _channel.invokeMethod<String>('getPendingPresetId');
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<bool> requestPinWidget() async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('requestPinWidget');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> syncQuickTilePreset(MacroPreset? preset) async {
    if (!_isAndroid) return;
    try {
      await _channel.invokeMethod<void>('setQuickTilePreset', {
        'presetId': preset?.id,
        'presetName': preset?.name,
        'iconKey': preset?.iconKey ?? 'bolt',
      });
    } on MissingPluginException {
      // Headless / test environment.
    } on PlatformException {
      // Ignore system tile errors.
    }
  }

  Future<bool> requestAddQuickTile(MacroPreset? preset) async {
    if (!_isAndroid) return false;
    try {
      final res = await _channel.invokeMethod<bool>('requestAddQuickTile', {
        'presetId': preset?.id,
        'presetName': preset?.name,
        'iconKey': preset?.iconKey ?? 'bolt',
      });
      return res ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}
