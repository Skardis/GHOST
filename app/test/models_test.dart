import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/models/ghost_device.dart';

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
}
