import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/models/ghost_device.dart';
import 'package:ghost_app/models/led_config.dart';

void main() {
  group('PairedGhostDevice', () {
    test('Uses alias when non-empty and falls back to bleName', () {
      const unnamed = PairedGhostDevice(id: 'AA:BB', bleName: 'GHOST-CA78');
      expect(unnamed.displayName, 'GHOST-CA78');

      final named = unnamed.copyWith(alias: '  Work PC  ');
      expect(named.displayName, 'Work PC');

      final cleared = named.copyWith(clearAlias: true);
      expect(cleared.displayName, 'GHOST-CA78');
    });

    test('Roundtrips JSON serialization cleanly', () {
      const dev = PairedGhostDevice(
        id: 'D0:00:3B:6D:CA:78',
        bleName: 'GHOST-CA78',
        alias: 'S3-Zero',
      );
      final parsed = PairedGhostDevice.fromJson(dev.toJson());
      expect(parsed.id, dev.id);
      expect(parsed.bleName, dev.bleName);
      expect(parsed.alias, 'S3-Zero');
      expect(parsed.displayName, 'S3-Zero');
    });
  });

  group('DongleLedConfig', () {
    test('Encodes and decodes 20-byte binary format matching ghost-proto', () {
      final cfg = DongleLedConfig.defaults()
          .copyWith(mode: DongleLedMode.activityOnly, brightness: 75)
          .withColor(3, const Color(0xFF112233));

      final bytes = cfg.toBytes();
      expect(bytes.length, 20);
      expect(bytes[0], 1); // ActivityOnly
      expect(bytes[1], 75);
      expect(bytes.sublist(2 + 3 * 3, 2 + 3 * 4), [0x11, 0x22, 0x33]);

      final decoded = DongleLedConfig.fromBytes(bytes);
      expect(decoded.mode, DongleLedMode.activityOnly);
      expect(decoded.brightness, 75);
      expect(decoded.colors[3].toARGB32(), 0xFF112233);
    });
  });
}
