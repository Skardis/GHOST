import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bitwarden/bw_client.dart';
import '../ble/ghost_ble_service.dart';
import '../hid/keymap.dart';
import '../models/app_settings.dart';
import '../models/ghost_device.dart';
import '../models/vault_item.dart';
import '../protocol/ghost_session.dart';

class AppController extends ChangeNotifier {
  AppController({
    GhostBleService? bleService,
    BitwardenClient? bitwardenClient,
  })  : ble = bleService ?? GhostBleService(),
        vault = bitwardenClient ?? BitwardenClient() {
    _bleSub = ble.onStateChanged.listen((_) => notifyListeners());
  }

  static const _prefBwEnabled = 'bw_enabled';
  static const _prefBwUrl = 'bw_server_url';
  static const _prefBwSelfSigned = 'bw_self_signed';
  static const _prefLayout = 'default_layout';
  static const _prefDelay = 'keystroke_delay_ms';

  final GhostBleService ble;
  final BitwardenClient vault;

  late final StreamSubscription<void> _bleSub;

  AppSettings _settings = const AppSettings();
  AppSettings get settings => _settings;

  PairedGhostDevice? _pairedDevice;
  PairedGhostDevice? get pairedDevice => _pairedDevice;

  bool _busyTyping = false;
  bool get busyTyping => _busyTyping;

  String? _lastStatusMessage;
  String? get lastStatusMessage => _lastStatusMessage;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    _settings = AppSettings(
      bitwardenEnabled: prefs.getBool(_prefBwEnabled) ?? false,
      bitwardenServerUrl:
          prefs.getString(_prefBwUrl) ?? 'https://vault.bitwarden.com',
      allowSelfSignedCerts: prefs.getBool(_prefBwSelfSigned) ?? false,
      defaultLayout: KeyboardLayout.fromStorageKey(prefs.getString(_prefLayout)),
      keystrokeDelayMs: prefs.getInt(_prefDelay) ?? 12,
    );
    _pairedDevice = await ble.getPairedDevice();
    notifyListeners();
  }

  Future<void> updateSettings(AppSettings next) async {
    final disabledVault = _settings.bitwardenEnabled && !next.bitwardenEnabled;
    _settings = next;
    if (disabledVault) {
      vault.lock();
    }
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefBwEnabled, next.bitwardenEnabled);
    await prefs.setString(_prefBwUrl, next.bitwardenServerUrl);
    await prefs.setBool(_prefBwSelfSigned, next.allowSelfSignedCerts);
    await prefs.setString(_prefLayout, next.defaultLayout.storageKey);
    await prefs.setInt(_prefDelay, next.keystrokeDelayMs);
  }

  Future<void> refreshPairedDevice() async {
    _pairedDevice = await ble.getPairedDevice();
    notifyListeners();
  }

  Future<void> connectPaired() async {
    final dev = _pairedDevice;
    if (dev == null) {
      throw StateError('No paired GHOST device saved.');
    }
    final ack = await ble.connectAndAuthenticate(dev.id);
    _lastStatusMessage =
        'Connected (FW v${ack.fwMajor}.${ack.fwMinor}, USB ${ack.usbReady ? "Ready" : "Not connected"})';
    notifyListeners();
  }

  Future<void> pairDevice({
    required String deviceId,
    required String deviceName,
    required void Function(String sasCode) onSasReady,
  }) async {
    await ble.pairAndSave(
      deviceId: deviceId,
      deviceName: deviceName,
      onSasReady: onSasReady,
    );
    _pairedDevice = await ble.getPairedDevice();
    _lastStatusMessage = 'Paired & connected to $deviceName';
    notifyListeners();
  }

  Future<void> forgetPaired() async {
    final dev = _pairedDevice;
    if (dev != null) {
      await ble.forgetPairedDevice(dev.id);
      _pairedDevice = null;
      _lastStatusMessage = 'Device forgotten';
      notifyListeners();
    }
  }

  Future<GhostAck> sendKeystrokes(List<HidKeystroke> keystrokes) async {
    _busyTyping = true;
    notifyListeners();
    try {
      final ack = await ble.sendKeystrokes(
        keystrokes,
        delayMs: _settings.keystrokeDelayMs,
      );
      _lastStatusMessage = switch (ack.status) {
        GhostAckStatus.ok => 'Keystrokes sent to PC',
        GhostAckStatus.busy => 'ESP32 is busy typing another sequence',
        GhostAckStatus.usbNotReady =>
          'USB HID not ready (plug native USB-C port into PC)',
        GhostAckStatus.aborted => 'Typing aborted',
        GhostAckStatus.invalidCommand => 'Invalid command',
      };
      return ack;
    } finally {
      _busyTyping = false;
      notifyListeners();
    }
  }

  Future<void> abortTyping() async {
    await ble.abortTyping();
    _busyTyping = false;
    _lastStatusMessage = 'Abort signal sent';
    notifyListeners();
  }

  Future<void> loginAndSyncVault({
    required String email,
    required String masterPassword,
    String? twoFactorCode,
  }) async {
    await vault.loginAndSync(
      serverUrl: _settings.bitwardenServerUrl,
      email: email,
      masterPassword: masterPassword,
      allowSelfSigned: _settings.allowSelfSignedCerts,
      twoFactorCode: twoFactorCode,
    );
    notifyListeners();
  }

  Future<List<VaultLoginItem>> syncVault() async {
    final items = await vault.syncVault(
      serverUrl: _settings.bitwardenServerUrl,
      allowSelfSigned: _settings.allowSelfSignedCerts,
    );
    notifyListeners();
    return items;
  }

  void lockVault() {
    vault.lock();
    notifyListeners();
  }

  @override
  void dispose() {
    _bleSub.cancel();
    ble.dispose();
    vault.lock();
    super.dispose();
  }
}
