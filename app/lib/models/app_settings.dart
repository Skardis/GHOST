import '../hid/keymap.dart';

class AppSettings {
  const AppSettings({
    this.bitwardenEnabled = false,
    this.bitwardenServerUrl = 'https://vault.bitwarden.com',
    this.allowSelfSignedCerts = false,
    this.defaultLayout = KeyboardLayout.usQwerty,
    this.keystrokeDelayMs = 12,
  });

  final bool bitwardenEnabled;
  final String bitwardenServerUrl;
  final bool allowSelfSignedCerts;
  final KeyboardLayout defaultLayout;
  final int keystrokeDelayMs;

  AppSettings copyWith({
    bool? bitwardenEnabled,
    String? bitwardenServerUrl,
    bool? allowSelfSignedCerts,
    KeyboardLayout? defaultLayout,
    int? keystrokeDelayMs,
  }) {
    return AppSettings(
      bitwardenEnabled: bitwardenEnabled ?? this.bitwardenEnabled,
      bitwardenServerUrl: bitwardenServerUrl ?? this.bitwardenServerUrl,
      allowSelfSignedCerts: allowSelfSignedCerts ?? this.allowSelfSignedCerts,
      defaultLayout: defaultLayout ?? this.defaultLayout,
      keystrokeDelayMs: keystrokeDelayMs ?? this.keystrokeDelayMs,
    );
  }
}
