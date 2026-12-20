import '../hid/keymap.dart';

class AppSettings {
  const AppSettings({
    this.bitwardenEnabled = false,
    this.bitwardenServerUrl = 'https://vault.bitwarden.com',
    this.allowSelfSignedCerts = false,
    this.defaultLayoutId = 'us',
    this.enabledLayoutIds = BuiltInLayouts.defaultEnabledIds,
    this.pressEnterAfterTyping = true,
    this.keystrokeDelayMs = 12,
    this.touchpadSensitivity = 1.6,
    this.scrollSensitivity = 1.0,
    this.naturalScroll = true,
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
  });

  final bool bitwardenEnabled;
  final String bitwardenServerUrl;
  final bool allowSelfSignedCerts;
  final String defaultLayoutId;
  final List<String> enabledLayoutIds;
  final bool pressEnterAfterTyping;
  final int keystrokeDelayMs;
  final double touchpadSensitivity;
  final double scrollSensitivity;
  final bool naturalScroll;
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

  static int normalizeDriveCapacity(int mb) {
    if (mb == 128 || mb == 256) return mb;
    return 64;
  }

  static int normalizeTouchpadReportIntervalMs(int ms) {
    if (ms >= 16) return 20;
    if (ms >= 10) return 12;
    return 8;
  }

  static String normalizePointerMode(String? mode) {
    if (mode == 'mouse') return 'mouse';
    if (mode == 'hybrid') return 'hybrid';
    return 'touchpad';
  }

  AppSettings copyWith({
    bool? bitwardenEnabled,
    String? bitwardenServerUrl,
    bool? allowSelfSignedCerts,
    String? defaultLayoutId,
    List<String>? enabledLayoutIds,
    bool? pressEnterAfterTyping,
    int? keystrokeDelayMs,
    double? touchpadSensitivity,
    double? scrollSensitivity,
    bool? naturalScroll,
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
  }) {
    final normalizedMode = pointerMode != null
        ? normalizePointerMode(pointerMode)
        : this.pointerMode;
    final normalizedRepo =
        (githubRepo != null && githubRepo.trim().isNotEmpty)
            ? githubRepo.trim()
            : this.githubRepo;
    return AppSettings(
      bitwardenEnabled: bitwardenEnabled ?? this.bitwardenEnabled,
      bitwardenServerUrl: bitwardenServerUrl ?? this.bitwardenServerUrl,
      allowSelfSignedCerts: allowSelfSignedCerts ?? this.allowSelfSignedCerts,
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
    );
  }
}
