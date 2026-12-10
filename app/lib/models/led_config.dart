import 'dart:typed_data';
import 'dart:ui';

enum DongleLedMode {
  normal(0, 'Normal', 'Always shows active state colors'),
  activityOnly(1, 'Activity', 'Dark when idle, lights up while typing or pairing'),
  off(2, 'Off', 'Stealth mode (only blinks during physical BOOT pairing)');

  const DongleLedMode(this.code, this.label, this.description);

  final int code;
  final String label;
  final String description;

  static DongleLedMode fromCode(int code) {
    return DongleLedMode.values.firstWhere(
      (m) => m.code == code,
      orElse: () => DongleLedMode.normal,
    );
  }
}

class LedStateSlotInfo {
  const LedStateSlotInfo(this.index, this.title, this.subtitle);

  final int index;
  final String title;
  final String subtitle;
}

const List<LedStateSlotInfo> ledStateSlots = [
  LedStateSlotInfo(0, 'USB Ready', 'Idle with PC USB HID connected'),
  LedStateSlotInfo(1, 'Standby (No USB)', 'Idle without USB HID host'),
  LedStateSlotInfo(2, 'BLE Connected', 'Phone connected and authenticated'),
  LedStateSlotInfo(3, 'Typing', 'Active keystroke playback'),
  LedStateSlotInfo(4, 'Pairing', 'Unpaired or waiting for BOOT button'),
  LedStateSlotInfo(5, 'Auth Error', 'Authentication failure'),
];

class DongleLedConfig {
  const DongleLedConfig({
    required this.mode,
    required this.brightness,
    required this.colors,
  });

  static const int byteLength = 20;

  final DongleLedMode mode;
  final int brightness; // 5..100
  final List<Color> colors; // 6 RGB entries

  factory DongleLedConfig.defaults() {
    return const DongleLedConfig(
      mode: DongleLedMode.normal,
      brightness: 40,
      colors: [
        Color(0xFF00D26A), // [0] USB Ready
        Color(0xFF00B4D8), // [1] Standby (No USB)
        Color(0xFF22C55E), // [2] BLE Connected
        Color(0xFFF59E0B), // [3] Typing
        Color(0xFF3B82F6), // [4] Pairing
        Color(0xFFEF4444), // [5] Auth Error
      ],
    );
  }

  DongleLedConfig copyWith({
    DongleLedMode? mode,
    int? brightness,
    List<Color>? colors,
  }) {
    return DongleLedConfig(
      mode: mode ?? this.mode,
      brightness: (brightness ?? this.brightness).clamp(5, 100),
      colors: colors ?? List<Color>.from(this.colors),
    );
  }

  DongleLedConfig withColor(int index, Color color) {
    final next = List<Color>.from(colors);
    next[index] = color.withAlpha(0xFF);
    return copyWith(colors: next);
  }

  Uint8List toBytes() {
    final out = Uint8List(byteLength);
    out[0] = mode.code;
    out[1] = brightness.clamp(5, 100);
    for (var i = 0; i < 6; i++) {
      final c = colors[i];
      final base = 2 + i * 3;
      out[base] = (c.r * 255).round().clamp(0, 255);
      out[base + 1] = (c.g * 255).round().clamp(0, 255);
      out[base + 2] = (c.b * 255).round().clamp(0, 255);
    }
    return out;
  }

  factory DongleLedConfig.fromBytes(Uint8List bytes) {
    if (bytes.length != byteLength) {
      throw FormatException('Expected $byteLength LED config bytes');
    }
    final mode = DongleLedMode.fromCode(bytes[0]);
    final brightness = bytes[1].clamp(5, 100);
    final colors = <Color>[];
    for (var i = 0; i < 6; i++) {
      final base = 2 + i * 3;
      colors.add(Color.fromARGB(
        0xFF,
        bytes[base],
        bytes[base + 1],
        bytes[base + 2],
      ));
    }
    return DongleLedConfig(
      mode: mode,
      brightness: brightness,
      colors: colors,
    );
  }
}
