import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/models/app_settings.dart';
import 'package:ghost_app/models/macro_deck.dart';

void main() {
  group('Macro Deck models', () {
    test('default profiles are non-empty and use valid catalog icons', () {
      final profiles = DeckDefaults.defaultProfiles();
      expect(profiles.length, greaterThanOrEqualTo(2));
      final validIcons = DeckIconCatalog.all.map((e) => e.key).toSet();
      for (final p in profiles) {
        expect(p.tiles, isNotEmpty);
        for (final t in p.tiles) {
          expect(validIcons.contains(t.iconKey), isTrue, reason: t.iconKey);
        }
      }
    });

    test('roundtrips DeckProfile and all DeckActionType variants via JSON', () {
      const profile = DeckProfile(
        id: 'p1',
        name: 'Custom',
        tiles: [
          DeckTile(
            id: 't1',
            name: 'Login Macro',
            iconKey: 'key',
            colorValue: 0xFF0284C7,
            actionType: DeckActionType.preset,
            presetId: 'preset_42',
          ),
          DeckTile(
            id: 't2',
            name: 'Lock',
            iconKey: 'lock',
            colorValue: 0xFFE11D48,
            actionType: DeckActionType.shortcut,
            modifier: 0x08,
            keycode: 0x0F,
          ),
          DeckTile(
            id: 't3',
            name: 'Mute',
            iconKey: 'volume_off',
            colorValue: 0xFFD97706,
            actionType: DeckActionType.consumer,
            consumerUsage: 0x00E2,
          ),
        ],
      );

      final encoded = jsonEncode(profile.toJson());
      final decoded =
          DeckProfile.fromJson(jsonDecode(encoded) as Map<String, dynamic>);

      expect(decoded.id, 'p1');
      expect(decoded.name, 'Custom');
      expect(decoded.tiles.length, 3);
      expect(decoded.tiles[0].actionType, DeckActionType.preset);
      expect(decoded.tiles[0].presetId, 'preset_42');
      expect(decoded.tiles[1].actionType, DeckActionType.shortcut);
      expect(decoded.tiles[1].modifier, 0x08);
      expect(decoded.tiles[1].keycode, 0x0F);
      expect(decoded.tiles[2].actionType, DeckActionType.consumer);
      expect(decoded.tiles[2].consumerUsage, 0x00E2);
    });
  });

  group('AppSettings Phase 2 fields', () {
    test('clamps airMouseSensitivity and sets/clears quickTilePresetId', () {
      const s = AppSettings();
      expect(s.airMouseSensitivity, 1.5);
      expect(s.quickTilePresetId, isNull);

      final high = s.copyWith(airMouseSensitivity: 10.0, quickTilePresetId: 'p1');
      expect(high.airMouseSensitivity, 4.0);
      expect(high.quickTilePresetId, 'p1');

      final low = high.copyWith(
        airMouseSensitivity: 0.1,
        clearQuickTilePresetId: true,
      );
      expect(low.airMouseSensitivity, 0.5);
      expect(low.quickTilePresetId, isNull);
    });
  });
}
