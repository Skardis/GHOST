import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../bitwarden/bw_client.dart';
import '../ble/ghost_ble_service.dart';
import '../hid/keymap.dart';
import '../keepass/kdbx_reader.dart';
import '../keepass/keepass_client.dart';
import '../link/link_controller.dart';
import '../link/link_crypto.dart';
import '../models/app_settings.dart';
import '../models/fido_drive.dart';
import '../models/ghost_device.dart';
import '../models/led_config.dart';
import '../models/macro_deck.dart';
import '../models/macro_preset.dart';
import '../models/vault_item.dart';
import '../protocol/fido_backup.dart';
import '../protocol/ghost_session.dart';
import '../services/biometric_service.dart';
import '../services/firmware_update_service.dart';
import '../services/local_input_bridge.dart';
import '../services/native_bridge.dart';
import '../services/proximity_bridge.dart';
import '../services/proximity_engine.dart';
import '../services/widget_bridge.dart';
import '../storage/fat_fs.dart';
import '../storage/wifi_bridge_client.dart';

class BleInternalSectorStore implements SectorStore {
  BleInternalSectorStore(this.ble, this.deviceId);

  final GhostBleService ble;
  final String deviceId;

  @override
  Future<Uint8List> readSector(int lba) => ble.readStorageSector(deviceId, lba);

  @override
  Future<void> writeSector(int lba, Uint8List sector512) async {
    await ble.writeStorageSector(deviceId, lba, sector512);
  }
}

enum DongleCompatibility {
  compatible,
  firmwareTooOld,
  appTooOld,
}

class AppController extends ChangeNotifier {
  AppController({
    GhostBleService? bleService,
    BitwardenClient? bitwardenClient,
    FirmwareUpdateService? firmwareUpdateService,
  })  : ble = bleService ?? GhostBleService(),
        vault = bitwardenClient ?? BitwardenClient(),
        firmwareUpdates = firmwareUpdateService ?? FirmwareUpdateService() {
    _bleSub = ble.onStateChanged.listen((_) {
      if (!ble.isAnyAuthenticated) {
        _usbMouseEnabled = false;
      }
      link.notifyLocalDongleChanged();
      notifyListeners();
    });
    ble.onAutoConnected = _onDeviceAuthenticated;
    wifiBridge.addListener(_onWifiBridgeChanged);
    link = LinkController(
      onRemoteTypeKeystrokes: _executeRemoteKeystrokes,
      onRemoteTypeText: _executeRemoteTypeText,
      onRemoteConsumerKey: _executeRemoteConsumerKey,
      onRemoteMouseReport: _executeRemoteMouseReport,
      onRemoteAbort: abortTyping,
      readDongleStatus: _readLocalDongleStatus,
      readDirectInputStatus: _readLocalDirectInputStatus,
    );
    link.addListener(_onLinkChanged);
  }

  void _onWifiBridgeChanged() => notifyListeners();
  void _onLinkChanged() => notifyListeners();

  static const _prefBwEnabled = 'bw_enabled';
  static const _prefBwUrl = 'bw_server_url';
  static const _prefBwSelfSigned = 'bw_self_signed';
  static const _prefBwBiometric = 'ghost_bw_biometric';
  static const _prefBwEmail = 'ghost_bw_email';
  static const _prefKpEnabled = 'ghost_kp_enabled';
  static const _prefKpBiometric = 'ghost_kp_biometric';
  static const _prefVaultSource = 'ghost_vault_source';
  static const _prefKpFileName = 'ghost_kp_file_name';
  static const _prefKpFilePath = 'ghost_kp_file_path';
  static const _prefLayoutId = 'default_layout';
  static const _prefEnabledLayouts = 'enabled_layout_ids';
  static const _prefCustomLayouts = 'custom_layouts_json';
  static const _prefPressEnter = 'press_enter_after_typing';
  static const _prefDelay = 'keystroke_delay_ms';
  static const _prefTouchSens = 'touchpad_sensitivity';
  static const _prefScrollSens = 'scroll_sensitivity';
  static const _prefNaturalScroll = 'natural_scroll';
  static const _prefKineticScroll = 'kinetic_scroll';
  static const _prefMouseSmoothing = 'mouse_smoothing';
  static const _prefHighRateBleMouse = 'high_rate_ble_mouse';
  static const _prefTouchpadReportIntervalMs = 'touchpad_report_interval_ms';
  static const _prefJigglerInterval = 'jiggler_interval_secs';
  static const _prefPointerMode = 'pointer_mode';
  static const _prefDirectDriveMb = 'ghost_direct_drive_mb';
  static const _prefAppLock = 'ghost_app_lock_enabled';
  static const _prefAutoCheckUpdates = 'ghost_auto_check_updates';
  static const _prefIncludePreReleases = 'ghost_include_prereleases';
  static const _prefGithubRepo = 'ghost_github_repo';
  static const _prefGithubRepoPrivate = 'ghost_github_repo_private';
  static const _prefExperimental = 'ghost_experimental_features';
  static const _prefProxEnabled = 'ghost_prox_enabled';
  static const _prefProxDeviceId = 'ghost_prox_device_id';
  static const _prefProxLockRssi = 'ghost_prox_lock_rssi';
  static const _prefProxUnlockRssi = 'ghost_prox_unlock_rssi';
  static const _prefProxLockDelay = 'ghost_prox_lock_delay_secs';
  static const _prefProxUnlockDelay = 'ghost_prox_unlock_delay_secs';
  static const _prefProxLockAction = 'ghost_prox_lock_action';
  static const _prefProxAutoUnlock = 'ghost_prox_auto_unlock';
  static const _prefProxUnlockPresetId = 'ghost_prox_unlock_preset_id';
  static const _prefProxUnlockConfirm = 'ghost_prox_unlock_confirm';
  static const _prefProxUnlockExpiryMins = 'ghost_prox_unlock_expiry_mins';
  static const _prefProxWakeBeforeUnlock = 'ghost_prox_wake_before_unlock';
  static const _prefQuickTilePresetId = 'ghost_qs_preset_id';
  static const _prefAirMouseSens = 'ghost_air_mouse_sens';
  static const _prefDeckProfiles = 'ghost_deck_profiles_v1';
  static const _prefActiveDeckProfileId = 'ghost_deck_active_profile_v1';
  static const _prefAppLocale = 'ghost_app_locale';
  static const _securePresetsKey = 'ghost_macro_presets_v1';
  static const _secureGithubTokenKey = 'ghost_github_pat';
  static const _secureBwVaultKey = 'ghost_bw_vault_key_v1';
  static const _secureBwAccessToken = 'ghost_bw_access_token_v1';
  static const _secureBwRefreshToken = 'ghost_bw_refresh_token_v1';
  static const _secureBwServerUrl = 'ghost_bw_server_url_v1';
  static const _secureBwSyncCache = 'ghost_bw_sync_cache_v1';
  static const _secureKpCompositeKey = 'ghost_kp_composite_key_v1';

  String _savedBwEmail = '';
  String get savedBitwardenEmail => _savedBwEmail;
  bool _hasBiometricVaultSession = false;
  bool get hasBiometricVaultSession =>
      _settings.bitwardenBiometricEnabled && _hasBiometricVaultSession;
  bool _vaultOfflineMode = false;
  bool get vaultOfflineMode => _vaultOfflineMode;

  String _keepassFileName = '';
  String get keepassFileName => _keepassFileName;
  String? _keepassFilePath;
  bool get hasKeepassFile =>
      _keepassFilePath != null && _keepassFilePath!.isNotEmpty;
  bool _hasBiometricKeepassSession = false;
  bool get hasBiometricKeepassSession =>
      _settings.keepassBiometricEnabled &&
      hasKeepassFile &&
      _hasBiometricKeepassSession;

  List<DeckProfile> _deckProfiles = DeckDefaults.defaultProfiles();
  List<DeckProfile> get deckProfiles => _deckProfiles;
  String _activeDeckProfileId = 'default_general';
  String get activeDeckProfileId => _activeDeckProfileId;
  DeckProfile get activeDeckProfile {
    return _deckProfiles.firstWhere(
      (p) => p.id == _activeDeckProfileId,
      orElse: () => _deckProfiles.first,
    );
  }

  bool _airMouseActive = false;

  final ProximityEngine _proximityEngine = ProximityEngine();
  Timer? _proximityTimer;
  bool _proximityCalibrationActive = false;
  DateTime? _lastProximityNotifUpdate;
  ProximityState? _lastNotifState;
  bool _proximityActionInFlight = false;

  ProximityState get proximityState => _proximityEngine.state;
  int? get proximityRawRssi => _proximityEngine.lastRawRssi;
  double? get proximitySmoothedRssi => _proximityEngine.smoothedRssi;
  String? get proximityLastEvent => _proximityEngine.lastEvent;

  String? get proximityTargetDeviceId {
    final preferred = _settings.proximityDeviceId;
    if (preferred != null && _pairedDevices.any((d) => d.id == preferred)) {
      return preferred;
    }
    return _pairedDevices.isNotEmpty ? _pairedDevices.first.id : null;
  }

  final GhostBleService ble;
  final BitwardenClient vault;
  final KeepassClient keepass = KeepassClient();
  final FirmwareUpdateService firmwareUpdates;
  final WifiBridgeClient wifiBridge = WifiBridgeClient();
  late final LinkController link;
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();

  late final StreamSubscription<void> _bleSub;

  Stream<FidoPromptEvent> get onFidoPrompt => ble.onFidoPrompt;

  final ValueNotifier<String?> incomingSharedText = ValueNotifier<String?>(null);

  void setIncomingSharedText(String text) {
    incomingSharedText.value = text;
  }

  void clearIncomingSharedText() {
    incomingSharedText.value = null;
  }

  FidoInfo? _fidoInfo;
  FidoInfo? get fidoInfo => _fidoInfo;

  final Map<String, OtaInfo> _otaInfoByDevice = {};
  OtaInfo? otaInfoFor(String deviceId) => _otaInfoByDevice[deviceId];

  OtaInfo? get primaryOtaInfo {
    for (final t in selectedTargets) {
      final info = _otaInfoByDevice[t.id];
      if (info != null) return info;
    }
    for (final d in _pairedDevices) {
      final info = _otaInfoByDevice[d.id];
      if (info != null) return info;
    }
    return _otaInfoByDevice.values.isNotEmpty
        ? _otaInfoByDevice.values.first
        : null;
  }

  GitHubFirmwareRelease? _latestRelease;
  GitHubFirmwareRelease? get latestRelease => _latestRelease;
  DateTime? _lastReleaseCheckAt;
  bool _checkingRelease = false;
  bool get checkingRelease => _checkingRelease;
  String? _releaseCheckError;
  String? get releaseCheckError => _releaseCheckError;
  bool _noReleasePublished = false;
  bool get noReleasePublished => _noReleasePublished;
  String? _githubToken;
  bool get hasGithubToken => _githubToken != null && _githubToken!.isNotEmpty;

  AppVersion _appVersion = const AppVersion(0, 5, 1);
  AppVersion get appVersion => _appVersion;
  GitHubAppRelease? _latestAppRelease;
  GitHubAppRelease? get latestAppRelease => _latestAppRelease;
  DateTime? _lastAppReleaseCheckAt;
  bool _checkingAppRelease = false;
  bool get checkingAppRelease => _checkingAppRelease;
  String? _appReleaseError;
  String? get appReleaseError => _appReleaseError;
  bool _noAppReleasePublished = false;
  bool get noAppReleasePublished => _noAppReleasePublished;

  static const int minCompatibleFwMajor = 0;
  static const int minCompatibleFwMinor = 4;
  static const int minCompatibleFwPatch = 0;

  final Map<String, ({int major, int minor})> _fwVersionByDevice = {};
  Timer? _updateCheckTimer;

  bool get hasAppUpdate =>
      _latestAppRelease != null && _latestAppRelease!.isNewerThan(_appVersion);

  bool get selectedTargetsSupportHiResScroll {
    final authed = selectedTargets
        .where((d) => ble.authenticatedIds.contains(d.id))
        .toList();
    if (authed.isEmpty) return false;
    return authed.every((d) {
      final ota = _otaInfoByDevice[d.id];
      final fw = _fwVersionByDevice[d.id];
      final major = ota?.fwMajor ?? fw?.major;
      final minor = ota?.fwMinor ?? fw?.minor;
      if (major == null || minor == null) return false;
      // Covers 0.4.0+, future 1.0.0+, and legacy 3.2 firmware.
      return major > 0 || minor >= 4;
    });
  }

  bool hasFirmwareUpdateFor(String deviceId) {
    final release = _latestRelease;
    final info = _otaInfoByDevice[deviceId];
    if (release == null || info == null) return false;
    if (release.assetForBoard(info.boardId) == null) return false;
    return release.isNewerThan(info.fwMajor, info.fwMinor, info.fwPatch);
  }

  bool get hasAnyFirmwareUpdate =>
      _otaInfoByDevice.keys.any(hasFirmwareUpdateFor);

  bool get hasAnyUpdate => hasAnyFirmwareUpdate || hasAppUpdate;

  bool get hasStableUpdate =>
      (hasAnyFirmwareUpdate && !(_latestRelease?.isPreRelease ?? false)) ||
      (hasAppUpdate && !(_latestAppRelease?.isPreRelease ?? false));

  ({DongleCompatibility status, String? message}) compatibilityFor(
    String deviceId,
  ) {
    final ota = _otaInfoByDevice[deviceId];
    final fw = _fwVersionByDevice[deviceId];
    final fwMajor = ota?.fwMajor ?? fw?.major;
    final fwMinor = ota?.fwMinor ?? fw?.minor;
    final fwPatch = ota?.fwPatch ?? 0;
    if (fwMajor != null && fwMinor != null) {
      final fwTooOld = fwMajor < minCompatibleFwMajor ||
          (fwMajor == minCompatibleFwMajor &&
              (fwMinor < minCompatibleFwMinor ||
                  (fwMinor == minCompatibleFwMinor &&
                      fwPatch < minCompatibleFwPatch)));
      if (fwTooOld) {
        return (
          status: DongleCompatibility.firmwareTooOld,
          message:
              'Dongle firmware v$fwMajor.$fwMinor.$fwPatch is too old (app requires >= v$minCompatibleFwMajor.$minCompatibleFwMinor.$minCompatibleFwPatch). Update firmware via OTA.',
        );
      }
      if (ota != null &&
          (ota.minAppMajor > 0 ||
              ota.minAppMinor > 0 ||
              ota.minAppPatch > 0)) {
        final appTooOld = _appVersion.major < ota.minAppMajor ||
            (_appVersion.major == ota.minAppMajor &&
                (_appVersion.minor < ota.minAppMinor ||
                    (_appVersion.minor == ota.minAppMinor &&
                        _appVersion.patch < ota.minAppPatch)));
        if (appTooOld) {
          return (
            status: DongleCompatibility.appTooOld,
            message:
                'Dongle firmware v$fwMajor.$fwMinor.$fwPatch requires GHOST App >= v${ota.minAppMajor}.${ota.minAppMinor}.${ota.minAppPatch} (installed v$_appVersion). Update the app.',
          );
        }
      }
    }
    return (status: DongleCompatibility.compatible, message: null);
  }

  bool get hasAnyIncompatibleDongle => connectedDevices
      .any((d) => compatibilityFor(d.id).status != DongleCompatibility.compatible);

  ({DongleCompatibility status, String message})? get primaryIncompatibility {
    for (final d in connectedDevices) {
      final c = compatibilityFor(d.id);
      if (c.status != DongleCompatibility.compatible && c.message != null) {
        return (status: c.status, message: c.message!);
      }
    }
    return null;
  }

  void _assertTargetsCompatible(Iterable<PairedGhostDevice> targets) {
    for (final d in targets) {
      final c = compatibilityFor(d.id);
      if (c.status != DongleCompatibility.compatible) {
        throw StateError(
          c.message ?? 'Dongle and app versions are incompatible',
        );
      }
    }
  }

  void startPeriodicUpdateChecks({bool checkImmediatelyIfStale = false}) {
    _updateCheckTimer?.cancel();
    _updateCheckTimer = Timer.periodic(const Duration(minutes: 30), (_) {
      if (!_settings.autoCheckUpdates) return;
      unawaited(checkLatestFirmwareRelease(silent: true));
      unawaited(checkLatestAppRelease(silent: true));
    });
    if (checkImmediatelyIfStale && _settings.autoCheckUpdates) {
      unawaited(checkLatestFirmwareRelease(silent: true));
      unawaited(checkLatestAppRelease(silent: true));
    }
  }

  void stopPeriodicUpdateChecks() {
    _updateCheckTimer?.cancel();
    _updateCheckTimer = null;
  }

  GitHubFirmwareRelease? availableUpdateFor(String deviceId) =>
      hasFirmwareUpdateFor(deviceId) ? _latestRelease : null;

  DriveState? _driveState;
  DriveState? get driveState => _driveState;

  int get directDriveSizeMb => _settings.directWifiCapacityMb;

  bool _driveBusy = false;
  bool get driveBusy => _driveBusy;
  int _driveSwitchToken = 0;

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

  List<PairedGhostDevice> get connectedDevices => _pairedDevices
      .where((d) => ble.stateFor(d.id).authenticated)
      .toList();

  Set<String> _selectedTargetIds = {};
  Set<String> get selectedTargetIds => _selectedTargetIds;

  bool get isAllTargetsSelected {
    final pool = connectedDevices;
    if (pool.isNotEmpty) {
      return pool.every((d) => _selectedTargetIds.contains(d.id));
    }
    return false;
  }

  List<PairedGhostDevice> get selectedTargets => _pairedDevices
      .where((d) => _selectedTargetIds.contains(d.id))
      .toList();

  List<PairedGhostDevice> get activeTargets {
    final connected = connectedDevices;
    if (connected.isEmpty) return const [];
    final picked =
        connected.where((d) => _selectedTargetIds.contains(d.id)).toList();
    return picked.isNotEmpty ? picked : connected;
  }

  bool _autoConnectRunning = false;
  bool _autoConnectSuspended = false;
  bool _autoScanInFlight = false;
  bool get isAutoScanning => _autoScanInFlight;
  final Set<String> _manuallyDisconnectedIds = {};
  StreamSubscription<BluetoothAdapterState>? _adapterStateSub;

  bool _busyTyping = false;
  bool get busyTyping => _busyTyping;
  Timer? _typingTimer;
  int _abortGeneration = 0;

  String? _lastStatusMessage;
  String? get lastStatusMessage => _lastStatusMessage;

  DongleLedConfig _lastLedConfig = DongleLedConfig.defaults();
  DongleLedConfig get lastLedConfig => _lastLedConfig;

  bool _jigglerEnabled = false;
  bool get jigglerEnabled => _jigglerEnabled;

  bool _usbMouseEnabled = false;
  bool get usbMouseEnabled => _usbMouseEnabled;
  bool _touchpadTabActive = false;
  Timer? _mouseSyncTimer;

  List<MacroPreset> _presets = const [];
  List<MacroPreset> get presets => _presets;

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

    final experimentalOn = prefs.getBool(_prefExperimental) ?? false;
    _settings = AppSettings(
      bitwardenEnabled: prefs.getBool(_prefBwEnabled) ?? false,
      bitwardenServerUrl:
          prefs.getString(_prefBwUrl) ?? 'https://vault.bitwarden.com',
      allowSelfSignedCerts: prefs.getBool(_prefBwSelfSigned) ?? false,
      bitwardenBiometricEnabled: prefs.getBool(_prefBwBiometric) ?? false,
      keepassEnabled: prefs.getBool(_prefKpEnabled) ?? false,
      keepassBiometricEnabled: prefs.getBool(_prefKpBiometric) ?? false,
      activeVaultSource: AppSettings.normalizeVaultSource(
        prefs.getString(_prefVaultSource),
      ),
      defaultLayoutId: defaultId,
      enabledLayoutIds: enabled,
      pressEnterAfterTyping: prefs.getBool(_prefPressEnter) ?? true,
      keystrokeDelayMs: (prefs.getInt(_prefDelay) ?? 12).clamp(2, 50),
      touchpadSensitivity: (prefs.getDouble(_prefTouchSens) ?? 1.6).clamp(0.5, 4.0),
      scrollSensitivity: (prefs.getDouble(_prefScrollSens) ?? 1.0).clamp(0.3, 3.0),
      naturalScroll: prefs.getBool(_prefNaturalScroll) ?? true,
      kineticScroll: prefs.getBool(_prefKineticScroll) ?? true,
      mouseSmoothing: prefs.getBool(_prefMouseSmoothing) ?? true,
      highRateBleMouse: prefs.getBool(_prefHighRateBleMouse) ?? true,
      touchpadReportIntervalMs: AppSettings.normalizeTouchpadReportIntervalMs(
        prefs.getInt(_prefTouchpadReportIntervalMs) ?? 8,
      ),
      jigglerIntervalSecs: (prefs.getInt(_prefJigglerInterval) ?? 30).clamp(5, 120),
      pointerMode: AppSettings.normalizePointerMode(
        prefs.getString(_prefPointerMode),
      ),
      directWifiCapacityMb: AppSettings.normalizeDriveCapacity(
        prefs.getInt(_prefDirectDriveMb) ?? 64,
      ),
      appLockEnabled: prefs.getBool(_prefAppLock) ?? false,
      autoCheckUpdates: prefs.getBool(_prefAutoCheckUpdates) ?? true,
      includePreReleases: prefs.getBool(_prefIncludePreReleases) ?? false,
      githubRepo: FirmwareUpdateService.normalizeRepo(
        prefs.getString(_prefGithubRepo) ?? FirmwareUpdateService.defaultRepo,
      ),
      githubRepoPrivate: prefs.getBool(_prefGithubRepoPrivate) ?? false,
      experimentalFeaturesEnabled: experimentalOn,
      proximityEnabled:
          experimentalOn && (prefs.getBool(_prefProxEnabled) ?? false),
      proximityDeviceId: prefs.getString(_prefProxDeviceId),
      proximityLockRssi: (prefs.getInt(_prefProxLockRssi) ?? -80).clamp(-95, -55),
      proximityUnlockRssi:
          (prefs.getInt(_prefProxUnlockRssi) ?? -62).clamp(-85, -35),
      proximityLockDelaySecs:
          (prefs.getInt(_prefProxLockDelay) ?? 5).clamp(2, 20),
      proximityUnlockDelaySecs:
          (prefs.getInt(_prefProxUnlockDelay) ?? 2).clamp(1, 10),
      proximityLockAction: AppSettings.normalizeProximityLockAction(
        prefs.getString(_prefProxLockAction),
      ),
      proximityAutoUnlock: prefs.getBool(_prefProxAutoUnlock) ?? false,
      proximityUnlockPresetId: prefs.getString(_prefProxUnlockPresetId),
      proximityUnlockConfirm: prefs.getBool(_prefProxUnlockConfirm) ?? true,
      proximityUnlockExpiryMins:
          (prefs.getInt(_prefProxUnlockExpiryMins) ?? 30).clamp(0, 240),
      proximityWakeBeforeUnlock:
          prefs.getBool(_prefProxWakeBeforeUnlock) ?? true,
      quickTilePresetId: prefs.getString(_prefQuickTilePresetId),
      airMouseSensitivity:
          (prefs.getDouble(_prefAirMouseSens) ?? 1.5).clamp(0.5, 4.0),
      appLocaleCode: AppSettings.normalizeLocaleCode(
        prefs.getString(_prefAppLocale),
      ),
    );
    _loadDeckProfiles(prefs);
    ProximityBridge.instance.onStopRequested = () {
      unawaited(updateSettings(_settings.copyWith(proximityEnabled: false)));
    };
    ProximityBridge.instance.onConfirmUnlockRequested = () {
      unawaited(_handleProximityConfirmUnlock());
    };
    ProximityBridge.instance.onDismissUnlockRequested = () {
      _proximityEngine.onUserDismissedUnlock();
      unawaited(ProximityBridge.instance.cancelUnlockPrompt());
      _syncProximityNotification(force: true);
      notifyListeners();
    };
    await loadPresets();
    await refreshPairedDevices();
    final nativeVer = await NativeBridge.getAppVersion();
    if (nativeVer != null) {
      final parsed = AppVersion.tryParse(nativeVer.versionName);
      if (parsed != null) {
        _appVersion = parsed;
      }
    }
    unawaited(_cleanupOldUpdateFiles());
    link.setAppVersion(_appVersion.toString());
    await link.init();
    _savedBwEmail = (prefs.getString(_prefBwEmail) ?? '').trim();
    try {
      final storedKey = await _secureStorage.read(key: _secureBwVaultKey);
      final storedUrl = await _secureStorage.read(key: _secureBwServerUrl);
      final currentUrl =
          BitwardenClient.normalizeServerUrl(_settings.bitwardenServerUrl);
      _hasBiometricVaultSession = storedKey != null &&
          storedKey.isNotEmpty &&
          storedUrl != null &&
          BitwardenClient.normalizeServerUrl(storedUrl) == currentUrl;
    } catch (_) {
      _hasBiometricVaultSession = false;
    }
    final kpPath = prefs.getString(_prefKpFilePath);
    if (kpPath != null && kpPath.isNotEmpty && File(kpPath).existsSync()) {
      _keepassFilePath = kpPath;
      _keepassFileName = prefs.getString(_prefKpFileName) ?? 'database.kdbx';
      try {
        final storedKpKey = await _secureStorage.read(key: _secureKpCompositeKey);
        _hasBiometricKeepassSession =
            storedKpKey != null && storedKpKey.isNotEmpty;
      } catch (_) {
        _hasBiometricKeepassSession = false;
      }
    } else {
      _keepassFilePath = null;
      _keepassFileName = '';
      _hasBiometricKeepassSession = false;
      if (kpPath != null) {
        await prefs.remove(_prefKpFilePath);
        await prefs.remove(_prefKpFileName);
      }
    }
    try {
      final token = await _secureStorage.read(key: _secureGithubTokenKey);
      _githubToken = (token != null && token.trim().isNotEmpty)
          ? token.trim()
          : null;
    } catch (_) {
      _githubToken = null;
    }

    if (_settings.autoCheckUpdates) {
      unawaited(checkLatestFirmwareRelease(silent: true));
      unawaited(checkLatestAppRelease(silent: true));
    }

    if (_settings.proximityEnabled) {
      _proximityEngine.setEnabled(true);
      _syncProximityRuntime();
    }

    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      await _adapterStateSub?.cancel();
      _adapterStateSub = ble.adapterState.listen((state) {
        if (state == BluetoothAdapterState.on &&
            _autoConnectRunning &&
            !_autoConnectSuspended) {
          unawaited(_armPassiveAutoConnectAndWarmup());
        }
      });
    }
  }

  Future<void> updateSettings(AppSettings next) async {
    final disabledVault = _settings.bitwardenEnabled && !next.bitwardenEnabled;
    final disabledBiometric =
        _settings.bitwardenBiometricEnabled && !next.bitwardenBiometricEnabled;
    final enabledBiometric =
        !_settings.bitwardenBiometricEnabled && next.bitwardenBiometricEnabled;
    final bwUrlChanged =
        BitwardenClient.normalizeServerUrl(_settings.bitwardenServerUrl) !=
            BitwardenClient.normalizeServerUrl(next.bitwardenServerUrl);
    final disabledKeepass = _settings.keepassEnabled && !next.keepassEnabled;
    final disabledKpBiometric =
        _settings.keepassBiometricEnabled && !next.keepassBiometricEnabled;
    final enabledKpBiometric =
        !_settings.keepassBiometricEnabled && next.keepassBiometricEnabled;
    final preReleaseChanged =
        _settings.includePreReleases != next.includePreReleases;
    final mousePerfChanged =
        _settings.mouseSmoothing != next.mouseSmoothing ||
            _settings.highRateBleMouse != next.highRateBleMouse;
    final proximityChanged =
        _settings.proximityEnabled != next.proximityEnabled ||
            _settings.proximityDeviceId != next.proximityDeviceId;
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
    if (disabledVault || disabledBiometric || bwUrlChanged) {
      unawaited(clearBiometricVaultSession());
    } else if (enabledBiometric && vault.isUnlocked) {
      unawaited(_saveBiometricVaultSession());
    }
    if (disabledVault || bwUrlChanged) {
      vault.lock();
      _vaultOfflineMode = false;
    }
    if (disabledKeepass || disabledKpBiometric) {
      unawaited(clearBiometricKeepassSession());
    } else if (enabledKpBiometric && keepass.isUnlocked) {
      unawaited(_saveBiometricKeepassSession());
    }
    if (disabledKeepass) {
      keepass.lock();
    }
    notifyListeners();

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefBwEnabled, _settings.bitwardenEnabled);
    await prefs.setString(_prefBwUrl, _settings.bitwardenServerUrl);
    await prefs.setBool(_prefBwSelfSigned, _settings.allowSelfSignedCerts);
    await prefs.setBool(_prefBwBiometric, _settings.bitwardenBiometricEnabled);
    await prefs.setBool(_prefKpEnabled, _settings.keepassEnabled);
    await prefs.setBool(_prefKpBiometric, _settings.keepassBiometricEnabled);
    await prefs.setString(_prefVaultSource, _settings.activeVaultSource);
    await prefs.setString(_prefLayoutId, _settings.defaultLayoutId);
    await prefs.setStringList(_prefEnabledLayouts, _settings.enabledLayoutIds);
    await prefs.setBool(_prefPressEnter, _settings.pressEnterAfterTyping);
    await prefs.setInt(_prefDelay, _settings.keystrokeDelayMs);
    await prefs.setDouble(_prefTouchSens, _settings.touchpadSensitivity);
    await prefs.setDouble(_prefScrollSens, _settings.scrollSensitivity);
    await prefs.setBool(_prefNaturalScroll, _settings.naturalScroll);
    await prefs.setBool(_prefKineticScroll, _settings.kineticScroll);
    await prefs.setBool(_prefMouseSmoothing, _settings.mouseSmoothing);
    await prefs.setBool(_prefHighRateBleMouse, _settings.highRateBleMouse);
    await prefs.setInt(
      _prefTouchpadReportIntervalMs,
      _settings.touchpadReportIntervalMs,
    );
    await prefs.setInt(_prefJigglerInterval, _settings.jigglerIntervalSecs);
    await prefs.setString(_prefPointerMode, _settings.pointerMode);
    await prefs.setInt(_prefDirectDriveMb, _settings.directWifiCapacityMb);
    await prefs.setBool(_prefAppLock, _settings.appLockEnabled);
    await prefs.setBool(_prefAutoCheckUpdates, _settings.autoCheckUpdates);
    await prefs.setBool(_prefIncludePreReleases, _settings.includePreReleases);
    await prefs.setString(_prefGithubRepo, _settings.githubRepo);
    await prefs.setBool(_prefGithubRepoPrivate, _settings.githubRepoPrivate);
    await prefs.setBool(_prefExperimental, _settings.experimentalFeaturesEnabled);
    await prefs.setBool(_prefProxEnabled, _settings.proximityEnabled);
    if (_settings.proximityDeviceId != null) {
      await prefs.setString(_prefProxDeviceId, _settings.proximityDeviceId!);
    } else {
      await prefs.remove(_prefProxDeviceId);
    }
    await prefs.setInt(_prefProxLockRssi, _settings.proximityLockRssi);
    await prefs.setInt(_prefProxUnlockRssi, _settings.proximityUnlockRssi);
    await prefs.setInt(_prefProxLockDelay, _settings.proximityLockDelaySecs);
    await prefs.setInt(_prefProxUnlockDelay, _settings.proximityUnlockDelaySecs);
    await prefs.setString(_prefProxLockAction, _settings.proximityLockAction);
    await prefs.setBool(_prefProxAutoUnlock, _settings.proximityAutoUnlock);
    if (_settings.proximityUnlockPresetId != null) {
      await prefs.setString(
        _prefProxUnlockPresetId,
        _settings.proximityUnlockPresetId!,
      );
    } else {
      await prefs.remove(_prefProxUnlockPresetId);
    }
    await prefs.setBool(_prefProxUnlockConfirm, _settings.proximityUnlockConfirm);
    await prefs.setInt(
      _prefProxUnlockExpiryMins,
      _settings.proximityUnlockExpiryMins,
    );
    await prefs.setBool(
      _prefProxWakeBeforeUnlock,
      _settings.proximityWakeBeforeUnlock,
    );
    if (_settings.quickTilePresetId != null &&
        _settings.quickTilePresetId!.isNotEmpty) {
      await prefs.setString(
        _prefQuickTilePresetId,
        _settings.quickTilePresetId!,
      );
    } else {
      await prefs.remove(_prefQuickTilePresetId);
    }
    await prefs.setDouble(_prefAirMouseSens, _settings.airMouseSensitivity);
    await prefs.setString(_prefAppLocale, _settings.appLocaleCode);
    unawaited(_syncQuickTilePreset());

    if (proximityChanged) {
      if (_settings.proximityEnabled) {
        unawaited(ProximityBridge.instance.requestNotificationPermission());
        if (!_autoConnectRunning) {
          startAutoConnectMonitor();
        }
      }
      _proximityEngine.setEnabled(_settings.proximityEnabled);
      _syncProximityRuntime();
    } else if (_settings.proximityEnabled) {
      _syncProximityNotification(force: false);
    }

    if (mousePerfChanged) {
      unawaited(_syncMousePerformance());
    }

    if (preReleaseChanged) {
      _lastReleaseCheckAt = null;
      _latestRelease = null;
      _noReleasePublished = false;
      _releaseCheckError = null;
      _lastAppReleaseCheckAt = null;
      _latestAppRelease = null;
      _noAppReleasePublished = false;
      _appReleaseError = null;
      notifyListeners();
      unawaited(checkLatestFirmwareRelease(force: true, silent: true));
      unawaited(checkLatestAppRelease(force: true, silent: true));
    }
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
    final pool = connectedDevices;
    final poolIds = pool.map((d) => d.id).toSet();
    final activeSelected = _selectedTargetIds.intersection(poolIds);
    if (activeSelected.contains(id)) {
      if (activeSelected.length > 1) {
        _selectedTargetIds = {..._selectedTargetIds}..remove(id);
      }
    } else {
      _selectedTargetIds = {..._selectedTargetIds, id};
    }
    notifyListeners();
  }

  void selectAllTargets() {
    final pool = connectedDevices.isNotEmpty ? connectedDevices : _pairedDevices;
    if (pool.isEmpty) return;
    if (isAllTargetsSelected) {
      _selectedTargetIds = {pool.first.id};
    } else {
      _selectedTargetIds = pool.map((d) => d.id).toSet();
    }
    notifyListeners();
  }

  void selectOnlyTarget(String id) {
    _selectedTargetIds = {id};
    notifyListeners();
  }

  void startAutoConnectMonitor() {
    _autoConnectRunning = true;
    unawaited(_armPassiveAutoConnectAndWarmup());
  }

  void stopAutoConnectMonitor() {
    _autoConnectRunning = false;
    unawaited(ble.disableAllPassiveAutoConnect(disconnectUnauthenticated: true));
  }

  void setAutoConnectSuspended(bool suspended) {
    _autoConnectSuspended = suspended;
    if (!suspended && _autoConnectRunning) {
      unawaited(_armPassiveAutoConnectAndWarmup());
    }
  }

  Future<void> triggerReconnectScan() async {
    _manuallyDisconnectedIds.clear();
    _autoConnectRunning = true;
    await _armPassiveAutoConnectAndWarmup();
  }

  Future<void> _armPassiveAutoConnectAndWarmup() async {
    if (!_autoConnectRunning || _pairedDevices.isEmpty) return;

    final btOn = await ble.waitForBluetoothOn();
    if (!btOn || !_autoConnectRunning) return;

    final unconnected = <String>{};
    for (final dev in _pairedDevices) {
      if (_manuallyDisconnectedIds.contains(dev.id)) continue;
      final st = ble.stateFor(dev.id);
      if (!st.authenticated && !st.connecting) {
        unconnected.add(dev.id);
      }
    }

    if (unconnected.isNotEmpty &&
        !_autoConnectSuspended &&
        !_autoScanInFlight &&
        !_busyTyping) {
      _autoScanInFlight = true;
      notifyListeners();
      try {
        await ble.findAndNotifyKnownDevices(
          targetIds: unconnected,
          onFound: (id) => unawaited(_connectDiscoveredWarmup(id)),
        );
      } finally {
        _autoScanInFlight = false;
        notifyListeners();
      }
    }

    if (!_autoConnectRunning) return;
    for (final dev in _pairedDevices) {
      if (_manuallyDisconnectedIds.contains(dev.id)) continue;
      await ble.enablePassiveAutoConnect(dev.id);
    }
  }

  Future<void> _connectDiscoveredWarmup(String id) async {
    if (_manuallyDisconnectedIds.contains(id) || _autoConnectSuspended) return;
    final st = ble.stateFor(id);
    if (st.authenticated || st.connecting) return;
    try {
      await connectDevice(id);
    } catch (_) {}
  }

  void _onDeviceAuthenticated(String id, GhostAck ack) {
    _manuallyDisconnectedIds.remove(id);
    _fwVersionByDevice[id] = (major: ack.fwMajor, minor: ack.fwMinor);
    final connectedIds = connectedDevices.map((d) => d.id).toSet();
    if (_selectedTargetIds.intersection(connectedIds).isEmpty) {
      _selectedTargetIds = {id};
    } else if (!_selectedTargetIds.contains(id)) {
      _selectedTargetIds = {..._selectedTargetIds, id};
    }
    _lastStatusMessage =
        'Connected (FW v${ack.fwMajor}.${ack.fwMinor}, USB ${ack.usbReady ? "Ready" : "Not connected"})';
    notifyListeners();
    unawaited(_refreshDeviceOtaState(id));
  }

  Future<void> connectDevice(String id) async {
    _manuallyDisconnectedIds.remove(id);
    final ack = await ble.connectAndAuthenticate(id);
    _onDeviceAuthenticated(id, ack);
    if (_autoConnectRunning) {
      unawaited(ble.enablePassiveAutoConnect(id));
    }
  }

  Future<void> disconnectDevice(String id) async {
    _manuallyDisconnectedIds.add(id);
    _fwVersionByDevice.remove(id);
    _otaInfoByDevice.remove(id);
    await ble.disconnectDevice(id);
    notifyListeners();
  }

  Future<void> pairDevice({
    required String deviceId,
    required String deviceName,
    required void Function(String sasCode) onSasReady,
  }) async {
    _manuallyDisconnectedIds.remove(deviceId);
    await ble.pairAndSave(
      deviceId: deviceId,
      deviceName: deviceName,
      onSasReady: onSasReady,
    );
    await refreshPairedDevices();
    _selectedTargetIds = {..._selectedTargetIds, deviceId};
    _lastStatusMessage = 'Paired & connected to $deviceName';
    notifyListeners();
    if (_autoConnectRunning) {
      unawaited(ble.enablePassiveAutoConnect(deviceId));
    }
    unawaited(_refreshDeviceOtaState(deviceId));
  }

  Future<void> renameDevice(String id, String? alias) async {
    await ble.renamePairedDevice(id, alias);
    await refreshPairedDevices();
  }

  Future<void> forgetDevice(String id) async {
    _fwVersionByDevice.remove(id);
    _otaInfoByDevice.remove(id);
    await ble.forgetPairedDevice(id);
    await refreshPairedDevices();
    _lastStatusMessage = 'Device removed';
    notifyListeners();
  }

  Future<List<DongleSendResult>> sendKeystrokesToSelected(
    List<HidKeystroke> keystrokes,
  ) async {
    final targets = activeTargets.isNotEmpty ? activeTargets : selectedTargets;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle selected');
    }
    _assertTargetsCompatible(targets);

    _typingTimer?.cancel();
    _typingTimer = null;
    final gen = _abortGeneration;

    final delayMs = _settings.keystrokeDelayMs.clamp(2, 100);
    var estimatedMs = 350;
    for (final ks in keystrokes) {
      if (ks.modifier == 0xFF) {
        estimatedMs += ks.keycode * 10;
      } else {
        estimatedMs += delayMs * 2;
      }
    }

    _busyTyping = true;
    notifyListeners();
    var keepBusyForTimer = false;
    try {
      final results = await ble.sendKeystrokesToTargets(
        targets: targets,
        keystrokes: keystrokes,
        delayMs: delayMs,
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
            GhostAckStatus.incompatibleVersion =>
              '${r.deviceName}: app/firmware version mismatch',
          };
        }
      } else {
        _lastStatusMessage = 'Sent to $okCount / ${results.length} dongles';
      }

      if (gen == _abortGeneration && okCount > 0 && estimatedMs > 400) {
        keepBusyForTimer = true;
        _typingTimer = Timer(Duration(milliseconds: estimatedMs), () {
          _typingTimer = null;
          if (_busyTyping) {
            _busyTyping = false;
            notifyListeners();
          }
        });
      }
      return results;
    } finally {
      if (!keepBusyForTimer) {
        _busyTyping = false;
      }
      notifyListeners();
    }
  }

  Future<void> abortTyping() async {
    _abortGeneration++;
    _typingTimer?.cancel();
    _typingTimer = null;
    _busyTyping = false;
    _lastStatusMessage = 'Aborting...';
    notifyListeners();
    try {
      await ble.abortTargets(_selectedTargetIds);
      _lastStatusMessage = 'Abort sent';
    } finally {
      _busyTyping = false;
      notifyListeners();
    }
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

  Future<void> sendMouseReport({
    int buttons = 0,
    int dx = 0,
    int dy = 0,
    int wheel = 0,
    int pan = 0,
  }) async {
    _assertTargetsCompatible(selectedTargets);
    await ble.sendMouseReportToTargets(
      targetIds: _selectedTargetIds,
      buttons: buttons,
      dx: dx,
      dy: dy,
      wheel: wheel,
      pan: pan,
    );
  }

  Future<List<DongleSendResult>> sendConsumerKey(int usageId) async {
    final targets = selectedTargets;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle selected');
    }
    _assertTargetsCompatible(targets);
    return ble.sendConsumerKeyToTargets(targets: targets, usageId: usageId);
  }

  Future<List<DongleSendResult>> sendRawKeystroke(int modifier, int keycode) {
    final targets = selectedTargets;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle selected');
    }
    _assertTargetsCompatible(targets);
    return ble.sendKeystrokesToTargets(
      targets: targets,
      keystrokes: [HidKeystroke(modifier, keycode)],
      delayMs: _settings.keystrokeDelayMs,
    );
  }

  /// Sends live keystrokes sequentially without toggling [_busyTyping] so
  /// real-time typing feels responsive.
  Future<List<DongleSendResult>> sendLiveKeystrokes(
    List<HidKeystroke> keystrokes,
  ) {
    final targets = selectedTargets;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle selected');
    }
    _assertTargetsCompatible(targets);
    return ble.sendKeystrokesToTargets(
      targets: targets,
      keystrokes: keystrokes,
      delayMs: _settings.keystrokeDelayMs.clamp(2, 16),
    );
  }

  void setProximityCalibrationActive(bool active) {
    _proximityCalibrationActive = active;
    _syncProximityRuntime();
  }

  void disarmProximity() {
    _proximityEngine.disarm();
    unawaited(ProximityBridge.instance.cancelUnlockPrompt());
    _syncProximityNotification(force: true);
    notifyListeners();
  }

  Future<void> triggerManualProximityLock() async {
    final targetId = proximityTargetDeviceId;
    if (targetId == null) {
      throw StateError('No GHOST Dongle paired');
    }
    await _executeProximityLock(targetId);
  }

  void _syncProximityRuntime() {
    final shouldPoll =
        _settings.proximityEnabled || _proximityCalibrationActive;
    if (shouldPoll) {
      _proximityTimer ??= Timer.periodic(
        const Duration(milliseconds: 1200),
        (_) => unawaited(_pollProximityTick()),
      );
      unawaited(_pollProximityTick());
    } else {
      _proximityTimer?.cancel();
      _proximityTimer = null;
    }

    if (_settings.proximityEnabled) {
      _syncProximityNotification(force: true);
    } else {
      _lastProximityNotifUpdate = null;
      _lastNotifState = null;
      unawaited(ProximityBridge.instance.stop());
    }
    notifyListeners();
  }

  String _proximityStatusLabel(ProximityState st) => switch (st) {
        ProximityState.disabled => 'Off',
        ProximityState.waitingForDongle => 'Waiting for dongle',
        ProximityState.monitoring => 'Monitoring',
        ProximityState.armed => 'Armed (Locked)',
        ProximityState.pendingConfirm => 'Confirm Unlock',
      };

  void _syncProximityNotification({required bool force}) {
    if (!_settings.proximityEnabled) return;
    final now = DateTime.now();
    final stateChanged = _lastNotifState != _proximityEngine.state;
    final stale = _lastProximityNotifUpdate == null ||
        now.difference(_lastProximityNotifUpdate!) >= const Duration(seconds: 5);
    if (!force && !stateChanged && !stale) return;
    _lastProximityNotifUpdate = now;
    _lastNotifState = _proximityEngine.state;
    final rssi = _proximityEngine.smoothedRssi;
    final rssiText = rssi != null ? '${rssi.round()} dBm' : 'no signal';
    final status = _proximityStatusLabel(_proximityEngine.state);
    unawaited(
      ProximityBridge.instance.startOrUpdate(
        title: 'GHOST Proximity · $status',
        body: 'Signal: $rssiText (Lock ≤ ${_settings.proximityLockRssi} dBm)',
      ),
    );
  }

  Future<void> _pollProximityTick() async {
    if (_proximityActionInFlight) return;
    final targetId = proximityTargetDeviceId;
    if (targetId == null) {
      if (_settings.proximityEnabled) {
        _proximityEngine.onDisconnected();
        _syncProximityNotification(force: false);
        notifyListeners();
      }
      return;
    }

    final rssi = await ble.readRssi(targetId);
    if (rssi == null) {
      if (_settings.proximityEnabled) {
        _proximityEngine.onDisconnected();
        _syncProximityNotification(force: false);
      } else {
        _proximityEngine.lastRawRssi = null;
        _proximityEngine.smoothedRssi = null;
      }
      notifyListeners();
      return;
    }

    if (!_settings.proximityEnabled) {
      _proximityEngine.ingestCalibrationSample(rssi);
      notifyListeners();
      return;
    }

    final hasUnlockPreset = _settings.proximityUnlockPresetId != null &&
        _presets.any((p) => p.id == _settings.proximityUnlockPresetId);

    final action = _proximityEngine.ingestSample(
      rssi: rssi,
      now: DateTime.now(),
      config: ProximityConfig(
        enabled: true,
        lockRssi: _settings.proximityLockRssi,
        unlockRssi: _settings.proximityUnlockRssi,
        lockDelaySecs: _settings.proximityLockDelaySecs,
        unlockDelaySecs: _settings.proximityUnlockDelaySecs,
        autoUnlockEnabled: _settings.proximityAutoUnlock,
        hasUnlockPreset: hasUnlockPreset,
        confirmUnlock: _settings.proximityUnlockConfirm,
        unlockExpiryMins: _settings.proximityUnlockExpiryMins,
      ),
    );

    _syncProximityNotification(force: action != ProximityAction.none);
    notifyListeners();

    if (action == ProximityAction.lock) {
      _proximityActionInFlight = true;
      try {
        await _executeProximityLock(targetId);
      } catch (e) {
        _proximityEngine.lastEvent = 'Lock failed: $e';
        notifyListeners();
      } finally {
        _proximityActionInFlight = false;
      }
    } else if (action == ProximityAction.promptUnlock) {
      final presetName = _presets
          .where((p) => p.id == _settings.proximityUnlockPresetId)
          .map((p) => p.name)
          .firstOrNull;
      unawaited(
        ProximityBridge.instance.showUnlockPrompt(
          title: 'Unlock PC?',
          body: presetName != null
              ? 'Back in range — tap Unlock to run "$presetName".'
              : 'Back in range of your GHOST Dongle.',
        ),
      );
    } else if (action == ProximityAction.unlock) {
      _proximityActionInFlight = true;
      try {
        await _executeProximityUnlock(targetId);
      } catch (e) {
        _proximityEngine.lastEvent = 'Unlock failed: $e';
        notifyListeners();
      } finally {
        _proximityActionInFlight = false;
      }
    }
  }

  Future<void> _handleProximityConfirmUnlock() async {
    final targetId = proximityTargetDeviceId;
    if (targetId == null) return;
    final action = _proximityEngine.onUserConfirmedUnlock();
    if (action != ProximityAction.unlock) return;
    _syncProximityNotification(force: true);
    notifyListeners();
    try {
      await _executeProximityUnlock(targetId);
    } catch (e) {
      _proximityEngine.lastEvent = 'Unlock failed: $e';
      notifyListeners();
    }
  }

  PairedGhostDevice? _findPairedDevice(String deviceId) {
    final matches = _pairedDevices.where((d) => d.id == deviceId);
    return matches.isNotEmpty ? matches.first : null;
  }

  Future<void> _executeProximityLock(String deviceId) async {
    final target = _findPairedDevice(deviceId);
    if (target == null) return;
    final action = _settings.proximityLockAction;
    List<HidKeystroke> keystrokes;
    if (action == 'mac_lock') {
      // Ctrl+Cmd+Q on macOS
      keystrokes = const [HidKeystroke(0x09, 0x14)];
    } else if (action.startsWith('preset:')) {
      final presetId = action.substring(7);
      final match = _presets.where((p) => p.id == presetId);
      if (match.isEmpty) {
        throw StateError('Lock preset not found');
      }
      final preset = match.first;
      final layout = preset.layoutId != null
          ? layoutById(preset.layoutId!)
          : defaultLayout;
      keystrokes = preset.encode(layout).keystrokes;
    } else {
      // Windows Win+L and Linux Super+L share HID GUI + L
      keystrokes = const [HidKeystroke(0x08, 0x0F)];
    }
    if (keystrokes.isEmpty) return;
    await ble.sendKeystrokesToTargets(
      targets: [target],
      keystrokes: keystrokes,
      delayMs: _settings.keystrokeDelayMs,
    );
  }

  Future<void> _executeProximityUnlock(String deviceId) async {
    final target = _findPairedDevice(deviceId);
    final presetId = _settings.proximityUnlockPresetId;
    if (target == null || presetId == null) return;
    final match = _presets.where((p) => p.id == presetId);
    if (match.isEmpty) {
      throw StateError('Unlock preset not found');
    }
    final preset = match.first;
    final layout =
        preset.layoutId != null ? layoutById(preset.layoutId!) : defaultLayout;
    final encoded = preset.encode(layout);
    if (encoded.keystrokes.isEmpty) return;
    final keystrokes = <HidKeystroke>[
      if (_settings.proximityWakeBeforeUnlock) ...[
        const HidKeystroke(0x00, 0x2C), // Space to wake lock screen
        HidKeystroke.pauseMs(600),
      ],
      ...encoded.keystrokes,
    ];
    await ble.sendKeystrokesToTargets(
      targets: [target],
      keystrokes: keystrokes,
      delayMs: _settings.keystrokeDelayMs,
    );
  }

  Future<void> syncJigglerState() async {
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) return;
    final state = await ble.getJiggler(targets.first.id);
    _jigglerEnabled = state.enabled;
    notifyListeners();
  }

  Future<List<DongleSendResult>> setJigglerEnabled(bool enabled) async {
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle paired');
    }
    _assertTargetsCompatible(targets);
    final results = await ble.setJigglerToTargets(
      targets: targets,
      enabled: enabled,
      intervalSecs: _settings.jigglerIntervalSecs,
    );
    if (results.any((r) => r.ok)) {
      _jigglerEnabled = enabled;
      if (enabled) {
        _usbMouseEnabled = true;
      }
      notifyListeners();
    }
    return results;
  }

  Future<void> setUsbMouseEnabled(bool enabled) async {
    if (!ble.isAnyAuthenticated) {
      if (_usbMouseEnabled) {
        _usbMouseEnabled = false;
        notifyListeners();
      }
      return;
    }
    if (_usbMouseEnabled == enabled) return;
    _usbMouseEnabled = enabled;
    notifyListeners();
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    await ble.setMouseEnabledToTargets(targets: targets, enabled: enabled);
  }

  Future<void> _syncMousePerformance({bool? forceLowLatency}) async {
    if (!ble.isAnyAuthenticated) return;
    final wantHigh =
        (forceLowLatency ?? _touchpadTabActive) && _settings.highRateBleMouse;
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) return;

    await ble.setConnectionPriorityForTargets(
      targetIds: targets.map((t) => t.id),
      high: wantHigh,
    );

    final configTargets = targets.where((t) {
      final fw = _fwVersionByDevice[t.id];
      if (fw == null) return true;
      return fw.major > 2 || (fw.major == 2 && fw.minor >= 2);
    }).toList();
    if (configTargets.isNotEmpty) {
      await ble.setMouseConfigToTargets(
        targets: configTargets,
        smoothing: _settings.mouseSmoothing,
        lowLatency: wantHigh,
      );
    }
  }

  void onTouchpadForegroundChanged(bool foregroundActive) {
    if (!_touchpadTabActive && !_airMouseActive) return;
    unawaited(_syncMousePerformance(forceLowLatency: foregroundActive));
  }

  void setAirMouseActive(bool active) {
    if (_airMouseActive == active) return;
    _airMouseActive = active;
    final wantMouse = _touchpadTabActive || _airMouseActive;
    if (!wantMouse) {
      unawaited(_syncMousePerformance(forceLowLatency: false));
    } else if (ble.isAnyAuthenticated) {
      unawaited(_syncMousePerformance(forceLowLatency: true));
    }
    _mouseSyncTimer?.cancel();
    _mouseSyncTimer = Timer(const Duration(milliseconds: 120), () {
      _mouseSyncTimer = null;
      if (_touchpadTabActive || _airMouseActive) {
        if (ble.isAnyAuthenticated) {
          unawaited(setUsbMouseEnabled(true));
        }
      } else {
        if (!_jigglerEnabled && _usbMouseEnabled) {
          unawaited(setUsbMouseEnabled(false));
        }
      }
    });
  }

  void syncTouchpadTabActive(bool active) {
    _touchpadTabActive = active;
    final wantMouse = _touchpadTabActive || _airMouseActive;
    if (!wantMouse) {
      unawaited(_syncMousePerformance(forceLowLatency: false));
    } else if (ble.isAnyAuthenticated) {
      unawaited(_syncMousePerformance(forceLowLatency: true));
    }

    _mouseSyncTimer?.cancel();
    _mouseSyncTimer = Timer(const Duration(milliseconds: 250), () {
      _mouseSyncTimer = null;
      if (_touchpadTabActive || _airMouseActive) {
        if (ble.isAnyAuthenticated) {
          unawaited(setUsbMouseEnabled(true));
        }
      } else {
        if (!_jigglerEnabled && _usbMouseEnabled) {
          unawaited(setUsbMouseEnabled(false));
        }
      }
    });
  }

  Future<void> _syncQuickTilePreset() async {
    final targetId = _settings.quickTilePresetId;
    if (targetId == null || targetId.isEmpty) {
      await WidgetBridge.instance.syncQuickTilePreset(null);
      return;
    }
    final match = _presets.where((p) => p.id == targetId);
    if (match.isEmpty) {
      _settings = _settings.copyWith(clearQuickTilePresetId: true);
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefQuickTilePresetId);
      await WidgetBridge.instance.syncQuickTilePreset(null);
      return;
    }
    await WidgetBridge.instance.syncQuickTilePreset(match.first);
  }

  Future<bool> requestAddQuickTile() {
    final targetId = _settings.quickTilePresetId;
    MacroPreset? match;
    if (targetId != null && targetId.isNotEmpty) {
      final list = _presets.where((p) => p.id == targetId);
      if (list.isNotEmpty) match = list.first;
    }
    return WidgetBridge.instance.requestAddQuickTile(match);
  }

  void _loadDeckProfiles(SharedPreferences prefs) {
    try {
      final raw = prefs.getString(_prefDeckProfiles);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        final parsed = decoded
            .whereType<Map<String, dynamic>>()
            .map(DeckProfile.fromJson)
            .toList();
        if (parsed.isNotEmpty) {
          _deckProfiles = parsed;
        }
      }
    } catch (_) {
      _deckProfiles = DeckDefaults.defaultProfiles();
    }
    final savedActive = prefs.getString(_prefActiveDeckProfileId);
    if (savedActive != null && _deckProfiles.any((p) => p.id == savedActive)) {
      _activeDeckProfileId = savedActive;
    } else {
      _activeDeckProfileId = _deckProfiles.first.id;
    }
  }

  Future<void> _saveDeckProfiles() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefDeckProfiles,
      jsonEncode(_deckProfiles.map((p) => p.toJson()).toList()),
    );
    await prefs.setString(_prefActiveDeckProfileId, _activeDeckProfileId);
    notifyListeners();
  }

  Future<void> selectDeckProfile(String id) async {
    if (!_deckProfiles.any((p) => p.id == id)) return;
    _activeDeckProfileId = id;
    await _saveDeckProfiles();
  }

  Future<void> addDeckProfile(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    final id = 'deck_${DateTime.now().microsecondsSinceEpoch}';
    _deckProfiles = [
      ..._deckProfiles,
      DeckProfile(id: id, name: trimmed, tiles: const []),
    ];
    _activeDeckProfileId = id;
    await _saveDeckProfiles();
  }

  Future<void> renameDeckProfile(String id, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return;
    _deckProfiles = _deckProfiles
        .map((p) => p.id == id ? p.copyWith(name: trimmed) : p)
        .toList();
    await _saveDeckProfiles();
  }

  Future<void> deleteDeckProfile(String id) async {
    if (_deckProfiles.length <= 1) return;
    _deckProfiles = _deckProfiles.where((p) => p.id != id).toList();
    if (!_deckProfiles.any((p) => p.id == _activeDeckProfileId)) {
      _activeDeckProfileId = _deckProfiles.first.id;
    }
    await _saveDeckProfiles();
  }

  Future<void> addOrUpdateDeckTile(String profileId, DeckTile tile) async {
    _deckProfiles = _deckProfiles.map((p) {
      if (p.id != profileId) return p;
      final idx = p.tiles.indexWhere((t) => t.id == tile.id);
      final nextTiles = List<DeckTile>.from(p.tiles);
      if (idx >= 0) {
        nextTiles[idx] = tile;
      } else {
        nextTiles.add(tile);
      }
      return p.copyWith(tiles: nextTiles);
    }).toList();
    await _saveDeckProfiles();
  }

  Future<void> deleteDeckTile(String profileId, String tileId) async {
    _deckProfiles = _deckProfiles.map((p) {
      if (p.id != profileId) return p;
      return p.copyWith(
        tiles: p.tiles.where((t) => t.id != tileId).toList(),
      );
    }).toList();
    await _saveDeckProfiles();
  }

  Future<void> moveDeckTile(String profileId, int oldIndex, int newIndex) async {
    _deckProfiles = _deckProfiles.map((p) {
      if (p.id != profileId) return p;
      if (oldIndex < 0 ||
          newIndex < 0 ||
          oldIndex >= p.tiles.length ||
          newIndex >= p.tiles.length) {
        return p;
      }
      final nextTiles = List<DeckTile>.from(p.tiles);
      final item = nextTiles.removeAt(oldIndex);
      nextTiles.insert(newIndex, item);
      return p.copyWith(tiles: nextTiles);
    }).toList();
    await _saveDeckProfiles();
  }

  Future<String> executeDeckTile(DeckTile tile) async {
    switch (tile.actionType) {
      case DeckActionType.preset:
        final pid = tile.presetId;
        if (pid == null || pid.isEmpty) {
          return '${tile.name}: No preset assigned';
        }
        return runPresetById(pid);
      case DeckActionType.shortcut:
        await sendRawKeystroke(tile.modifier, tile.keycode);
        return tile.name;
      case DeckActionType.consumer:
        final res = await sendConsumerKey(tile.consumerUsage);
        final failed = res.where((r) => !r.ok).toList();
        if (failed.isNotEmpty) {
          return failed.first.error ?? 'USB HID not ready';
        }
        return tile.name;
    }
  }

  Future<void> loadPresets() async {
    try {
      final raw = await _secureStorage.read(key: _securePresetsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        _presets = decoded
            .map((e) => MacroPreset.fromJson(e as Map<String, dynamic>))
            .toList();
      } else {
        _presets = const [];
      }
    } catch (_) {
      _presets = const [];
    }
    await WidgetBridge.instance.syncPresets(_presets);
    await _syncQuickTilePreset();
  }

  Future<void> _savePresetsAndSyncWidget() async {
    await _secureStorage.write(
      key: _securePresetsKey,
      value: jsonEncode(_presets.map((p) => p.toJson()).toList()),
    );
    await WidgetBridge.instance.syncPresets(_presets);
    await _syncQuickTilePreset();
    notifyListeners();
  }

  Future<void> addOrUpdatePreset(MacroPreset preset) async {
    final idx = _presets.indexWhere((p) => p.id == preset.id);
    final next = List<MacroPreset>.from(_presets);
    if (idx >= 0) {
      next[idx] = preset;
    } else {
      next.add(preset);
    }
    _presets = next;
    await _savePresetsAndSyncWidget();
  }

  Future<void> deletePreset(String id) async {
    _presets = _presets.where((p) => p.id != id).toList();
    await _savePresetsAndSyncWidget();
  }

  Future<void> reorderPresets(int oldIndex, int newIndex) async {
    final next = List<MacroPreset>.from(_presets);
    if (oldIndex < newIndex) newIndex -= 1;
    final item = next.removeAt(oldIndex);
    next.insert(newIndex, item);
    _presets = next;
    await _savePresetsAndSyncWidget();
  }

  Future<void> syncHomeWidget() => WidgetBridge.instance.syncPresets(_presets);

  Future<bool> requestPinHomeWidget() => WidgetBridge.instance.requestPinWidget();

  Future<String> runPresetById(String presetId) async {
    final match = _presets.where((p) => p.id == presetId);
    if (match.isEmpty) {
      return 'Preset not found';
    }
    final preset = match.first;
    final layout =
        preset.layoutId != null ? layoutById(preset.layoutId!) : defaultLayout;
    final delayMs = _settings.keystrokeDelayMs.clamp(2, 100);

    if (preset.targetType == MacroPresetTargetType.dongle &&
        preset.targetId != null &&
        preset.targetId!.isNotEmpty) {
      final paired = _pairedDevices.where((d) => d.id == preset.targetId);
      if (paired.isEmpty) {
        return '${preset.name}: Target dongle not paired';
      }
      final target = paired.first;
      if (!ble.stateFor(target.id).authenticated) {
        return '${preset.name}: ${target.displayName} is not connected';
      }
      final encoded = preset.encode(layout);
      if (encoded.keystrokes.isEmpty) {
        return '${preset.name}: Preset has no keystrokes';
      }
      if (encoded.keystrokes.length > 512) {
        return '${preset.name}: Exceeds 512 keystroke limit';
      }
      final results = await ble.sendKeystrokesToTargets(
        targets: [target],
        keystrokes: encoded.keystrokes,
        delayMs: delayMs,
      );
      final r = results.first;
      return r.error != null
          ? '${preset.name}: ${r.error}'
          : '${preset.name} → ${target.displayName}: ${r.ack!.status.name}';
    }

    if (preset.targetType == MacroPresetTargetType.linkDevice &&
        preset.targetId != null &&
        preset.targetId!.isNotEmpty) {
      if (!link.isSignedIn) {
        return '${preset.name}: Sign in to GHOST Link first';
      }
      var devMatch = link.myDevices.where((d) => d.id == preset.targetId);
      if (devMatch.isEmpty) {
        try {
          await link.refreshMyDevices();
        } catch (_) {}
        devMatch = link.myDevices.where((d) => d.id == preset.targetId);
      }
      if (devMatch.isEmpty) {
        return '${preset.name}: Target device not found in GHOST Link';
      }
      final targetDevice = devMatch.first;
      await link.connectToOwnDevice(targetDevice);

      final caps = link.remoteCapabilities;
      if (caps?.supportsText == true) {
        for (final step in preset.steps) {
          switch (step.type) {
            case MacroStepType.text:
            case MacroStepType.secret:
              if (step.value.isEmpty) break;
              final res = await link.sendRemoteText(
                step.value,
                pressEnter: false,
                delayMs: delayMs,
              );
              if (res.status != LinkAckStatus.ok) {
                return '${preset.name} → ${targetDevice.name}: ${res.detail.isNotEmpty ? res.detail : LinkAckStatus.label(res.status)}';
              }
              break;
            case MacroStepType.key:
              final res = await link.sendRemoteKeystrokes(
                [MacroSpecialKeys.keystrokeFor(step.value)],
                delayMs: delayMs,
              );
              if (res.status != LinkAckStatus.ok) {
                return '${preset.name} → ${targetDevice.name}: ${res.detail.isNotEmpty ? res.detail : LinkAckStatus.label(res.status)}';
              }
              break;
            case MacroStepType.delay:
              await Future<void>.delayed(
                Duration(milliseconds: step.delayMs.clamp(50, 5000)),
              );
              break;
          }
        }
        return '${preset.name} → ${targetDevice.name}: ok';
      }

      final encoded = preset.encode(layout);
      if (encoded.keystrokes.isEmpty) {
        return '${preset.name}: Preset has no keystrokes';
      }
      if (encoded.keystrokes.length > 512) {
        return '${preset.name}: Exceeds 512 keystroke limit';
      }
      final res = await link.sendRemoteKeystrokes(
        encoded.keystrokes,
        delayMs: delayMs,
      );
      return '${preset.name} → ${targetDevice.name}: ${res.detail.isNotEmpty ? res.detail : LinkAckStatus.label(res.status)}';
    }

    final encoded = preset.encode(layout);
    if (encoded.keystrokes.isEmpty) {
      return '${preset.name}: Preset has no keystrokes';
    }
    if (encoded.keystrokes.length > 512) {
      return '${preset.name}: Exceeds 512 keystroke limit';
    }
    final results = await sendKeystrokesToSelected(encoded.keystrokes);
    if (results.length == 1) {
      final r = results.first;
      return r.error != null
          ? '${preset.name}: ${r.error}'
          : '${preset.name}: ${r.ack!.status.name}';
    }
    final okCount = results.where((r) => r.ok).length;
    return '${preset.name}: Sent to $okCount / ${results.length} dongles';
  }

  String _primaryTargetId() {
    final targets = selectedTargets.isNotEmpty ? selectedTargets : _pairedDevices;
    if (targets.isEmpty) {
      throw StateError('No GHOST Dongle paired');
    }
    return targets.first.id;
  }

  Future<void> respondToFidoPrompt(String deviceId, int decision) async {
    await ble.sendFidoResponse(deviceId, decision);
    await refreshFidoInfo(deviceId);
  }

  Future<void> setFidoPin(String deviceId, String pin) async {
    final ack = await ble.setFidoPin(deviceId, pin);
    if (ack.status != GhostAckStatus.ok) {
      throw StateError('Failed to update FIDO2 PIN (${ack.status.name})');
    }
    await refreshFidoInfo(deviceId);
  }

  Future<void> setFidoUvConfig(String deviceId, bool enabled) async {
    final ack = await ble.setFidoUvConfig(deviceId, enabled);
    if (ack.status != GhostAckStatus.ok) {
      throw StateError('Failed to update Biometric UV setting (${ack.status.name})');
    }
    await refreshFidoInfo(deviceId);
  }

  String? get _effectiveGithubToken =>
      _settings.githubRepoPrivate ? _githubToken : null;

  Future<void> updateGithubSource({
    required String repo,
    required bool isPrivate,
    String? token,
    bool clearToken = false,
  }) async {
    final normalized = FirmwareUpdateService.normalizeRepo(repo);
    if (clearToken) {
      _githubToken = null;
      await _secureStorage.delete(key: _secureGithubTokenKey);
    } else if (token != null && token.trim().isNotEmpty) {
      final trimmed = token.trim();
      _githubToken = trimmed;
      await _secureStorage.write(key: _secureGithubTokenKey, value: trimmed);
    }

    await updateSettings(
      _settings.copyWith(
        githubRepo: normalized,
        githubRepoPrivate: isPrivate,
      ),
    );
    _lastReleaseCheckAt = null;
    _latestRelease = null;
    _noReleasePublished = false;
    _releaseCheckError = null;
    _lastAppReleaseCheckAt = null;
    _latestAppRelease = null;
    _noAppReleasePublished = false;
    _appReleaseError = null;
    notifyListeners();
    await Future.wait([
      checkLatestFirmwareRelease(force: true),
      checkLatestAppRelease(force: true),
    ]);
  }

  Future<GitHubAppRelease?> checkLatestAppRelease({
    bool force = false,
    bool silent = false,
  }) async {
    if (!force &&
        _lastAppReleaseCheckAt != null &&
        DateTime.now().difference(_lastAppReleaseCheckAt!) <
            const Duration(minutes: 15)) {
      return _latestAppRelease;
    }
    if (_checkingAppRelease) return _latestAppRelease;

    _checkingAppRelease = true;
    if (!silent) {
      _appReleaseError = null;
    }
    notifyListeners();

    try {
      final rel = await firmwareUpdates.fetchLatestAppRelease(
        repo: _settings.githubRepo,
        authToken: _effectiveGithubToken,
        includePreReleases: _settings.includePreReleases,
      );
      _latestAppRelease = rel;
      _noAppReleasePublished = rel == null;
      _lastAppReleaseCheckAt = DateTime.now();
      _appReleaseError = null;
      return rel;
    } catch (e) {
      if (!silent) {
        _appReleaseError = e.toString();
      }
      return _latestAppRelease;
    } finally {
      _checkingAppRelease = false;
      notifyListeners();
    }
  }

  String _safeCacheTag(String raw) =>
      raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');

  Future<Directory> _updatesCacheDir() async {
    final cacheDir = await NativeBridge.getAppCacheDir();
    final baseDir = (cacheDir != null && cacheDir.isNotEmpty)
        ? cacheDir
        : Directory.systemTemp.path;
    return Directory('$baseDir/updates');
  }

  Future<void> _cleanupOldUpdateFiles({String? keepFileName}) async {
    try {
      final dir = await _updatesCacheDir();
      await FirmwareUpdateService.cleanupUpdatesCache(
        dir,
        currentAppVersion: _appVersion,
        keepFileName: keepFileName,
      );
    } catch (_) {}
  }

  Future<String> downloadAndInstallAppUpdate({
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final release = _latestAppRelease ?? await checkLatestAppRelease(force: true);
    if (release == null) {
      throw FirmwareUpdateException('No Android APK release found on GitHub.');
    }

    String? expectedSha;
    if (release.checksumsAsset != null) {
      final sums = await firmwareUpdates.fetchChecksums(
        release.checksumsAsset!,
        authToken: _effectiveGithubToken,
      );
      expectedSha = sums[release.apkAsset.name.toLowerCase()];
    }

    final updatesDir = await _updatesCacheDir();
    final fileName = 'ghost-app-${_safeCacheTag(release.tagName)}.apk';
    final apkPath = '${updatesDir.path}/$fileName';
    await _cleanupOldUpdateFiles(keepFileName: fileName);

    await firmwareUpdates.downloadApkToFile(
      release.apkAsset,
      apkPath,
      onProgress: onProgress,
      isCancelled: isCancelled,
      expectedSha256: expectedSha,
      authToken: _effectiveGithubToken,
      reuseCached: true,
    );

    return NativeBridge.installApk(apkPath);
  }

  Future<Map<String, String>> fetchReleaseChecksums(GitHubReleaseAsset asset) {
    return firmwareUpdates.fetchChecksums(
      asset,
      authToken: _effectiveGithubToken,
    );
  }

  Future<Uint8List> downloadReleaseFirmware(
    GitHubReleaseAsset asset, {
    String? releaseTag,
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
    String? expectedSha256,
  }) async {
    if (releaseTag != null && releaseTag.trim().isNotEmpty) {
      final updatesDir = await _updatesCacheDir();
      final fileName =
          'ghost-fw-${_safeCacheTag(releaseTag)}-${_safeCacheTag(asset.name)}';
      final bytes = await firmwareUpdates.downloadFirmwareCached(
        asset,
        '${updatesDir.path}/$fileName',
        onProgress: onProgress,
        isCancelled: isCancelled,
        expectedSha256: expectedSha256,
        authToken: _effectiveGithubToken,
      );
      unawaited(_cleanupOldUpdateFiles(keepFileName: fileName));
      return bytes;
    }
    return firmwareUpdates.downloadFirmwareBytes(
      asset,
      onProgress: onProgress,
      isCancelled: isCancelled,
      expectedSha256: expectedSha256,
      authToken: _effectiveGithubToken,
    );
  }

  Future<GitHubFirmwareRelease?> checkLatestFirmwareRelease({
    bool force = false,
    bool silent = false,
  }) async {
    if (!force &&
        _lastReleaseCheckAt != null &&
        DateTime.now().difference(_lastReleaseCheckAt!) <
            const Duration(minutes: 15)) {
      return _latestRelease;
    }
    if (_checkingRelease) return _latestRelease;

    _checkingRelease = true;
    if (!silent) {
      _releaseCheckError = null;
    }
    notifyListeners();

    try {
      final rel = await firmwareUpdates.fetchLatestRelease(
        repo: _settings.githubRepo,
        authToken: _effectiveGithubToken,
        includePreReleases: _settings.includePreReleases,
      );
      _latestRelease = rel;
      _noReleasePublished = rel == null;
      _lastReleaseCheckAt = DateTime.now();
      _releaseCheckError = null;
      return rel;
    } catch (e) {
      if (!silent) {
        _releaseCheckError = e.toString();
      }
      return _latestRelease;
    } finally {
      _checkingRelease = false;
      notifyListeners();
    }
  }

  Future<void> _refreshDeviceOtaState(String deviceId) async {
    late final OtaInfo info;
    try {
      info = await getOtaInfo(deviceId);
    } catch (_) {
      return;
    }
    if (info.minAppMajor > 0 || info.minAppMinor > 0 || info.minAppPatch > 0) {
      try {
        await ble.setClientVersion(
          deviceId,
          _appVersion.major,
          _appVersion.minor,
          info.fwMajor == 0 ? _appVersion.patch : null,
        );
      } catch (_) {}
    }
    unawaited(_syncMousePerformance());
    if (_touchpadTabActive && !_usbMouseEnabled) {
      unawaited(setUsbMouseEnabled(true));
    }
    if (_settings.autoCheckUpdates) {
      unawaited(checkLatestFirmwareRelease(silent: true));
      unawaited(checkLatestAppRelease(silent: true));
    }
  }

  Future<OtaInfo> getOtaInfo([String? deviceId]) async {
    final id = deviceId ?? _primaryTargetId();
    final info = await ble.getOtaInfo(id);
    _otaInfoByDevice[id] = info;
    _fwVersionByDevice[id] = (major: info.fwMajor, minor: info.fwMinor);
    notifyListeners();
    return info;
  }

  Future<({bool hasCrash, String text})> getDiagLog([String? deviceId]) {
    final id = deviceId ?? _primaryTargetId();
    return ble.getDiagLog(id);
  }

  Future<GhostAck> clearDiagLog([String? deviceId]) {
    final id = deviceId ?? _primaryTargetId();
    return ble.clearDiagLog(id);
  }

  UsbIdentityConfig? _lastUsbIdentity;
  UsbIdentityConfig? get lastUsbIdentity => _lastUsbIdentity;

  Future<({List<DonglePairedPhone> phones, int maxSlots})>
      listDonglePairedPhones([String? deviceId]) {
    final id = deviceId ?? _primaryTargetId();
    return ble.listDonglePairedPhones(id);
  }

  Future<GhostAck> renameDonglePairedPhone(
    Uint8List keyId,
    String name, [
    String? deviceId,
  ]) {
    final id = deviceId ?? _primaryTargetId();
    return ble.renameDonglePairedPhone(id, keyId, name);
  }

  Future<GhostAck> deleteDonglePairedPhone(
    Uint8List keyId, [
    String? deviceId,
  ]) {
    final id = deviceId ?? _primaryTargetId();
    return ble.deleteDonglePairedPhone(id, keyId);
  }

  Future<UsbIdentityConfig> getUsbIdentity([String? deviceId]) async {
    final id = deviceId ?? _primaryTargetId();
    final cfg = await ble.getUsbIdentity(id);
    _lastUsbIdentity = cfg;
    notifyListeners();
    return cfg;
  }

  Future<UsbIdentityConfig> setUsbIdentity(
    UsbIdentityConfig cfg, [
    String? deviceId,
  ]) async {
    final id = deviceId ?? _primaryTargetId();
    final updated = await ble.setUsbIdentity(id, cfg);
    _lastUsbIdentity = updated;
    notifyListeners();
    return updated;
  }

  Future<void> uploadFirmwareOta(
    String deviceId,
    Uint8List imageBytes, {
    required void Function(int sentBytes, int totalBytes) onProgress,
    required bool Function() isCancelled,
  }) async {
    if (imageBytes.length < 4096 || imageBytes[0] != 0xE9) {
      throw ArgumentError('Invalid ESP32-S3 firmware binary (expected 0xE9 header)');
    }
    final digest = await Sha256().hash(imageBytes);
    final shaBytes = Uint8List.fromList(digest.bytes);

    final prevSuspended = _autoConnectSuspended;
    _autoConnectSuspended = true;
    var otaCompleted = false;
    try {
      final beginAck = await ble.otaBegin(deviceId, imageBytes.length, shaBytes);
      if (beginAck.status != GhostAckStatus.ok) {
        throw StateError('Dongle rejected OTA start (${beginAck.status.name})');
      }

      var offset = 0;
      try {
        while (offset < imageBytes.length) {
          if (isCancelled()) {
            await ble.otaAbort(deviceId).catchError(
                  (_) => const GhostAck(
                    cmdType: 0x1F,
                    status: GhostAckStatus.aborted,
                    usbReady: false,
                    fwMajor: 1,
                    fwMinor: 8,
                  ),
                );
            throw StateError('OTA update cancelled');
          }
          final end = (offset + 512).clamp(0, imageBytes.length);
          final chunk = Uint8List.sublistView(imageBytes, offset, end);
          final ack = await ble.otaChunk(deviceId, offset, chunk);
          if (ack.status != GhostAckStatus.ok) {
            throw StateError('OTA chunk failed at offset $offset (${ack.status.name})');
          }
          offset = end;
          onProgress(offset, imageBytes.length);
        }

        final finishAck = await ble.otaFinish(deviceId);
        if (finishAck.status != GhostAckStatus.ok) {
          throw StateError('OTA verification failed (${finishAck.status.name})');
        }
        _otaInfoByDevice.remove(deviceId);
        _fwVersionByDevice.remove(deviceId);
        otaCompleted = true;
        _lastStatusMessage = 'Firmware updated — dongle rebooting';
        notifyListeners();
      } catch (e) {
        if (!isCancelled()) {
          await ble.otaAbort(deviceId).catchError(
                (_) => const GhostAck(
                  cmdType: 0x1F,
                  status: GhostAckStatus.aborted,
                  usbReady: false,
                  fwMajor: 1,
                  fwMinor: 8,
                ),
              );
        }
        rethrow;
      }
    } finally {
      _autoConnectSuspended = prevSuspended;
      if (otaCompleted && !_autoConnectSuspended) {
        unawaited(_reconnectAfterOtaReboot(deviceId));
      }
    }
  }

  Future<void> _reconnectAfterOtaReboot(String deviceId) async {
    const delays = [
      Duration(milliseconds: 2500),
      Duration(milliseconds: 3000),
    ];
    for (final delay in delays) {
      await Future<void>.delayed(delay);
      if (_otaInfoByDevice.containsKey(deviceId) ||
          _manuallyDisconnectedIds.contains(deviceId) ||
          _autoConnectSuspended) {
        return;
      }
      final st = ble.stateFor(deviceId);
      if (!st.authenticated && !st.connecting) {
        if (_autoConnectRunning) {
          await _armPassiveAutoConnectAndWarmup();
        } else {
          try {
            await connectDevice(deviceId);
          } catch (_) {}
        }
      }
    }
  }

  Future<FidoInfo> refreshFidoInfo([String? deviceId]) async {
    final id = deviceId ?? _primaryTargetId();
    final compat = compatibilityFor(id);
    if (compat.status != DongleCompatibility.compatible) {
      throw StateError(
        compat.message ?? 'Dongle and app versions are incompatible',
      );
    }
    final info = await ble.getFidoInfo(id);
    _fidoInfo = info;
    notifyListeners();
    return info;
  }

  Future<List<FidoResidentCred>> listFidoResidentCreds(String deviceId) {
    return ble.listFidoResidentCreds(deviceId);
  }

  Future<void> deleteFidoCred(String deviceId, int slot) async {
    final ack = await ble.deleteFidoCred(deviceId, slot);
    if (ack.status != GhostAckStatus.ok) {
      throw StateError('Delete passkey failed: ${ack.status.name}');
    }
    await refreshFidoInfo(deviceId);
  }

  Future<Uint8List> exportEncryptedFidoBackup(
    String deviceId,
    String passphrase,
  ) async {
    final raw = await ble.exportFidoBackup(deviceId);
    try {
      return await FidoBackupCrypto.encryptBackup(
        masterSecret: raw.state.masterSecret,
        signCounter: raw.state.signCounter,
        creds: raw.creds,
        passphrase: passphrase,
      );
    } finally {
      raw.state.masterSecret.fillRange(0, raw.state.masterSecret.length, 0);
    }
  }

  Future<void> importEncryptedFidoBackup(
    String deviceId,
    FidoBackupBundle bundle,
  ) async {
    try {
      await ble.importFidoBackup(
        deviceId,
        masterSecret: bundle.masterSecret,
        signCounter: bundle.signCounter,
        creds: bundle.creds,
      );
      await refreshFidoInfo(deviceId);
    } finally {
      bundle.masterSecret.fillRange(0, bundle.masterSecret.length, 0);
    }
  }

  Future<void> resetDongle(String deviceId, int flags) async {
    final ack = await ble.resetDongle(deviceId, flags);
    if (ack.status != GhostAckStatus.ok) {
      throw StateError('Dongle reset failed: ${ack.status.name}');
    }
    if ((flags & ResetDongleFlags.led) != 0) {
      _lastLedConfig = DongleLedConfig.defaults();
    }
    if ((flags & ResetDongleFlags.fido) != 0) {
      _fidoInfo = null;
    }
    if ((flags & ResetDongleFlags.storage) != 0 &&
        _driveState?.mode == DriveMode.internalFlash) {
      _driveState = null;
    }
    if ((flags & ResetDongleFlags.pairing) != 0) {
      await forgetDevice(deviceId);
      _lastStatusMessage = 'Dongle reset & unpaired';
    } else {
      if ((flags & ResetDongleFlags.fido) != 0) {
        try {
          await refreshFidoInfo(deviceId);
        } catch (_) {}
      }
      _lastStatusMessage = 'Dongle reset completed';
    }
    notifyListeners();
  }

  Future<DriveState> refreshDriveState() async {
    final st = await ble.getDriveState(_primaryTargetId());
    _driveState = st;
    notifyListeners();
    return st;
  }

  Future<DriveState> setDriveMode(DriveMode mode, {int? diskSizeMb}) async {
    final targetId = _primaryTargetId();
    if (mode != DriveMode.off) {
      final compat = compatibilityFor(targetId);
      if (compat.status != DongleCompatibility.compatible) {
        throw StateError(
          compat.message ?? 'Dongle and app versions are incompatible',
        );
      }
    }
    final sizeMb = AppSettings.normalizeDriveCapacity(
      diskSizeMb ?? _settings.directWifiCapacityMb,
    );
    if (diskSizeMb != null && sizeMb != _settings.directWifiCapacityMb) {
      unawaited(updateSettings(_settings.copyWith(directWifiCapacityMb: sizeMb)));
    }
    final switchToken = ++_driveSwitchToken;
    _driveBusy = true;
    notifyListeners();
    try {
      if (mode != DriveMode.directWifi) {
        await wifiBridge.stop();
        await NativeBridge.disconnectWifiAp();
      }

      final st = await ble.setDriveMode(
        targetId,
        mode,
        diskSizeMb: sizeMb,
      );
      if (_driveSwitchToken != switchToken) {
        return _driveState ?? st;
      }
      _driveState = st;

      if (mode == DriveMode.directWifi && st.ssid.isNotEmpty) {
        final dir = await NativeBridge.getAppFilesDir() ?? Directory.systemTemp.path;
        final imgFile = File('$dir/ghost_bridge_disk.img');
        final sectors = st.diskSectors > 0 ? st.diskSectors : sizeMb * 2048;
        final apOk = await NativeBridge.connectWifiAp(st.ssid, st.pass);
        if (_driveSwitchToken != switchToken) {
          return _driveState ?? st;
        }
        if (!apOk) {
          throw StateError(
            'Could not join Wi-Fi ${st.ssid}. Approve the Wi-Fi prompt or connect manually.',
          );
        }
        await wifiBridge.start(
          imageFile: imgFile,
          totalSectors: sectors,
          token: st.token,
        );
        if (_driveSwitchToken == switchToken) {
          _driveState = await ble.getDriveState(targetId);
        }
      }

      return _driveState!;
    } finally {
      if (_driveSwitchToken == switchToken) {
        _driveBusy = false;
      }
      notifyListeners();
    }
  }

  Future<void> cancelDriveSwitch() async {
    _driveSwitchToken++;
    _driveBusy = false;
    unawaited(wifiBridge.stop());
    unawaited(NativeBridge.disconnectWifiAp());
    notifyListeners();
    try {
      final targetId = _primaryTargetId();
      _driveState = await ble.setDriveMode(targetId, DriveMode.off);
    } catch (_) {}
    notifyListeners();
  }

  Future<void> reconnectWifiBridge() async {
    final targetId = _primaryTargetId();
    final st = _driveState ?? await refreshDriveState();
    if (st.mode != DriveMode.directWifi || st.ssid.isEmpty) {
      await setDriveMode(DriveMode.directWifi);
      return;
    }
    final switchToken = ++_driveSwitchToken;
    _driveBusy = true;
    notifyListeners();
    try {
      final dir = await NativeBridge.getAppFilesDir() ?? Directory.systemTemp.path;
      final imgFile = File('$dir/ghost_bridge_disk.img');
      final sectors = st.diskSectors > 0
          ? st.diskSectors
          : _settings.directWifiCapacityMb * 2048;
      final apOk = await NativeBridge.connectWifiAp(st.ssid, st.pass);
      if (_driveSwitchToken != switchToken || !apOk) {
        if (!apOk) {
          throw StateError('Could not connect to Wi-Fi ${st.ssid}');
        }
        return;
      }
      await wifiBridge.start(
        imageFile: imgFile,
        totalSectors: sectors,
        token: st.token,
      );
      if (_driveSwitchToken == switchToken) {
        _driveState = await ble.getDriveState(targetId);
      }
    } finally {
      if (_driveSwitchToken == switchToken) {
        _driveBusy = false;
      }
      notifyListeners();
    }
  }

  Future<FatVolume> _activeFatVolume() async {
    final st = _driveState ?? await refreshDriveState();
    if (st.mode == DriveMode.internalFlash) {
      return FatVolume(BleInternalSectorStore(ble, _primaryTargetId()));
    } else if (st.mode == DriveMode.directWifi) {
      final vol = wifiBridge.createFatVolume();
      if (vol != null) return vol;
      final dir = await NativeBridge.getAppFilesDir() ?? Directory.systemTemp.path;
      final imgFile = File('$dir/ghost_bridge_disk.img');
      final sectors = st.diskSectors > 0
          ? st.diskSectors
          : _settings.directWifiCapacityMb * 2048;
      await wifiBridge.ensureImageFormatted(imageFile: imgFile, totalSectors: sectors);
      return wifiBridge.createFatVolume()!;
    }
    throw StateError('Turn on Internal or Direct Wi-Fi mode first');
  }

  Future<List<FatFileEntry>> listActiveDriveFiles() async {
    final vol = await _activeFatVolume();
    return vol.listRootFiles();
  }

  Future<Uint8List> downloadDriveFile(FatFileEntry entry) async {
    final vol = await _activeFatVolume();
    return vol.readFile(entry);
  }

  Future<void> uploadDriveFile(String name, Uint8List bytes) async {
    final vol = await _activeFatVolume();
    await vol.writeFile(name, bytes);
    final st = _driveState;
    if (st != null && st.mode == DriveMode.internalFlash) {
      // Poke dongle so PC sees fresh directory if mounted
      await ble.setDriveMode(_primaryTargetId(), DriveMode.internalFlash);
    }
  }

  Future<void> deleteDriveFile(FatFileEntry entry) async {
    final vol = await _activeFatVolume();
    await vol.deleteFile(entry);
    final st = _driveState;
    if (st != null && st.mode == DriveMode.internalFlash) {
      await ble.setDriveMode(_primaryTargetId(), DriveMode.internalFlash);
    }
  }

  Future<void> formatActiveDrive() async {
    final st = _driveState ?? await refreshDriveState();
    if (st.mode == DriveMode.internalFlash) {
      await ble.formatInternalStorage(_primaryTargetId());
    } else if (st.mode == DriveMode.directWifi) {
      final dir = await NativeBridge.getAppFilesDir() ?? Directory.systemTemp.path;
      final imgFile = File('$dir/ghost_bridge_disk.img');
      final sectors = st.diskSectors > 0
          ? st.diskSectors
          : _settings.directWifiCapacityMb * 2048;
      await wifiBridge.ensureImageFormatted(
        imageFile: imgFile,
        totalSectors: sectors,
        force: true,
      );
      if (st.ssid.isNotEmpty) {
        await wifiBridge.start(
          imageFile: imgFile,
          totalSectors: sectors,
          token: st.token,
        );
      }
    } else {
      throw StateError('Select a drive mode first');
    }
  }

  Future<void> _saveBiometricVaultSession() async {
    final keyB64 = vault.exportVaultKeyBase64();
    if (keyB64 == null || keyB64.isEmpty) return;
    final normalizedUrl =
        BitwardenClient.normalizeServerUrl(_settings.bitwardenServerUrl);
    try {
      await _secureStorage.write(key: _secureBwVaultKey, value: keyB64);
      await _secureStorage.write(
        key: _secureBwAccessToken,
        value: vault.accessToken,
      );
      await _secureStorage.write(
        key: _secureBwRefreshToken,
        value: vault.refreshToken,
      );
      await _secureStorage.write(key: _secureBwServerUrl, value: normalizedUrl);
      if (vault.lastEncryptedSyncJson.isNotEmpty) {
        await _secureStorage.write(
          key: _secureBwSyncCache,
          value: vault.lastEncryptedSyncJson,
        );
      }
      _hasBiometricVaultSession = true;
    } catch (_) {
      // Keep running in RAM even if Keystore write fails.
    }
  }

  Future<void> clearBiometricVaultSession() async {
    _hasBiometricVaultSession = false;
    try {
      await _secureStorage.delete(key: _secureBwVaultKey);
      await _secureStorage.delete(key: _secureBwAccessToken);
      await _secureStorage.delete(key: _secureBwRefreshToken);
      await _secureStorage.delete(key: _secureBwServerUrl);
      await _secureStorage.delete(key: _secureBwSyncCache);
    } catch (_) {
      // Ignore secure storage cleanup errors.
    }
    notifyListeners();
  }

  Future<void> loginAndSyncVault({
    required String email,
    required String masterPassword,
    String? twoFactorCode,
    bool? enableBiometric,
  }) async {
    await vault.loginAndSync(
      serverUrl: _settings.bitwardenServerUrl,
      email: email,
      masterPassword: masterPassword,
      allowSelfSigned: _settings.allowSelfSignedCerts,
      twoFactorCode: twoFactorCode,
    );
    _vaultOfflineMode = false;
    _savedBwEmail = email.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefBwEmail, _savedBwEmail);
    if (enableBiometric == true && !_settings.bitwardenBiometricEnabled) {
      _settings = _settings.copyWith(bitwardenBiometricEnabled: true);
      await prefs.setBool(_prefBwBiometric, true);
    }
    if (_settings.bitwardenBiometricEnabled) {
      await _saveBiometricVaultSession();
    }
    notifyListeners();
  }

  Future<bool> unlockVaultWithBiometrics() async {
    if (!hasBiometricVaultSession) return false;
    final ok = await BiometricService.instance.authenticate(
      reason: 'Unlock Bitwarden Vault',
    );
    if (!ok) return false;

    String? vaultKey;
    String? accessToken;
    String? refreshToken;
    String? storedUrl;
    String? syncCache;
    try {
      vaultKey = await _secureStorage.read(key: _secureBwVaultKey);
      accessToken = await _secureStorage.read(key: _secureBwAccessToken);
      refreshToken = await _secureStorage.read(key: _secureBwRefreshToken);
      storedUrl = await _secureStorage.read(key: _secureBwServerUrl);
      syncCache = await _secureStorage.read(key: _secureBwSyncCache);
    } catch (_) {
      vaultKey = null;
    }

    final currentUrl =
        BitwardenClient.normalizeServerUrl(_settings.bitwardenServerUrl);
    if (vaultKey == null ||
        vaultKey.isEmpty ||
        storedUrl == null ||
        BitwardenClient.normalizeServerUrl(storedUrl) != currentUrl) {
      await clearBiometricVaultSession();
      throw VaultSessionExpiredException(
        'Biometric session expired. Please unlock with your Master Password.',
      );
    }

    try {
      final res = await vault.restoreSessionAndSync(
        serverUrl: _settings.bitwardenServerUrl,
        allowSelfSigned: _settings.allowSelfSignedCerts,
        vaultKeyBase64: vaultKey,
        accessToken: accessToken ?? '',
        refreshToken: refreshToken ?? '',
        cachedSyncJson: syncCache,
      );
      _vaultOfflineMode = res.offline;
      await _saveBiometricVaultSession();
      notifyListeners();
      return true;
    } on VaultSessionExpiredException {
      await clearBiometricVaultSession();
      rethrow;
    }
  }

  Future<List<VaultLoginItem>> syncVault() async {
    final items = await vault.syncVault(
      serverUrl: _settings.bitwardenServerUrl,
      allowSelfSigned: _settings.allowSelfSignedCerts,
    );
    _vaultOfflineMode = false;
    if (_settings.bitwardenBiometricEnabled && vault.isUnlocked) {
      unawaited(_saveBiometricVaultSession());
    }
    notifyListeners();
    return items;
  }

  Future<void> _saveBiometricKeepassSession() async {
    final keyB64 = keepass.exportCompositeKeyBase64();
    if (keyB64 == null || keyB64.isEmpty || !hasKeepassFile) return;
    try {
      await _secureStorage.write(key: _secureKpCompositeKey, value: keyB64);
      _hasBiometricKeepassSession = true;
    } catch (_) {
      // Keep running in RAM even if Keystore write fails.
    }
  }

  Future<void> clearBiometricKeepassSession() async {
    _hasBiometricKeepassSession = false;
    try {
      await _secureStorage.delete(key: _secureKpCompositeKey);
    } catch (_) {
      // Ignore secure storage cleanup errors.
    }
    notifyListeners();
  }

  Future<bool> importKeepassFile() async {
    final picked = await NativeBridge.pickFile();
    if (picked == null) return false;
    if (!KdbxReader.isValidKdbxHeader(picked.bytes)) {
      throw const FormatException(
        'Selected file is not a valid KeePass (.kdbx) v3/v4 database.',
      );
    }
    final filesDir = await NativeBridge.getAppFilesDir();
    if (filesDir == null || filesDir.isEmpty) {
      throw StateError('App storage directory is unavailable.');
    }
    final dest = File('$filesDir/keepass_vault.kdbx');
    await dest.writeAsBytes(picked.bytes, flush: true);

    keepass.lock();
    await clearBiometricKeepassSession();
    _keepassFilePath = dest.path;
    _keepassFileName = picked.name.trim().isNotEmpty ? picked.name.trim() : 'database.kdbx';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefKpFilePath, dest.path);
    await prefs.setString(_prefKpFileName, _keepassFileName);
    notifyListeners();
    return true;
  }

  Future<void> removeKeepassFile() async {
    final path = _keepassFilePath;
    if (path != null && path.isNotEmpty) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {
        // Ignore deletion error.
      }
    }
    keepass.lock();
    await clearBiometricKeepassSession();
    _keepassFilePath = null;
    _keepassFileName = '';
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefKpFilePath);
    await prefs.remove(_prefKpFileName);
    notifyListeners();
  }

  Future<void> unlockKeepass({
    required String password,
    Uint8List? keyFileBytes,
    bool? enableBiometric,
  }) async {
    final path = _keepassFilePath;
    if (path == null || path.isEmpty) {
      throw StateError('No KeePass database imported yet.');
    }
    final bytes = await File(path).readAsBytes();
    await keepass.unlockWithCredentials(
      kdbxBytes: bytes,
      password: password,
      keyFileBytes: keyFileBytes,
    );
    if (enableBiometric == true && !_settings.keepassBiometricEnabled) {
      _settings = _settings.copyWith(keepassBiometricEnabled: true);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_prefKpBiometric, true);
    }
    if (_settings.keepassBiometricEnabled) {
      await _saveBiometricKeepassSession();
    }
    notifyListeners();
  }

  Future<bool> unlockKeepassWithBiometrics() async {
    if (!hasBiometricKeepassSession) return false;
    final path = _keepassFilePath;
    if (path == null || path.isEmpty) {
      await clearBiometricKeepassSession();
      return false;
    }
    final ok = await BiometricService.instance.authenticate(
      reason: 'Unlock KeePass Vault',
    );
    if (!ok) return false;

    String? keyB64;
    try {
      keyB64 = await _secureStorage.read(key: _secureKpCompositeKey);
    } catch (_) {
      keyB64 = null;
    }
    if (keyB64 == null || keyB64.isEmpty) {
      await clearBiometricKeepassSession();
      throw KdbxInvalidCredentialsException(
        'Biometric key is missing. Please unlock with your Master Password.',
      );
    }

    final bytes = await File(path).readAsBytes();
    try {
      await keepass.unlockWithCompositeKey(
        kdbxBytes: bytes,
        compositeKeyBase64: keyB64,
      );
      notifyListeners();
      return true;
    } on KdbxInvalidCredentialsException {
      await clearBiometricKeepassSession();
      rethrow;
    }
  }

  void lockKeepass() {
    keepass.lock();
    notifyListeners();
  }

  Future<void> signOutKeepass() async {
    keepass.lock();
    await clearBiometricKeepassSession();
  }

  ({
    bool hasDongle,
    String dongleName,
    bool usbReady,
    String defaultLayout,
  }) _readLocalDongleStatus() {
    final targets = activeTargets;
    if (targets.isEmpty) {
      return (
        hasDongle: false,
        dongleName: 'None',
        usbReady: false,
        defaultLayout: defaultLayout.id,
      );
    }
    final primary = targets.first;
    final st = ble.stateFor(primary.id);
    return (
      hasDongle: true,
      dongleName: targets.length == 1
          ? primary.displayName
          : '${primary.displayName} (+${targets.length - 1})',
      usbReady: st.usbReady,
      defaultLayout: defaultLayout.id,
    );
  }

  ({
    bool enabled,
    bool ready,
    String platform,
    bool supportsText,
    bool supportsMedia,
    bool supportsMouse,
    String? permissionNote,
  }) _readLocalDirectInputStatus() {
    final isAndroid = Platform.isAndroid;
    final enabled = link.allowDirectInput;
    final accReady = link.directInputAccessibilityReady;
    final ready = isAndroid && enabled && accReady;
    final note = !isAndroid
        ? null
        : !enabled
            ? 'Direct input is disabled on this phone'
            : !accReady
                ? 'Enable GHOST Direct Input in Android Accessibility settings'
                : null;
    return (
      enabled: enabled,
      ready: ready,
      platform: isAndroid ? 'android' : Platform.operatingSystem,
      supportsText: ready,
      supportsMedia: isAndroid && enabled,
      supportsMouse: false,
      permissionNote: note,
    );
  }

  ({int status, String detail}) _mapLocalInputResult(LocalInputResult res) {
    if (res.ok) {
      return (status: LinkAckStatus.ok, detail: res.detail);
    }
    if (res.code == 'permission_required') {
      return (status: LinkAckStatus.permissionRequired, detail: res.detail);
    }
    return (status: LinkAckStatus.error, detail: res.detail);
  }

  Future<({int status, String detail})> _executeRemoteKeystrokes(
    List<HidKeystroke> keystrokes,
    int delayMs,
  ) async {
    final targets = activeTargets;
    if (targets.isNotEmpty) {
      final results = await ble.sendKeystrokesToTargets(
        targets: targets,
        keystrokes: keystrokes,
        delayMs: delayMs.clamp(2, 50),
      );
      if (results.any((r) => r.ok)) {
        return (status: LinkAckStatus.ok, detail: 'Typed on PC');
      }
      final first = results.first;
      if (first.ack != null) {
        final mapped = switch (first.ack!.status) {
          GhostAckStatus.usbNotReady => LinkAckStatus.usbNotReady,
          GhostAckStatus.busy => LinkAckStatus.busy,
          _ => LinkAckStatus.error,
        };
        return (status: mapped, detail: first.ack!.status.name);
      }
      return (
        status: LinkAckStatus.error,
        detail: first.error ?? 'BLE send failed',
      );
    }

    if (!link.allowDirectInput) {
      return (
        status: LinkAckStatus.directInputDisabled,
        detail: 'Direct input is disabled on this phone',
      );
    }
    final res = await LocalInputBridge.instance.sendKeystrokes(keystrokes);
    return _mapLocalInputResult(res);
  }

  Future<({int status, String detail})> _executeRemoteTypeText(
    String text,
    bool pressEnter,
    int delayMs,
  ) async {
    final targets = activeTargets;
    if (targets.isNotEmpty) {
      final encoded = HidKeymap.encodeText(
        text,
        defaultLayout,
        pressEnter: pressEnter,
      );
      if (encoded.hasUnmappable) {
        return (
          status: LinkAckStatus.error,
          detail:
              'Unmappable character(s) for ${defaultLayout.name}: ${encoded.unmappableChars.join(' ')}',
        );
      }
      if (encoded.keystrokes.length > 512) {
        return (
          status: LinkAckStatus.error,
          detail: 'Text exceeds 512 keystroke limit',
        );
      }
      return _executeRemoteKeystrokes(encoded.keystrokes, delayMs);
    }

    if (!link.allowDirectInput) {
      return (
        status: LinkAckStatus.directInputDisabled,
        detail: 'Direct input is disabled on this phone',
      );
    }
    final res = await LocalInputBridge.instance.typeText(
      text,
      pressEnter: pressEnter,
    );
    return _mapLocalInputResult(res);
  }

  Future<({int status, String detail})> _executeRemoteConsumerKey(
    int usageId,
  ) async {
    final targets = activeTargets;
    if (targets.isNotEmpty) {
      final results = await ble.sendConsumerKeyToTargets(
        targets: targets,
        usageId: usageId,
      );
      if (results.any((r) => r.ok)) {
        return (status: LinkAckStatus.ok, detail: 'Media key sent');
      }
      final first = results.first;
      return (
        status: LinkAckStatus.error,
        detail: first.error ?? first.ack?.status.name ?? 'BLE send failed',
      );
    }

    if (!link.allowDirectInput) {
      return (
        status: LinkAckStatus.directInputDisabled,
        detail: 'Direct input is disabled on this phone',
      );
    }
    final res = await LocalInputBridge.instance.sendConsumerKey(usageId);
    return _mapLocalInputResult(res);
  }

  Future<({int status, String detail})> _executeRemoteMouseReport(
    int buttons,
    int dx,
    int dy,
    int wheel,
    int pan,
  ) async {
    final targets = activeTargets;
    if (targets.isNotEmpty) {
      await ble.sendMouseReportToTargets(
        targetIds: targets.map((t) => t.id).toSet(),
        buttons: buttons,
        dx: dx,
        dy: dy,
        wheel: wheel,
        pan: pan,
      );
      return (status: LinkAckStatus.ok, detail: 'Mouse report sent');
    }
    return (
      status: LinkAckStatus.denied,
      detail: 'Direct mouse control is not supported on Android',
    );
  }

  void lockVault() {
    vault.lock();
    _vaultOfflineMode = false;
    notifyListeners();
  }

  Future<void> signOutVault() async {
    vault.lock();
    _vaultOfflineMode = false;
    await clearBiometricVaultSession();
  }

  @override
  void dispose() {
    _autoConnectRunning = false;
    stopPeriodicUpdateChecks();
    _adapterStateSub?.cancel();
    _typingTimer?.cancel();
    _mouseSyncTimer?.cancel();
    _proximityTimer?.cancel();
    unawaited(ProximityBridge.instance.stop());
    _bleSub.cancel();
    incomingSharedText.dispose();
    wifiBridge.removeListener(_onWifiBridgeChanged);
    link.removeListener(_onLinkChanged);
    link.dispose();
    unawaited(wifiBridge.stop());
    unawaited(NativeBridge.disconnectWifiAp());
    ble.dispose();
    vault.lock();
    super.dispose();
  }
}
