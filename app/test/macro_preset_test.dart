import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/models/macro_preset.dart';

void main() {
  group('MacroPreset target serialization', () {
    test('defaults legacy preset JSON without target fields to active', () {
      final preset = MacroPreset.fromJson({
        'id': 'p1',
        'name': 'Legacy Login',
        'iconKey': 'key',
        'showOnWidget': true,
        'steps': [
          {'type': 'text', 'value': 'alice', 'delayMs': 200},
          {'type': 'secret', 'value': 's3cr3t', 'delayMs': 200},
        ],
      });

      expect(preset.targetType, MacroPresetTargetType.active);
      expect(preset.targetId, isNull);
      expect(preset.targetLabel, isNull);

      final out = preset.toJson();
      expect(out.containsKey('targetType'), isFalse);
      expect(out.containsKey('targetId'), isFalse);
      expect(out.containsKey('targetLabel'), isFalse);
    });

    test('round-trips dongle target', () {
      const preset = MacroPreset(
        id: 'p2',
        name: 'Work Dongle',
        targetType: MacroPresetTargetType.dongle,
        targetId: 'ble-addr-1',
        targetLabel: 'Work S3-Zero',
        steps: [MacroStep(type: MacroStepType.key, value: 'enter')],
      );

      final json = preset.toJson();
      expect(json['targetType'], 'dongle');
      expect(json['targetId'], 'ble-addr-1');
      expect(json['targetLabel'], 'Work S3-Zero');

      final restored = MacroPreset.fromJson(json);
      expect(restored.targetType, MacroPresetTargetType.dongle);
      expect(restored.targetId, 'ble-addr-1');
      expect(restored.targetLabel, 'Work S3-Zero');
    });

    test('round-trips link_device target and clearTarget resets it', () {
      const preset = MacroPreset(
        id: 'p3',
        name: 'Home PC Unlock',
        targetType: MacroPresetTargetType.linkDevice,
        targetId: 'dev-uuid-123',
        targetLabel: 'Desktop Linux',
        steps: [MacroStep(type: MacroStepType.secret, value: 'hunter2')],
      );

      final restored = MacroPreset.fromJson(preset.toJson());
      expect(restored.targetType, MacroPresetTargetType.linkDevice);
      expect(restored.targetId, 'dev-uuid-123');
      expect(restored.targetLabel, 'Desktop Linux');

      final cleared = restored.copyWith(clearTarget: true);
      expect(cleared.targetType, MacroPresetTargetType.active);
      expect(cleared.targetId, isNull);
      expect(cleared.targetLabel, isNull);
    });

    test('toWidgetMetadataJson excludes steps and secrets', () {
      const preset = MacroPreset(
        id: 'p4',
        name: 'Secret Preset',
        targetType: MacroPresetTargetType.linkDevice,
        targetId: 'dev-1',
        targetLabel: 'Laptop',
        steps: [
          MacroStep(type: MacroStepType.text, value: 'my-username'),
          MacroStep(type: MacroStepType.secret, value: 'super-secret-pass'),
        ],
      );

      final meta = preset.toWidgetMetadataJson();
      expect(meta['id'], 'p4');
      expect(meta['name'], 'Secret Preset');
      expect(meta.containsKey('steps'), isFalse);
      expect(meta.values.join(' '), isNot(contains('my-username')));
      expect(meta.values.join(' '), isNot(contains('super-secret-pass')));
    });
  });
}
