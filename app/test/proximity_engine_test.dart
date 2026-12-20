import 'package:flutter_test/flutter_test.dart';
import 'package:ghost_app/services/proximity_engine.dart';

void main() {
  ProximityConfig makeConfig({
    bool enabled = true,
    int lockRssi = -80,
    int unlockRssi = -62,
    int lockDelaySecs = 5,
    int unlockDelaySecs = 2,
    bool autoUnlockEnabled = true,
    bool hasUnlockPreset = true,
    bool confirmUnlock = true,
    int unlockExpiryMins = 30,
  }) {
    return ProximityConfig(
      enabled: enabled,
      lockRssi: lockRssi,
      unlockRssi: unlockRssi,
      lockDelaySecs: lockDelaySecs,
      unlockDelaySecs: unlockDelaySecs,
      autoUnlockEnabled: autoUnlockEnabled,
      hasUnlockPreset: hasUnlockPreset,
      confirmUnlock: confirmUnlock,
      unlockExpiryMins: unlockExpiryMins,
    );
  }

  group('ProximityEngine', () {
    test('Starts disabled and does nothing when disabled', () {
      final engine = ProximityEngine();
      expect(engine.state, ProximityState.disabled);
      final action = engine.ingestSample(
        rssi: -95,
        now: DateTime(2026, 1, 1, 10, 0, 0),
        config: makeConfig(enabled: false),
      );
      expect(action, ProximityAction.none);
      expect(engine.state, ProximityState.disabled);
    });

    test('Debounces brief dip below lock threshold without locking', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig(lockDelaySecs: 5);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      expect(engine.ingestSample(rssi: -85, now: t0, config: cfg), ProximityAction.none);
      expect(
        engine.ingestSample(rssi: -85, now: t0.add(const Duration(seconds: 3)), config: cfg),
        ProximityAction.none,
      );
      // Recover before delay expires
      expect(
        engine.ingestSample(rssi: -50, now: t0.add(const Duration(seconds: 4)), config: cfg),
        ProximityAction.none,
      );
      expect(engine.state, ProximityState.monitoring);
    });

    test('Locks after sustained weak RSSI and enters armed state', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig(lockDelaySecs: 5);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      expect(engine.ingestSample(rssi: -86, now: t0, config: cfg), ProximityAction.none);
      expect(
        engine.ingestSample(rssi: -86, now: t0.add(const Duration(seconds: 4)), config: cfg),
        ProximityAction.none,
      );
      final lockAction = engine.ingestSample(
        rssi: -86,
        now: t0.add(const Duration(seconds: 5)),
        config: cfg,
      );
      expect(lockAction, ProximityAction.lock);
      expect(engine.state, ProximityState.armed);
    });

    test('Never locks when BLE disconnects during monitoring', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig();
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      engine.ingestSample(rssi: -55, now: t0, config: cfg);
      expect(engine.state, ProximityState.monitoring);
      engine.onDisconnected();
      expect(engine.state, ProximityState.waitingForDongle);
      expect(engine.lastRawRssi, isNull);
    });

    test('Does not unlock when not previously armed by proximity lock', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig(confirmUnlock: false);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      expect(engine.ingestSample(rssi: -45, now: t0, config: cfg), ProximityAction.none);
      expect(
        engine.ingestSample(rssi: -45, now: t0.add(const Duration(seconds: 5)), config: cfg),
        ProximityAction.none,
      );
      expect(engine.state, ProximityState.monitoring);
    });

    test('Preserves armed state across disconnect and triggers confirm/auto unlock on return', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      // Walk away -> Lock
      final confirmCfg = makeConfig(confirmUnlock: true, lockDelaySecs: 5, unlockDelaySecs: 2);
      engine.ingestSample(rssi: -88, now: t0, config: confirmCfg);
      expect(
        engine.ingestSample(rssi: -88, now: t0.add(const Duration(seconds: 5)), config: confirmCfg),
        ProximityAction.lock,
      );
      expect(engine.state, ProximityState.armed);

      // Out of range -> Disconnect keeps armed state
      engine.onDisconnected();
      expect(engine.state, ProximityState.armed);

      // Walk back -> Reconnect -> Confirm prompt
      final tReturn = t0.add(const Duration(minutes: 5));
      expect(
        engine.ingestSample(rssi: -52, now: tReturn, config: confirmCfg),
        ProximityAction.none,
      );
      expect(
        engine.ingestSample(rssi: -52, now: tReturn.add(const Duration(seconds: 2)), config: confirmCfg),
        ProximityAction.promptUnlock,
      );
      expect(engine.state, ProximityState.pendingConfirm);
      expect(engine.onUserConfirmedUnlock(), ProximityAction.unlock);
      expect(engine.state, ProximityState.monitoring);

      // Hands-free mode (separate disconnect/reconnect resets EMA cleanly)
      engine.onDisconnected();
      final autoCfg = makeConfig(confirmUnlock: false, lockDelaySecs: 5, unlockDelaySecs: 2);
      final t2 = tReturn.add(const Duration(minutes: 10));
      engine.ingestSample(rssi: -88, now: t2, config: autoCfg);
      expect(
        engine.ingestSample(rssi: -88, now: t2.add(const Duration(seconds: 5)), config: autoCfg),
        ProximityAction.lock,
      );
      engine.onDisconnected();
      engine.ingestSample(rssi: -50, now: t2.add(const Duration(seconds: 30)), config: autoCfg);
      expect(
        engine.ingestSample(rssi: -50, now: t2.add(const Duration(seconds: 32)), config: autoCfg),
        ProximityAction.unlock,
      );
      expect(engine.state, ProximityState.monitoring);
    });

    test('Expires auto-unlock window after configured minutes', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig(unlockExpiryMins: 15, confirmUnlock: false);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      engine.ingestSample(rssi: -90, now: t0, config: cfg);
      expect(
        engine.ingestSample(rssi: -90, now: t0.add(const Duration(seconds: 5)), config: cfg),
        ProximityAction.lock,
      );
      expect(engine.state, ProximityState.armed);

      final tExpired = t0.add(const Duration(minutes: 16));
      expect(
        engine.ingestSample(rssi: -45, now: tExpired, config: cfg),
        ProximityAction.none,
      );
      expect(engine.state, ProximityState.monitoring);
    });

    test('User dismiss returns pendingConfirm to monitoring', () {
      final engine = ProximityEngine();
      engine.setEnabled(true);
      final cfg = makeConfig(confirmUnlock: true, lockDelaySecs: 5, unlockDelaySecs: 2);
      final t0 = DateTime(2026, 1, 1, 10, 0, 0);

      engine.ingestSample(rssi: -90, now: t0, config: cfg);
      engine.ingestSample(rssi: -90, now: t0.add(const Duration(seconds: 5)), config: cfg);
      engine.onDisconnected();
      engine.ingestSample(rssi: -50, now: t0.add(const Duration(seconds: 10)), config: cfg);
      expect(
        engine.ingestSample(rssi: -50, now: t0.add(const Duration(seconds: 12)), config: cfg),
        ProximityAction.promptUnlock,
      );

      engine.onUserDismissedUnlock();
      expect(engine.state, ProximityState.monitoring);
    });
  });
}
