enum ProximityState {
  disabled,
  waitingForDongle,
  monitoring,
  armed,
  pendingConfirm,
}

enum ProximityAction {
  none,
  lock,
  unlock,
  promptUnlock,
}

class ProximityConfig {
  const ProximityConfig({
    required this.enabled,
    required this.lockRssi,
    required this.unlockRssi,
    required this.lockDelaySecs,
    required this.unlockDelaySecs,
    required this.autoUnlockEnabled,
    required this.hasUnlockPreset,
    required this.confirmUnlock,
    required this.unlockExpiryMins,
  });

  final bool enabled;
  final int lockRssi;
  final int unlockRssi;
  final int lockDelaySecs;
  final int unlockDelaySecs;
  final bool autoUnlockEnabled;
  final bool hasUnlockPreset;
  final bool confirmUnlock;
  final int unlockExpiryMins;
}

class ProximityEngine {
  static const double _emaAlpha = 0.35;

  ProximityState state = ProximityState.disabled;
  int? lastRawRssi;
  double? smoothedRssi;
  DateTime? belowLockSince;
  DateTime? aboveUnlockSince;
  DateTime? armedAt;
  String? lastEvent;

  void setEnabled(bool enabled) {
    if (!enabled) {
      state = ProximityState.disabled;
      lastRawRssi = null;
      smoothedRssi = null;
      belowLockSince = null;
      aboveUnlockSince = null;
      armedAt = null;
      return;
    }
    if (state == ProximityState.disabled) {
      state = ProximityState.waitingForDongle;
    }
  }

  /// Updates live RSSI readings without running lock/unlock transitions
  /// (used for signal calibration while proximity automation is turned off).
  void ingestCalibrationSample(int rssi) {
    lastRawRssi = rssi;
    final prev = smoothedRssi;
    smoothedRssi =
        prev == null ? rssi.toDouble() : (_emaAlpha * rssi + (1.0 - _emaAlpha) * prev);
  }

  void disarm() {
    if (state == ProximityState.armed || state == ProximityState.pendingConfirm) {
      state = lastRawRssi != null
          ? ProximityState.monitoring
          : ProximityState.waitingForDongle;
      armedAt = null;
      aboveUnlockSince = null;
      belowLockSince = null;
      lastEvent = 'Disarmed manually';
    }
  }

  /// Never locks on disconnect! Preserves armed state across disconnects so
  /// walking back into range and reconnecting still triggers unlock within the
  /// expiry window.
  void onDisconnected() {
    lastRawRssi = null;
    smoothedRssi = null;
    belowLockSince = null;
    aboveUnlockSince = null;
    if (state == ProximityState.monitoring) {
      state = ProximityState.waitingForDongle;
    } else if (state == ProximityState.pendingConfirm) {
      state = ProximityState.armed;
    }
  }

  ProximityAction ingestSample({
    required int rssi,
    required DateTime now,
    required ProximityConfig config,
  }) {
    if (!config.enabled) {
      state = ProximityState.disabled;
      belowLockSince = null;
      aboveUnlockSince = null;
      return ProximityAction.none;
    }

    ingestCalibrationSample(rssi);
    final avg = smoothedRssi!;

    if (state == ProximityState.waitingForDongle ||
        state == ProximityState.disabled) {
      state = ProximityState.monitoring;
    }

    if (state == ProximityState.monitoring) {
      if (avg <= config.lockRssi) {
        belowLockSince ??= now;
        if (now.difference(belowLockSince!).inMilliseconds >=
            config.lockDelaySecs * 1000) {
          state = ProximityState.armed;
          armedAt = now;
          belowLockSince = null;
          aboveUnlockSince = null;
          lastEvent = 'Locked PC (RSSI ${avg.round()} dBm)';
          return ProximityAction.lock;
        }
      } else {
        belowLockSince = null;
      }
      return ProximityAction.none;
    }

    if (state == ProximityState.armed) {
      if (config.unlockExpiryMins > 0 &&
          armedAt != null &&
          now.difference(armedAt!) > Duration(minutes: config.unlockExpiryMins)) {
        state = ProximityState.monitoring;
        armedAt = null;
        aboveUnlockSince = null;
        lastEvent = 'Auto-unlock window expired';
        return ProximityAction.none;
      }

      if (!config.autoUnlockEnabled || !config.hasUnlockPreset) {
        aboveUnlockSince = null;
        return ProximityAction.none;
      }

      if (avg >= config.unlockRssi) {
        aboveUnlockSince ??= now;
        if (now.difference(aboveUnlockSince!).inMilliseconds >=
            config.unlockDelaySecs * 1000) {
          aboveUnlockSince = null;
          if (config.confirmUnlock) {
            state = ProximityState.pendingConfirm;
            lastEvent = 'Waiting for unlock confirmation';
            return ProximityAction.promptUnlock;
          } else {
            state = ProximityState.monitoring;
            armedAt = null;
            lastEvent = 'Unlocked PC (RSSI ${avg.round()} dBm)';
            return ProximityAction.unlock;
          }
        }
      } else {
        aboveUnlockSince = null;
      }
    }

    return ProximityAction.none;
  }

  ProximityAction onUserConfirmedUnlock() {
    if (state == ProximityState.pendingConfirm || state == ProximityState.armed) {
      state = ProximityState.monitoring;
      armedAt = null;
      aboveUnlockSince = null;
      belowLockSince = null;
      lastEvent = 'Unlocked PC (confirmed)';
      return ProximityAction.unlock;
    }
    return ProximityAction.none;
  }

  void onUserDismissedUnlock() {
    if (state == ProximityState.pendingConfirm) {
      state = ProximityState.monitoring;
      armedAt = null;
      aboveUnlockSince = null;
      lastEvent = 'Unlock dismissed';
    }
  }
}
