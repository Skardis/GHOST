import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/hid/keymap.dart';
import 'package:ghost_app/models/app_settings.dart';
import 'package:ghost_app/models/ghost_device.dart';
import 'package:ghost_app/models/led_config.dart';
import 'package:ghost_app/models/macro_preset.dart';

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

  group('AppSettings', () {
    test('Clamps pointer and jiggler settings safely', () {
      const base = AppSettings();
      expect(base.pointerMode, 'touchpad');
      expect(base.touchpadSensitivity, 1.6);
      expect(base.kineticScroll, true);
      expect(base.mouseSmoothing, true);
      expect(base.highRateBleMouse, true);
      expect(base.touchpadReportIntervalMs, 8);
      expect(base.jigglerIntervalSecs, 30);

      final updated = base.copyWith(
        touchpadSensitivity: 9.0,
        scrollSensitivity: 0.1,
        naturalScroll: false,
        kineticScroll: false,
        mouseSmoothing: false,
        highRateBleMouse: false,
        touchpadReportIntervalMs: 12,
        jigglerIntervalSecs: 2,
        pointerMode: 'mouse',
      );
      expect(updated.touchpadSensitivity, 4.0);
      expect(updated.scrollSensitivity, 0.3);
      expect(updated.naturalScroll, false);
      expect(updated.kineticScroll, false);
      expect(updated.mouseSmoothing, false);
      expect(updated.highRateBleMouse, false);
      expect(updated.touchpadReportIntervalMs, 12);
      expect(updated.jigglerIntervalSecs, 5);
      expect(updated.pointerMode, 'mouse');

      expect(base.copyWith(touchpadReportIntervalMs: 25).touchpadReportIntervalMs, 20);
      expect(base.copyWith(touchpadReportIntervalMs: 3).touchpadReportIntervalMs, 8);
      expect(base.copyWith(pointerMode: 'hybrid').pointerMode, 'hybrid');
      expect(AppSettings.normalizePointerMode('hybrid'), 'hybrid');
      expect(AppSettings.normalizePointerMode('invalid'), 'touchpad');
    });

    test('Proximity defaults are OFF and enforce clamping and hysteresis', () {
      const base = AppSettings();
      expect(base.experimentalFeaturesEnabled, false);
      expect(base.proximityEnabled, false);
      expect(base.proximityAutoUnlock, false);
      expect(base.proximityUnlockConfirm, true);
      expect(base.proximityLockRssi, -80);
      expect(base.proximityUnlockRssi, -62);
      expect(base.proximityLockAction, 'win_l');

      final expOn = base.copyWith(
        experimentalFeaturesEnabled: true,
        proximityEnabled: true,
      );
      expect(expOn.experimentalFeaturesEnabled, true);
      expect(expOn.proximityEnabled, true);

      final expOff = expOn.copyWith(experimentalFeaturesEnabled: false);
      expect(expOff.experimentalFeaturesEnabled, false);
      expect(expOff.proximityEnabled, false);

      final clamped = base.copyWith(
        proximityLockRssi: -70,
        proximityUnlockRssi: -68, // Too close: must enforce >= lock + 8
        proximityLockDelaySecs: 0,
        proximityUnlockDelaySecs: 99,
        proximityLockAction: 'invalid_action',
        proximityUnlockExpiryMins: 999,
      );
      expect(clamped.proximityLockRssi, -70);
      expect(clamped.proximityUnlockRssi, -62);
      expect(clamped.proximityLockDelaySecs, 2);
      expect(clamped.proximityUnlockDelaySecs, 10);
      expect(clamped.proximityLockAction, 'win_l');
      expect(clamped.proximityUnlockExpiryMins, 240);

      final presetAction = base.copyWith(
        proximityDeviceId: 'AA:BB',
        proximityUnlockPresetId: 'p1',
        proximityLockAction: 'preset:lock1',
      );
      expect(presetAction.proximityDeviceId, 'AA:BB');
      expect(presetAction.proximityUnlockPresetId, 'p1');
      expect(presetAction.proximityLockAction, 'preset:lock1');

      final cleared = presetAction.copyWith(
        clearProximityDeviceId: true,
        clearProximityUnlockPresetId: true,
      );
      expect(cleared.proximityDeviceId, isNull);
      expect(cleared.proximityUnlockPresetId, isNull);
    });
  });

  group('MacroPreset', () {
    test('Roundtrips JSON and strips secrets from widget metadata', () {
      const preset = MacroPreset(
        id: 'school-1',
        name: 'School PC',
        iconKey: 'school',
        layoutId: 'cz_qwertz',
        showOnWidget: true,
        steps: [
          MacroStep(type: MacroStepType.text, value: 'student123'),
          MacroStep(type: MacroStepType.key, value: 'tab'),
          MacroStep(type: MacroStepType.delay, delayMs: 250),
          MacroStep(type: MacroStepType.secret, value: 'MySuperSecret!'),
          MacroStep(type: MacroStepType.key, value: 'enter'),
        ],
      );

      final parsed = MacroPreset.fromJson(preset.toJson());
      expect(parsed.id, 'school-1');
      expect(parsed.name, 'School PC');
      expect(parsed.iconKey, 'school');
      expect(parsed.layoutId, 'cz_qwertz');
      expect(parsed.steps.length, 5);
      expect(parsed.steps[3].value, 'MySuperSecret!');

      final widgetJson = preset.toWidgetMetadataJson();
      final serializedWidget = widgetJson.toString();
      expect(widgetJson['id'], 'school-1');
      expect(widgetJson['name'], 'School PC');
      expect(widgetJson['summary'], 'Text · ⇥ · 250ms · Pass · ↵');
      expect(serializedWidget.contains('student123'), isFalse);
      expect(serializedWidget.contains('MySuperSecret!'), isFalse);
    });

    test('Encodes login, secret-only, chunked delays, and Win+L cleanly', () {
      const preset = MacroPreset(
        id: 'macro-2',
        name: 'Full Sequence',
        steps: [
          MacroStep(type: MacroStepType.text, value: 'ab'),
          MacroStep(type: MacroStepType.key, value: 'tab'),
          MacroStep(type: MacroStepType.delay, delayMs: 3000),
          MacroStep(type: MacroStepType.secret, value: 'Z'),
          MacroStep(type: MacroStepType.key, value: 'win_l'),
        ],
      );

      final encoded = preset.encode(BuiltInLayouts.usQwerty);
      expect(encoded.hasUnmappable, isFalse);
      expect(
        encoded.keystrokes,
        [
          const HidKeystroke(0x00, 0x04), // 'a'
          const HidKeystroke(0x00, 0x05), // 'b'
          HidKeymap.tab,
          HidKeystroke.pauseMs(2550),
          HidKeystroke.pauseMs(450),
          const HidKeystroke(0x02, 0x1D), // 'Z'
          const HidKeystroke(0x08, 0x0F), // Win+L
        ],
      );
    });
  });
}
