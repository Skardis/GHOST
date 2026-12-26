import 'package:flutter/material.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../services/proximity_engine.dart';
import '../state/app_controller.dart';
import 'presets_screen.dart';

class ProximityScreen extends StatefulWidget {
  const ProximityScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<ProximityScreen> createState() => _ProximityScreenState();
}

class _ProximityScreenState extends State<ProximityScreen> {
  @override
  void initState() {
    super.initState();
    widget.controller.setProximityCalibrationActive(true);
  }

  @override
  void dispose() {
    widget.controller.setProximityCalibrationActive(false);
    super.dispose();
  }

  String _statusLabel(ProximityState st) => switch (st) {
        ProximityState.disabled => 'Off',
        ProximityState.waitingForDongle => 'Waiting for dongle',
        ProximityState.monitoring => 'Monitoring',
        ProximityState.armed => 'Armed (Locked)',
        ProximityState.pendingConfirm => 'Confirm Unlock',
      };

  Color _statusColor(ProximityState st) => switch (st) {
        ProximityState.disabled => GhostColors.textSecondary,
        ProximityState.waitingForDongle => GhostColors.textSecondary,
        ProximityState.monitoring => GhostColors.ready,
        ProximityState.armed => GhostColors.warning,
        ProximityState.pendingConfirm => GhostColors.warning,
      };

  double _rssiToFraction(double rssi) {
    // Map -100 dBm -> 0.0, -35 dBm -> 1.0
    return ((rssi + 100.0) / 65.0).clamp(0.0, 1.0);
  }

  Future<void> _testLock() async {
    try {
      await widget.controller.triggerManualProximityLock();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Lock action sent.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Lock failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final s = ctrl.settings;
        final paired = ctrl.pairedDevices;
        final presets = ctrl.presets;
        final st = ctrl.proximityState;
        final rawRssi = ctrl.proximityRawRssi;
        final avgRssi = ctrl.proximitySmoothedRssi;
        final lastEvent = ctrl.proximityLastEvent;
        final targetId = ctrl.proximityTargetDeviceId;

        final validLockValues = <String>{
          'win_l',
          'mac_lock',
          'linux_super_l',
          ...presets.map((p) => 'preset:${p.id}'),
        };
        final selectedLockAction = validLockValues.contains(s.proximityLockAction)
            ? s.proximityLockAction
            : 'win_l';

        final hasValidUnlockPreset = s.proximityUnlockPresetId != null &&
            presets.any((p) => p.id == s.proximityUnlockPresetId);
        final selectedUnlockPresetId =
            hasValidUnlockPreset ? s.proximityUnlockPresetId : null;

        final expiryOptions = const [15, 30, 60, 120, 0];
        final selectedExpiry = expiryOptions.contains(s.proximityUnlockExpiryMins)
            ? s.proximityUnlockExpiryMins
            : 30;

        return Scaffold(
          appBar: AppBar(
            title: Text(context.l10n.t('proximity_title')),
          ),
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 12),
                decoration: BoxDecoration(
                  color: GhostColors.warning.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: GhostColors.warning.withValues(alpha: 0.45),
                  ),
                ),
                child: const Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.science_outlined,
                      size: 18,
                      color: GhostColors.warning,
                    ),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Experimental: BLE RSSI varies by PC placement and pocket orientation, and wake-to-password delay depends on your OS. Tune thresholds carefully before relying on auto-unlock.',
                        style: TextStyle(
                          fontSize: 12,
                          color: GhostColors.warning,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              // Master Enable Switch
              Card(
                child: SwitchListTile(
                  title: const Text(
                    'Enable Proximity Auto-Lock',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                  subtitle: const Text(
                    'Off by default. On Android, shows a quiet status notification so signal monitoring keeps working in your pocket.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  value: s.proximityEnabled,
                  onChanged: paired.isEmpty
                      ? null
                      : (v) => ctrl.updateSettings(
                            s.copyWith(proximityEnabled: v),
                          ),
                ),
              ),
              if (paired.isEmpty) ...[
                const SizedBox(height: 12),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(14),
                    child: Text(
                      'Pair a GHOST Dongle first to calibrate signal strength and enable Proximity Auto-Lock.',
                      style: TextStyle(
                        fontSize: 12,
                        color: GhostColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
              if (paired.length > 1) ...[
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: targetId,
                  decoration: const InputDecoration(
                    labelText: 'Monitored Dongle',
                  ),
                  items: paired
                      .map(
                        (d) => DropdownMenuItem(
                          value: d.id,
                          child: Text(d.displayName),
                        ),
                      )
                      .toList(),
                  onChanged: (v) {
                    if (v == null) return;
                    ctrl.updateSettings(s.copyWith(proximityDeviceId: v));
                  },
                ),
              ],
              const SizedBox(height: 16),
              // Live Signal & Calibration Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(Icons.radar_rounded, size: 18),
                          const SizedBox(width: 8),
                          const Text(
                            'Signal & Calibration',
                            style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const Spacer(),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: _statusColor(st).withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: _statusColor(st).withValues(alpha: 0.45),
                              ),
                            ),
                            child: Text(
                              _statusLabel(st),
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _statusColor(st),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Text(
                            avgRssi != null
                                ? '${avgRssi.round()} dBm'
                                : '-- dBm',
                            style: const TextStyle(
                              fontSize: 28,
                              fontWeight: FontWeight.w700,
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            rawRssi != null
                                ? 'raw $rawRssi dBm'
                                : 'connect dongle for live reading',
                            style: const TextStyle(
                              fontSize: 12,
                              color: GhostColors.textSecondary,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _RssiMeter(
                        currentFraction:
                            avgRssi != null ? _rssiToFraction(avgRssi) : null,
                        lockFraction: _rssiToFraction(s.proximityLockRssi.toDouble()),
                        unlockFraction:
                            _rssiToFraction(s.proximityUnlockRssi.toDouble()),
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Lock ≤ ${s.proximityLockRssi} dBm',
                            style: const TextStyle(
                              fontSize: 11,
                              color: GhostColors.danger,
                            ),
                          ),
                          Text(
                            'Unlock ≥ ${s.proximityUnlockRssi} dBm',
                            style: const TextStyle(
                              fontSize: 11,
                              color: GhostColors.ready,
                            ),
                          ),
                        ],
                      ),
                      if (lastEvent != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Last event: $lastEvent',
                          style: const TextStyle(
                            fontSize: 11,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                      ],
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton(
                              onPressed: avgRssi == null
                                  ? null
                                  : () {
                                      final val = avgRssi.round().clamp(-95, -55);
                                      ctrl.updateSettings(
                                        s.copyWith(proximityLockRssi: val),
                                      );
                                    },
                              child: const Text(
                                'Set as Lock (X)',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: OutlinedButton(
                              onPressed: avgRssi == null
                                  ? null
                                  : () {
                                      final val = avgRssi.round().clamp(-85, -35);
                                      ctrl.updateSettings(
                                        s.copyWith(proximityUnlockRssi: val),
                                      );
                                    },
                              child: const Text(
                                'Set as Unlock (Y)',
                                style: TextStyle(fontSize: 12),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      _SliderRow(
                        label: 'Lock threshold (X)',
                        valueLabel: '${s.proximityLockRssi} dBm',
                        value: s.proximityLockRssi.toDouble(),
                        min: -95,
                        max: -55,
                        divisions: 40,
                        onChanged: (v) => ctrl.updateSettings(
                          s.copyWith(proximityLockRssi: v.round()),
                        ),
                      ),
                      _SliderRow(
                        label: 'Unlock threshold (Y)',
                        valueLabel: '${s.proximityUnlockRssi} dBm',
                        value: s.proximityUnlockRssi.toDouble(),
                        min: -85,
                        max: -35,
                        divisions: 50,
                        onChanged: (v) => ctrl.updateSettings(
                          s.copyWith(proximityUnlockRssi: v.round()),
                        ),
                      ),
                      _SliderRow(
                        label: 'Lock delay (debounce)',
                        valueLabel: '${s.proximityLockDelaySecs} s',
                        value: s.proximityLockDelaySecs.toDouble(),
                        min: 2,
                        max: 20,
                        divisions: 18,
                        onChanged: (v) => ctrl.updateSettings(
                          s.copyWith(proximityLockDelaySecs: v.round()),
                        ),
                      ),
                      _SliderRow(
                        label: 'Unlock delay (debounce)',
                        valueLabel: '${s.proximityUnlockDelaySecs} s',
                        value: s.proximityUnlockDelaySecs.toDouble(),
                        min: 1,
                        max: 10,
                        divisions: 9,
                        onChanged: (v) => ctrl.updateSettings(
                          s.copyWith(proximityUnlockDelaySecs: v.round()),
                        ),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          OutlinedButton.icon(
                            onPressed: paired.isEmpty ? null : _testLock,
                            icon: const Icon(Icons.lock_outline_rounded, size: 16),
                            label: const Text('Test Lock'),
                          ),
                          const SizedBox(width: 8),
                          if (st == ProximityState.armed ||
                              st == ProximityState.pendingConfirm)
                            TextButton(
                              onPressed: ctrl.disarmProximity,
                              child: const Text('Disarm'),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // Lock Action Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Lock Action',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 6),
                      const Text(
                        'Disconnecting Bluetooth never locks your PC — only a sustained drop below X triggers lock.',
                        style: TextStyle(
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<String>(
                        initialValue: selectedLockAction,
                        decoration: const InputDecoration(
                          labelText: 'Action when walking away',
                        ),
                        items: [
                          const DropdownMenuItem(
                            value: 'win_l',
                            child: Text('Windows (Win+L)'),
                          ),
                          const DropdownMenuItem(
                            value: 'mac_lock',
                            child: Text('macOS (Ctrl+Cmd+Q)'),
                          ),
                          const DropdownMenuItem(
                            value: 'linux_super_l',
                            child: Text('Linux (Super+L)'),
                          ),
                          ...presets.map(
                            (p) => DropdownMenuItem(
                              value: 'preset:${p.id}',
                              child: Text('Preset: ${p.name}'),
                            ),
                          ),
                        ],
                        onChanged: (v) {
                          if (v == null) return;
                          ctrl.updateSettings(
                            s.copyWith(proximityLockAction: v),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              // Auto-Unlock Card
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text(
                          'Auto-unlock when returning',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: const Text(
                          'Only runs if Proximity Lock itself locked your PC first.',
                          style: TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        value: s.proximityAutoUnlock,
                        onChanged: (v) => ctrl.updateSettings(
                          s.copyWith(proximityAutoUnlock: v),
                        ),
                      ),
                      if (s.proximityAutoUnlock) ...[
                        const Divider(height: 20),
                        if (presets.isEmpty)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.add_circle_outline_rounded),
                            title: const Text('Create an unlock preset first'),
                            subtitle: const Text(
                              'e.g. Password → Enter',
                              style: TextStyle(
                                fontSize: 12,
                                color: GhostColors.textSecondary,
                              ),
                            ),
                            trailing: const Icon(Icons.chevron_right_rounded),
                            onTap: () => Navigator.of(context).push(
                              MaterialPageRoute<void>(
                                builder: (_) => PresetsScreen(controller: ctrl),
                              ),
                            ),
                          )
                        else
                          DropdownButtonFormField<String?>(
                            initialValue: selectedUnlockPresetId,
                            decoration: const InputDecoration(
                              labelText: 'Unlock Preset (Z)',
                            ),
                            items: [
                              const DropdownMenuItem<String?>(
                                value: null,
                                child: Text('None'),
                              ),
                              ...presets.map(
                                (p) => DropdownMenuItem<String?>(
                                  value: p.id,
                                  child: Text(p.name),
                                ),
                              ),
                            ],
                            onChanged: (v) {
                              if (v == null) {
                                ctrl.updateSettings(
                                  s.copyWith(clearProximityUnlockPresetId: true),
                                );
                              } else {
                                ctrl.updateSettings(
                                  s.copyWith(proximityUnlockPresetId: v),
                                );
                              }
                            },
                          ),
                        const SizedBox(height: 14),
                        const Text(
                          'Unlock Mode',
                          style: TextStyle(
                            fontSize: 12,
                            color: GhostColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        SizedBox(
                          width: double.infinity,
                          child: SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment<bool>(
                                value: true,
                                icon: Icon(Icons.notifications_active_outlined, size: 16),
                                label: Text('Confirm'),
                              ),
                              ButtonSegment<bool>(
                                value: false,
                                icon: Icon(Icons.bolt_rounded, size: 16),
                                label: Text('Automatic'),
                              ),
                            ],
                            selected: {s.proximityUnlockConfirm},
                            onSelectionChanged: (sel) => ctrl.updateSettings(
                              s.copyWith(proximityUnlockConfirm: sel.first),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                        DropdownButtonFormField<int>(
                          initialValue: selectedExpiry,
                          decoration: const InputDecoration(
                            labelText: 'Unlock window expiry',
                          ),
                          items: const [
                            DropdownMenuItem(value: 15, child: Text('15 minutes')),
                            DropdownMenuItem(value: 30, child: Text('30 minutes')),
                            DropdownMenuItem(value: 60, child: Text('60 minutes')),
                            DropdownMenuItem(value: 120, child: Text('2 hours')),
                            DropdownMenuItem(value: 0, child: Text('No limit')),
                          ],
                          onChanged: (v) {
                            if (v == null) return;
                            ctrl.updateSettings(
                              s.copyWith(proximityUnlockExpiryMins: v),
                            );
                          },
                        ),
                        const SizedBox(height: 8),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Wake PC (Space) before unlock preset'),
                          value: s.proximityWakeBeforeUnlock,
                          onChanged: (v) => ctrl.updateSettings(
                            s.copyWith(proximityWakeBeforeUnlock: v),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        );
      },
    );
  }
}

class _RssiMeter extends StatelessWidget {
  const _RssiMeter({
    required this.currentFraction,
    required this.lockFraction,
    required this.unlockFraction,
  });

  final double? currentFraction;
  final double lockFraction;
  final double unlockFraction;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 18,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final currentColor = currentFraction == null
              ? GhostColors.surfaceHigh
              : currentFraction! <= lockFraction
                  ? GhostColors.danger
                  : currentFraction! >= unlockFraction
                      ? GhostColors.ready
                      : GhostColors.warning;
          return Stack(
            alignment: Alignment.centerLeft,
            children: [
              Container(
                height: 8,
                decoration: BoxDecoration(
                  color: GhostColors.surfaceHigh,
                  borderRadius: BorderRadius.circular(999),
                ),
              ),
              if (currentFraction != null)
                Container(
                  height: 8,
                  width: (w * currentFraction!).clamp(4.0, w),
                  decoration: BoxDecoration(
                    color: currentColor,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
              Positioned(
                left: (w * lockFraction - 1.5).clamp(0.0, w - 3),
                child: Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: GhostColors.danger,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Positioned(
                left: (w * unlockFraction - 1.5).clamp(0.0, w - 3),
                child: Container(
                  width: 3,
                  height: 16,
                  decoration: BoxDecoration(
                    color: GhostColors.ready,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: GhostColors.textSecondary,
              ),
            ),
            Text(
              valueLabel,
              style: const TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
