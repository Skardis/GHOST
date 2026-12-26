import '../hid/keymap.dart';

class AppSettings {
  const AppSettings({
    this.bitwardenEnabled = false,
    this.bitwardenServerUrl = 'https://vault.bitwarden.com',
    this.allowSelfSignedCerts = false,
    this.bitwardenBiometricEnabled = false,
    this.keepassEnabled = false,
    this.keepassBiometricEnabled = false,
    this.activeVaultSource = 'bitwarden',
    this.defaultLayoutId = 'us',
    this.enabledLayoutIds = BuiltInLayouts.defaultEnabledIds,
    this.pressEnterAfterTyping = true,
    this.keystrokeDelayMs = 12,
    this.touchpadSensitivity = 1.6,
    this.scrollSensitivity = 1.0,
    this.naturalScroll = true,
    this.kineticScroll = true,
    this.mouseSmoothing = true,
    this.highRateBleMouse = true,
    this.touchpadReportIntervalMs = 8,
    this.jigglerIntervalSecs = 30,
    this.pointerMode = 'touchpad',
    this.directWifiCapacityMb = 64,
    this.appLockEnabled = false,
    this.autoCheckUpdates = true,
    this.includePreReleases = false,
    this.githubRepo = 'Skardis/GHOST',
    this.githubRepoPrivate = false,
    this.experimentalFeaturesEnabled = false,
    this.proximityEnabled = false,
    this.proximityDeviceId,
    this.proximityLockRssi = -80,
    this.proximityUnlockRssi = -62,
    this.proximityLockDelaySecs = 5,
    this.proximityUnlockDelaySecs = 2,
    this.proximityLockAction = 'win_l',
    this.proximityAutoUnlock = false,
    this.proximityUnlockPresetId,
    this.proximityUnlockConfirm = true,
    this.proximityUnlockExpiryMins = 30,
    this.proximityWakeBeforeUnlock = true,
    this.quickTilePresetId,
    this.airMouseSensitivity = 1.5,
    this.appLocaleCode = 'system',
  });

  static const List<String> supportedLocaleCodes = [
    'en',
    'cs',
    'sk',
    'de',
    'pl',
    'es',
    'fr',
    'it',
    'pt',
    'nl',
    'uk',
    'ru',
    'ja',
    'zh',
    'ko',
  ];

  static String normalizeLocaleCode(String? code) {
    final normalized = code?.trim().toLowerCase();
    if (normalized != null && supportedLocaleCodes.contains(normalized)) {
      return normalized;
    }
    return 'system';
  }

  final bool bitwardenEnabled;
  final String bitwardenServerUrl;
  final bool allowSelfSignedCerts;
  final bool bitwardenBiometricEnabled;
  final bool keepassEnabled;
  final bool keepassBiometricEnabled;
  final String activeVaultSource; // 'bitwarden' | 'keepass'
  final String defaultLayoutId;
  final List<String> enabledLayoutIds;
  final bool pressEnterAfterTyping;
  final int keystrokeDelayMs;
  final double touchpadSensitivity;
  final double scrollSensitivity;
  final bool naturalScroll;
  final bool kineticScroll;
  final bool mouseSmoothing;
  final bool highRateBleMouse;
  final int touchpadReportIntervalMs;
  final int jigglerIntervalSecs;
  final String pointerMode; // 'touchpad' | 'hybrid' | 'mouse'
  final int directWifiCapacityMb;
  final bool appLockEnabled;
  final bool autoCheckUpdates;
  final bool includePreReleases;
  final String githubRepo;
  final bool githubRepoPrivate;
  final bool experimentalFeaturesEnabled;
  final bool proximityEnabled;
  final String? proximityDeviceId;
  final int proximityLockRssi;
  final int proximityUnlockRssi;
  final int proximityLockDelaySecs;
  final int proximityUnlockDelaySecs;
  final String proximityLockAction; // 'win_l' | 'mac_lock' | 'linux_super_l' | 'preset:<id>'
  final bool proximityAutoUnlock;
  final String? proximityUnlockPresetId;
  final bool proximityUnlockConfirm;
  final int proximityUnlockExpiryMins;
  final bool proximityWakeBeforeUnlock;
  final String? quickTilePresetId;
  final double airMouseSensitivity;
  final String appLocaleCode;

  static int normalizeDriveCapacity(int mb) {
    if (mb == 128 || mb == 256) return mb;
    return 64;
  }

  static int normalizeTouchpadReportIntervalMs(int ms) {
    if (ms >= 16) return 20;
    if (ms >= 10) return 12;
    return 8;
  }

  static String normalizeVaultSource(String? source) {
    if (source == 'keepass') return 'keepass';
    return 'bitwarden';
  }

  static String normalizePointerMode(String? mode) {
    if (mode == 'mouse') return 'mouse';
    if (mode == 'hybrid') return 'hybrid';
    return 'touchpad';
  }

  static String normalizeProximityLockAction(String? action) {
    if (action == null || action.isEmpty) return 'win_l';
    if (action == 'win_l' ||
        action == 'mac_lock' ||
        action == 'linux_super_l' ||
        (action.startsWith('preset:') && action.length > 7)) {
      return action;
    }
    return 'win_l';
  }

  AppSettings copyWith({
    bool? bitwardenEnabled,
    String? bitwardenServerUrl,
    bool? allowSelfSignedCerts,
    bool? bitwardenBiometricEnabled,
    bool? keepassEnabled,
    bool? keepassBiometricEnabled,
    String? activeVaultSource,
    String? defaultLayoutId,
    List<String>? enabledLayoutIds,
    bool? pressEnterAfterTyping,
    int? keystrokeDelayMs,
    double? touchpadSensitivity,
    double? scrollSensitivity,
    bool? naturalScroll,
    bool? kineticScroll,
    bool? mouseSmoothing,
    bool? highRateBleMouse,
    int? touchpadReportIntervalMs,
    int? jigglerIntervalSecs,
    String? pointerMode,
    int? directWifiCapacityMb,
    bool? appLockEnabled,
    bool? autoCheckUpdates,
    bool? includePreReleases,
    String? githubRepo,
    bool? githubRepoPrivate,
    bool? experimentalFeaturesEnabled,
    bool? proximityEnabled,
    String? proximityDeviceId,
    bool clearProximityDeviceId = false,
    int? proximityLockRssi,
    int? proximityUnlockRssi,
    int? proximityLockDelaySecs,
    int? proximityUnlockDelaySecs,
    String? proximityLockAction,
    bool? proximityAutoUnlock,
    String? proximityUnlockPresetId,
    bool clearProximityUnlockPresetId = false,
    bool? proximityUnlockConfirm,
    int? proximityUnlockExpiryMins,
    bool? proximityWakeBeforeUnlock,
    String? quickTilePresetId,
    bool clearQuickTilePresetId = false,
    double? airMouseSensitivity,
    String? appLocaleCode,
  }) {
    final normalizedMode = pointerMode != null
        ? normalizePointerMode(pointerMode)
        : this.pointerMode;
    final normalizedRepo =
        (githubRepo != null && githubRepo.trim().isNotEmpty)
            ? githubRepo.trim()
            : this.githubRepo;
    final nextLockRssi = (proximityLockRssi ?? this.proximityLockRssi).clamp(-95, -55);
    final rawUnlockRssi = (proximityUnlockRssi ?? this.proximityUnlockRssi).clamp(-85, -35);
    final nextUnlockRssi = rawUnlockRssi < nextLockRssi + 8
        ? (nextLockRssi + 8).clamp(-85, -35)
        : rawUnlockRssi;
    final nextDeviceId = clearProximityDeviceId
        ? null
        : (proximityDeviceId ?? this.proximityDeviceId);
    final nextUnlockPresetId = clearProximityUnlockPresetId
        ? null
        : (proximityUnlockPresetId ?? this.proximityUnlockPresetId);

    final nextExperimental =
        experimentalFeaturesEnabled ?? this.experimentalFeaturesEnabled;
    final nextProximityEnabled =
        nextExperimental ? (proximityEnabled ?? this.proximityEnabled) : false;

    return AppSettings(
      bitwardenEnabled: bitwardenEnabled ?? this.bitwardenEnabled,
      bitwardenServerUrl: bitwardenServerUrl ?? this.bitwardenServerUrl,
      allowSelfSignedCerts: allowSelfSignedCerts ?? this.allowSelfSignedCerts,
      bitwardenBiometricEnabled:
          bitwardenBiometricEnabled ?? this.bitwardenBiometricEnabled,
      keepassEnabled: keepassEnabled ?? this.keepassEnabled,
      keepassBiometricEnabled:
          keepassBiometricEnabled ?? this.keepassBiometricEnabled,
      activeVaultSource: normalizeVaultSource(
        activeVaultSource ?? this.activeVaultSource,
      ),
      defaultLayoutId: defaultLayoutId ?? this.defaultLayoutId,
      enabledLayoutIds: enabledLayoutIds ?? this.enabledLayoutIds,
      pressEnterAfterTyping:
          pressEnterAfterTyping ?? this.pressEnterAfterTyping,
      keystrokeDelayMs: (keystrokeDelayMs ?? this.keystrokeDelayMs).clamp(2, 50),
      touchpadSensitivity:
          (touchpadSensitivity ?? this.touchpadSensitivity).clamp(0.5, 4.0),
      scrollSensitivity:
          (scrollSensitivity ?? this.scrollSensitivity).clamp(0.3, 3.0),
      naturalScroll: naturalScroll ?? this.naturalScroll,
      kineticScroll: kineticScroll ?? this.kineticScroll,
      mouseSmoothing: mouseSmoothing ?? this.mouseSmoothing,
      highRateBleMouse: highRateBleMouse ?? this.highRateBleMouse,
      touchpadReportIntervalMs: normalizeTouchpadReportIntervalMs(
        touchpadReportIntervalMs ?? this.touchpadReportIntervalMs,
      ),
      jigglerIntervalSecs:
          (jigglerIntervalSecs ?? this.jigglerIntervalSecs).clamp(5, 120),
      pointerMode: normalizedMode,
      directWifiCapacityMb: normalizeDriveCapacity(
        directWifiCapacityMb ?? this.directWifiCapacityMb,
      ),
      appLockEnabled: appLockEnabled ?? this.appLockEnabled,
      autoCheckUpdates: autoCheckUpdates ?? this.autoCheckUpdates,
      includePreReleases: includePreReleases ?? this.includePreReleases,
      githubRepo: normalizedRepo,
      githubRepoPrivate: githubRepoPrivate ?? this.githubRepoPrivate,
      experimentalFeaturesEnabled: nextExperimental,
      proximityEnabled: nextProximityEnabled,
      proximityDeviceId: nextDeviceId,
      proximityLockRssi: nextLockRssi,
      proximityUnlockRssi: nextUnlockRssi,
      proximityLockDelaySecs:
          (proximityLockDelaySecs ?? this.proximityLockDelaySecs).clamp(2, 20),
      proximityUnlockDelaySecs:
          (proximityUnlockDelaySecs ?? this.proximityUnlockDelaySecs).clamp(1, 10),
      proximityLockAction: normalizeProximityLockAction(
        proximityLockAction ?? this.proximityLockAction,
      ),
      proximityAutoUnlock: proximityAutoUnlock ?? this.proximityAutoUnlock,
      proximityUnlockPresetId: nextUnlockPresetId,
      proximityUnlockConfirm:
          proximityUnlockConfirm ?? this.proximityUnlockConfirm,
      proximityUnlockExpiryMins:
          (proximityUnlockExpiryMins ?? this.proximityUnlockExpiryMins).clamp(0, 240),
      proximityWakeBeforeUnlock:
          proximityWakeBeforeUnlock ?? this.proximityWakeBeforeUnlock,
      quickTilePresetId: clearQuickTilePresetId
          ? null
          : (quickTilePresetId ?? this.quickTilePresetId),
      airMouseSensitivity:
          (airMouseSensitivity ?? this.airMouseSensitivity).clamp(0.5, 4.0),
      appLocaleCode: normalizeLocaleCode(appLocaleCode ?? this.appLocaleCode),
    );
  }
}
