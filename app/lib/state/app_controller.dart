import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bitwarden/bw_client.dart';
import '../ble/ghost_ble_service.dart';
import '../hid/keymap.dart';
import '../models/app_settings.dart';
import '../models/ghost_device.dart';
import '../models/led_config.dart';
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
  static const _prefLayoutId = 'default_layout';
  static const _prefEnabledLayouts = 'enabled_layout_ids';
  static const _prefCustomLayouts = 'custom_layouts_json';
  static const _prefPressEnter = 'press_enter_after_typing';
  static const _prefDelay = 'keystroke_delay_ms';

  final GhostBleService ble;
  final BitwardenClient vault;

  late final StreamSubscription<void> _bleSub;

  AppSettings _settings = const AppSettings();
  AppSettings get settings => _settings;

  List<KeyboardLayoutProfile> _customLayouts = const [];
  List<KeyboardLayoutProfile> get customLayouts => _customLayouts;

  List<KeyboardLayoutProfile> get allLayouts => [
        ...BuiltInLayouts.all,
        ..._customLayouts,
      ];

  List<KeyboardLayoutProfile> get enabledLayouts {
    final byId = {for (final l in allLayouts) l.id: l};
    final out = <KeyboardLayoutProfile>[];
    for (final id in _settings.enabledLayoutIds) {
      final found = byId[id];
      if (found != null) out.add(found);
    }
    return out.isNotEmpty ? out : [BuiltInLayouts.usQwerty];
  }

  KeyboardLayoutProfile layoutById(String id) {
    return allLayouts.firstWhere(
      (l) => l.id == id,
      orElse: () => enabledLayouts.first,
    );
  }

  KeyboardLayoutProfile get defaultLayout => layoutById(_settings.defaultLayoutId);

  List<PairedGhostDevice> _pairedDevices = const [];
  List<PairedGhostDevice> get pairedDevices => _pairedDevices;

  Set<String> _selectedTargetIds = {};
  Set<String> get selectedTargetIds => _selectedTargetIds;

  bool get isAllTargetsSelected =>
      _pairedDevices.isNotEmpty &&
      _pairedDevices.every((d) => _selectedTargetIds.contains(d.id));

  List<PairedGhostDevice> get selectedTargets => _pairedDevices
      .where((d) => _selectedTargetIds.contains(d.id))
      .toList();

  bool _busyTyping = false;
  bool get busyTyping => _busyTyping;

  String? _lastStatusMessage;
  String? get lastStatusMessage => _lastStatusMessage;

  DongleLedConfig _lastLedConfig = DongleLedConfig.defaults();
  DongleLedConfig get lastLedConfig => _lastLedConfig;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();

    final customRaw = prefs.getString(_prefCustomLayouts);
    if (customRaw != null && customRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(customRaw) as List<dynamic>;
        _customLayouts = decoded
            .map((e) => KeyboardLayoutProfile.fromJson(e as Map<String, dynamic>))
            .toList();
      } catch (_) {
        _customLayouts = const [];
      }
    }

    final savedEnabled = prefs.getStringList(_prefEnabledLayouts);
    final validAllIds = allLayouts.map((l) => l.id).toSet();
    final enabled = (savedEnabled != null && savedEnabled.isNotEmpty)
        ? savedEnabled.where(validAllIds.contains).toList()
        : List<String>.from(BuiltInLayouts.defaultEnabledIds);
    if (enabled.isEmpty) {
      enabled.add('us');
    }

    var defaultId = prefs.getString(_prefLayoutId) ?? enabled.first;
    if (!enabled.contains(defaultId)) {
      defaultId = enabled.first;
    }

    _settings = AppSettings(
      bitwardenEnabled: prefs.getBool(_prefBwEnabled) ?? false,
      bitwardenServerUrl:
          prefs.getString(_prefBwUrl) ?? 'https://vault.bitwarden.com',
      allowSelfSignedCerts: prefs.getBool(_prefBwSelfSigned) ?? false,
      defaultLayoutId: defaultId,
      enabledLayoutIds: enabled,
      pressEnterAfterTyping: prefs.getBool(_prefPressEnter) ?? true,
      keystrokeDelayMs: (prefs.getInt(_prefDelay) ?? 12).clamp(2, 50),
    );
    await refreshPairedDevices();
  }

  Future<void> updateSettings(AppSettings next) async {
    final disabledVault = _settings.bitwardenEnabled && !next.bitwardenEnabled;
    var enabled = next.enabledLayoutIds;
    if (enabled.isEmpty) {
      enabled = ['us'];
    }
    var defaultId = next.defaultLayoutId;
    if (!enabled.contains(defaultId)) {
      defaultId = enabled.first;
    }

    _settings = next.copyWith(
      enabledLayoutIds: enabled,
      defaultLayoutId: defaultId,
      keystrokeDelayMs: next.keystrokeDelayMs.clamp(2, 50),
    );
    if (disabledVault) {
      vault.lock();
    }
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefBwEnabled, _settings.bitwardenEnabled);
    await prefs.setString(_prefBwUrl, _settings.bitwardenServerUrl);
    await prefs.setBool(_prefBwSelfSigned, _settings.allowSelfSignedCerts);
    await prefs.setString(_prefLayoutId, _settings.defaultLayoutId);
    await prefs.setStringList(_prefEnabledLayouts, _settings.enabledLayoutIds);
    await prefs.setBool(_prefPressEnter, _settings.pressEnterAfterTyping);
    await prefs.setInt(_prefDelay, _settings.keystrokeDelayMs);
  }

  Future<void> toggleLayoutEnabled(String id) async {
    final current = List<String>.from(_settings.enabledLayoutIds);
    if (current.contains(id)) {
      if (current.length <= 1) return; // Always keep at least 1 active
      current.remove(id);
    } else {
      current.add(id);
    }
    await updateSettings(_settings.copyWith(enabledLayoutIds: current));
  }

  Future<void> addOrReplaceCustomLayout(KeyboardLayoutProfile profile) async {
    final next = _customLayouts.where((l) => l.id != profile.id).toList()
      ..add(profile);
    _customLayouts = next;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefCustomLayouts,
      jsonEncode(_customLayouts.map((l) => l.toJson()).toList()),
    );

    final enabled = List<String>.from(_settings.enabledLayoutIds);
    if (!enabled.contains(profile.id)) {
      enabled.add(profile.id);
    }
    await updateSettings(_settings.copyWith(enabledLayoutIds: enabled));
  }

  Future<void> removeCustomLayout(String id) async {
    _customLayouts = _customLayouts.where((l) => l.id != id).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefCustomLayouts,
      jsonEncode(_customLayouts.map((l) => l.toJson()).toList()),
    );
    final enabled = _settings.enabledLayoutIds.where((x) => x != id).toList();
    await updateSettings(_settings.copyWith(enabledLayoutIds: enabled));
  }

  Future<void> refreshPairedDevices() async {
    _pairedDevices = await ble.getPairedDevices();
    final validIds = _pairedDevices.map((d) => d.id).toSet();
    _selectedTargetIds = _selectedTargetIds.intersection(validIds);
    if (_selectedTargetIds.isEmpty && _pairedDevices.isNotEmpty) {
      _selectedTargetIds = {_pairedDevices.first.id};
    }
    notifyListeners();
  }

  void toggleTarget(String id) {
    if (_selectedTargetIds.contains(id)) {
      if (_selectedTargetIds.length > 1) {
        _selectedTargetIds = {..._selectedTargetIds}..remove(id);
      }
    } else {
      _selectedTargetIds = {..._selectedTargetIds, id};
    }
    notifyListeners();
  }

  void selectAllTargets() {
    if (isAllTargetsSelected && _pairedDevices.isNotEmpty) {
      _selectedTargetIds = {_pairedDevices.first.id};
    } else {
      _selectedTargetIds = _pairedDevices.map((d) => d.id).toSet();
    }
    notifyListeners();
  }

  void selectOnlyTarget(String id) {
    _selectedTargetIds = {id};
    notifyListeners();
  }

  Future<void> connectDevice(String id) async {
    final ack = await ble.connectAndAuthenticate(id);
    _lastStatusMessage =
        'Connected (FW v${ack.fwMajor}.${ack.fwMinor}, USB ${ack.usbReady ? "Ready" : "Not connected"})';
    notifyListeners();
  }

  Future<void> disconnectDevice(String id) async {
    await ble.disconnectDevice(id);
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
    await refreshPairedDevices();
    _selectedTargetIds = {..._selectedTargetIds, deviceId};
    _lastStatusMessage = 'Paired & connected to $deviceName';
    notifyListeners();
  }

  Future<void> renameDevice(String id, String? alias) async {
    await ble.renamePairedDevice(id, alias);
    await refreshPairedDevices();
  }

  Future<void> forgetDevice(String id) async {
    await ble.forgetPairedDevice(id);
    await refreshPairedDevices();
    _lastStatusMessage = 'Device removed';
    notifyListeners();
  }

  Future<List<DongleSendResult>> sendKeystrokesToSelected(
    List<HidKeystroke> keystrokes,
  ) async {
    final targets = selectedTargets;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle selected');
    }

    _busyTyping = true;
    notifyListeners();
    try {
      final results = await ble.sendKeystrokesToTargets(
        targets: targets,
        keystrokes: keystrokes,
        delayMs: _settings.keystrokeDelayMs,
      );

      final okCount = results.where((r) => r.ok).length;
      if (results.length == 1) {
        final r = results.first;
        if (r.error != null) {
          _lastStatusMessage = '${r.deviceName}: ${r.error}';
        } else {
          _lastStatusMessage = switch (r.ack!.status) {
            GhostAckStatus.ok => 'Sent to ${r.deviceName}',
            GhostAckStatus.busy => '${r.deviceName}: busy',
            GhostAckStatus.usbNotReady =>
              '${r.deviceName}: USB HID not connected to PC',
            GhostAckStatus.aborted => '${r.deviceName}: aborted',
            GhostAckStatus.invalidCommand => '${r.deviceName}: invalid command',
          };
        }
      } else {
        _lastStatusMessage = 'Sent to $okCount / ${results.length} dongles';
      }
      return results;
    } finally {
      _busyTyping = false;
      notifyListeners();
    }
  }

  Future<void> abortTyping() async {
    await ble.abortTargets(_selectedTargetIds);
    _busyTyping = false;
    _lastStatusMessage = 'Abort sent';
    notifyListeners();
  }

  Future<DongleLedConfig> fetchLedConfig() async {
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle paired');
    }
    final cfg = await ble.getLedConfig(targets.first.id);
    _lastLedConfig = cfg;
    notifyListeners();
    return cfg;
  }

  Future<List<DongleSendResult>> saveLedConfig(DongleLedConfig config) async {
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle paired');
    }
    final results = await ble.setLedConfigToTargets(
      targets: targets,
      config: config,
    );
    if (results.any((r) => r.ok)) {
      _lastLedConfig = config;
    }
    notifyListeners();
    return results;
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
