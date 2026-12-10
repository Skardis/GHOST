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
  });

  final bool bitwardenEnabled;
  final String bitwardenServerUrl;
  final bool allowSelfSignedCerts;
  final String defaultLayoutId;
  final List<String> enabledLayoutIds;
  final bool pressEnterAfterTyping;
  final int keystrokeDelayMs;

  AppSettings copyWith({
    bool? bitwardenEnabled,
    String? bitwardenServerUrl,
    bool? allowSelfSignedCerts,
    String? defaultLayoutId,
    List<String>? enabledLayoutIds,
    bool? pressEnterAfterTyping,
    int? keystrokeDelayMs,
  }) {
    return AppSettings(
      bitwardenEnabled: bitwardenEnabled ?? this.bitwardenEnabled,
      bitwardenServerUrl: bitwardenServerUrl ?? this.bitwardenServerUrl,
      allowSelfSignedCerts: allowSelfSignedCerts ?? this.allowSelfSignedCerts,
      defaultLayoutId: defaultLayoutId ?? this.defaultLayoutId,
      enabledLayoutIds: enabledLayoutIds ?? this.enabledLayoutIds,
      pressEnterAfterTyping:
          pressEnterAfterTyping ?? this.pressEnterAfterTyping,
      keystrokeDelayMs: (keystrokeDelayMs ?? this.keystrokeDelayMs).clamp(2, 50),
    );
  }
}
