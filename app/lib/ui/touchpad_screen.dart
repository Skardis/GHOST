import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../state/app_controller.dart';

class TouchpadScreen extends StatefulWidget {
  const TouchpadScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<TouchpadScreen> createState() => _TouchpadScreenState();
}

class _TouchpadScreenState extends State<TouchpadScreen> {
  final Map<int, Offset> _pointers = {};
  final Map<int, Offset> _downPositions = {};
  final Map<int, double> _maxTravel = {};

  DateTime? _gestureStart;
  DateTime? _lastSingleTapAt;
  DateTime? _threeFingerReleasedAt;
  int _maxFingerCount = 0;

  bool _gesturesEnabled(String mode) => mode != 'mouse';

  bool _doubleTapDragPending = false;
  bool _doubleTapDragActive = false;

  double _threeFingerDx = 0;
  double _threeFingerDy = 0;
  bool _threeFingerFired = false;

  bool _mouseLeftDown = false;
  bool _mouseRightDown = false;

  double _accumDx = 0;
  double _accumDy = 0;
  double _accumWheel = 0;
  double _accumPan = 0;
  Timer? _flushTimer;
  bool _flushInFlight = false;
  DateTime? _lastFlushAt;

  Timer? _momentumTimer;
  double _scrollVelY = 0;
  double _scrollVelX = 0;
  DateTime? _lastScrollAt;
  bool _hadTwoFingerScroll = false;

  bool _jigglerBusy = false;
  bool _connecting = false;

  @override
  void dispose() {
    _flushTimer?.cancel();
    _momentumTimer?.cancel();
    super.dispose();
  }

  void _stopMomentum() {
    _momentumTimer?.cancel();
    _momentumTimer = null;
    _scrollVelY = 0;
    _scrollVelX = 0;
  }

  void _startMomentum({required bool hiRes}) {
    _momentumTimer?.cancel();
    final minVel = hiRes ? 0.35 : 0.15;
    _momentumTimer = Timer.periodic(const Duration(milliseconds: 16), (timer) {
      if (!mounted || !_hasConnectedTarget || _pointers.isNotEmpty) {
        _stopMomentum();
        return;
      }
      _scrollVelY *= 0.88;
      _scrollVelX *= 0.88;
      if (_scrollVelY.abs() < minVel && _scrollVelX.abs() < minVel) {
        _stopMomentum();
        return;
      }
      _accumWheel += _scrollVelY;
      _accumPan += _scrollVelX;
      _scheduleFlush();
    });
  }

  int get _currentButtons {
    var mask = 0;
    if (_mouseLeftDown || _doubleTapDragActive) mask |= 0x01;
    if (_mouseRightDown) mask |= 0x02;
    return mask;
  }

  bool get _hasConnectedTarget {
    final ids = widget.controller.selectedTargetIds;
    return ids.any(widget.controller.ble.authenticatedIds.contains);
  }

  void _scheduleFlush() {
    if (_flushInFlight || (_flushTimer?.isActive ?? false)) return;
    final intervalMs = widget.controller.settings.touchpadReportIntervalMs;
    final elapsed = _lastFlushAt == null
        ? intervalMs
        : DateTime.now().difference(_lastFlushAt!).inMilliseconds;
    if (elapsed >= intervalMs) {
      unawaited(_flushDeltas());
    } else {
      _flushTimer = Timer(
        Duration(milliseconds: intervalMs - elapsed),
        _flushDeltas,
      );
    }
  }

  Future<void> _flushDeltas() async {
    _flushTimer?.cancel();
    if (_flushInFlight) return;
    if (!mounted || !_hasConnectedTarget) {
      _accumDx = 0;
      _accumDy = 0;
      _accumWheel = 0;
      _accumPan = 0;
      return;
    }

    final dx = _accumDx.truncate().clamp(-127, 127);
    final dy = _accumDy.truncate().clamp(-127, 127);
    final wheel = _accumWheel.truncate().clamp(-127, 127);
    final pan = _accumPan.truncate().clamp(-127, 127);

    _accumDx -= dx;
    _accumDy -= dy;
    _accumWheel -= wheel;
    _accumPan -= pan;

    if (dx == 0 && dy == 0 && wheel == 0 && pan == 0) return;

    _flushInFlight = true;
    _lastFlushAt = DateTime.now();
    try {
      await widget.controller.sendMouseReport(
        buttons: _currentButtons,
        dx: dx,
        dy: dy,
        wheel: wheel,
        pan: pan,
      );
    } finally {
      _flushInFlight = false;
    }

    if (mounted &&
        (_accumDx.abs() >= 1 ||
            _accumDy.abs() >= 1 ||
            _accumWheel.abs() >= 1 ||
            _accumPan.abs() >= 1)) {
      _scheduleFlush();
    }
  }

  ({int dx, int dy}) _takePendingMoveDeltas() {
    final dx = _accumDx.truncate().clamp(-127, 127);
    final dy = _accumDy.truncate().clamp(-127, 127);
    _accumDx -= dx;
    _accumDy -= dy;
    return (dx: dx, dy: dy);
  }

  Future<void> _sendButtonState() async {
    if (!_hasConnectedTarget) return;
    final pending = _takePendingMoveDeltas();
    await widget.controller.sendMouseReport(
      buttons: _currentButtons,
      dx: pending.dx,
      dy: pending.dy,
    );
  }

  Future<void> _sendClick(int buttonBit) async {
    if (!_hasConnectedTarget) return;
    HapticFeedback.selectionClick();
    final pending = _takePendingMoveDeltas();
    await widget.controller.sendMouseReport(
      buttons: _currentButtons | buttonBit,
      dx: pending.dx,
      dy: pending.dy,
    );
    await Future<void>.delayed(const Duration(milliseconds: 25));
    await widget.controller.sendMouseReport(buttons: _currentButtons);
  }

  void _onPointerDown(PointerDownEvent e) {
    _stopMomentum();
    final now = DateTime.now();
    if (_pointers.isEmpty) {
      _gestureStart = now;
      _maxFingerCount = 0;
      _hadTwoFingerScroll = false;
      _lastScrollAt = null;
      _downPositions.clear();
      _maxTravel.clear();

      if (_gesturesEnabled(widget.controller.settings.pointerMode) &&
          _lastSingleTapAt != null &&
          now.difference(_lastSingleTapAt!).inMilliseconds <= 260) {
        _doubleTapDragPending = true;
      } else {
        _doubleTapDragPending = false;
      }
      _doubleTapDragActive = false;
    } else {
      _doubleTapDragPending = false;
    }

    _pointers[e.pointer] = e.localPosition;
    _downPositions[e.pointer] = e.localPosition;
    _maxTravel[e.pointer] = 0;
    if (_pointers.length > _maxFingerCount) {
      _maxFingerCount = _pointers.length;
    }
    if (_pointers.length == 3) {
      _threeFingerReleasedAt = null;
      _threeFingerDx = 0;
      _threeFingerDy = 0;
      _threeFingerFired = false;
    }
  }

  void _onPointerMove(PointerMoveEvent e) {
    final prev = _pointers[e.pointer];
    if (prev == null) return;

    final delta = e.localPosition - prev;
    _pointers[e.pointer] = e.localPosition;

    final start = _downPositions[e.pointer] ?? e.localPosition;
    final dist = (e.localPosition - start).distance;
    if (dist > (_maxTravel[e.pointer] ?? 0)) {
      _maxTravel[e.pointer] = dist;
    }

    if (!_hasConnectedTarget) return;

    final s = widget.controller.settings;
    final gesturesOn = _gesturesEnabled(s.pointerMode);
    final pointerCount = _pointers.length;
    final inThreeFingerCooldown = _threeFingerReleasedAt != null &&
        DateTime.now().difference(_threeFingerReleasedAt!).inMilliseconds < 160;

    if (pointerCount == 1 && !inThreeFingerCooldown) {
      if (_doubleTapDragPending && !_doubleTapDragActive && dist > 6.0) {
        _doubleTapDragActive = true;
        _doubleTapDragPending = false;
        HapticFeedback.selectionClick();
        _sendButtonState();
      }
      final speed = delta.distance;
      final accel = 1.0 + (speed / 28.0).clamp(0.0, 1.3);
      final scale = s.touchpadSensitivity * accel;
      _accumDx += delta.dx * scale;
      _accumDy += delta.dy * scale;
      _scheduleFlush();
    } else if (pointerCount == 2 && gesturesOn && !inThreeFingerCooldown) {
      final hiRes = widget.controller.selectedTargetsSupportHiResScroll;
      final scrollSign = s.naturalScroll ? 1.0 : -1.0;
      final panSign = s.naturalScroll ? -1.0 : 1.0;
      final scrollScale = (hiRes ? 1.25 : 0.22) * s.scrollSensitivity;
      final dw = (delta.dy / 2.0) * scrollScale * scrollSign;
      final dp = (delta.dx / 2.0) * scrollScale * panSign;
      _accumWheel += dw;
      _accumPan += dp;

      final now = DateTime.now();
      final dtMs = _lastScrollAt == null
          ? 16.0
          : now.difference(_lastScrollAt!).inMilliseconds.clamp(4, 80).toDouble();
      final maxVel = hiRes ? 48.0 : 12.0;
      final instY = (dw * (16.0 / dtMs)).clamp(-maxVel, maxVel);
      final instX = (dp * (16.0 / dtMs)).clamp(-maxVel, maxVel);
      _scrollVelY = _hadTwoFingerScroll ? (0.45 * instY + 0.55 * _scrollVelY) : instY;
      _scrollVelX = _hadTwoFingerScroll ? (0.45 * instX + 0.55 * _scrollVelX) : instX;
      _lastScrollAt = now;
      _hadTwoFingerScroll = true;

      _scheduleFlush();
    } else if (pointerCount == 3 && gesturesOn) {
      _threeFingerDx += delta.dx / 3.0;
      _threeFingerDy += delta.dy / 3.0;
      if (!_threeFingerFired &&
          (_threeFingerDx.abs() >= 42.0 || _threeFingerDy.abs() >= 42.0)) {
        _threeFingerFired = true;
        HapticFeedback.mediumImpact();
        if (_threeFingerDx.abs() > _threeFingerDy.abs()) {
          // GNOME workspace switch: Ctrl+Alt+Right (0x4F) / Ctrl+Alt+Left (0x50)
          final goRight =
              s.naturalScroll ? (_threeFingerDx < 0) : (_threeFingerDx > 0);
          widget.controller.sendRawKeystroke(0x05, goRight ? 0x4F : 0x50);
        } else if (_threeFingerDy < 0) {
          // Swipe up: Super -> GNOME Activities Overview
          widget.controller.sendRawKeystroke(0x08, 0x00);
        } else {
          // Swipe down: Escape -> Exit Overview
          widget.controller.sendRawKeystroke(0x00, 0x29);
        }
      }
    }
  }

  void _onPointerUpOrCancel(PointerEvent e) {
    final prevCount = _pointers.length;
    _pointers.remove(e.pointer);

    if (prevCount >= 3 && _pointers.length < 3) {
      _threeFingerReleasedAt = DateTime.now();
    }

    if (_pointers.isNotEmpty) return;

    _threeFingerReleasedAt = null;
    _flushDeltas();

    final now = DateTime.now();
    final s = widget.controller.settings;
    if (_hadTwoFingerScroll &&
        s.kineticScroll &&
        _hasConnectedTarget &&
        _lastScrollAt != null &&
        now.difference(_lastScrollAt!).inMilliseconds < 90) {
      final hiRes = widget.controller.selectedTargetsSupportHiResScroll;
      final threshold = hiRes ? 2.2 : 0.65;
      if (_scrollVelY.abs() >= threshold || _scrollVelX.abs() >= threshold) {
        _startMomentum(hiRes: hiRes);
      } else {
        _stopMomentum();
      }
    } else {
      _stopMomentum();
    }
    _hadTwoFingerScroll = false;

    final start = _gestureStart;
    final elapsedMs =
        start != null ? now.difference(start).inMilliseconds : 9999;
    final maxDist = _maxTravel.values.fold<double>(
      0,
      (best, v) => v > best ? v : best,
    );

    if (_doubleTapDragActive) {
      _doubleTapDragActive = false;
      _doubleTapDragPending = false;
      _sendButtonState();
      return;
    }
    _doubleTapDragPending = false;

    if (_maxFingerCount >= 3) {
      return;
    }

    final gesturesOn = _gesturesEnabled(widget.controller.settings.pointerMode);
    if (gesturesOn && elapsedMs <= 220 && maxDist < 12.0 && _maxFingerCount == 1) {
      _lastSingleTapAt = DateTime.now();
      _sendClick(0x01);
    } else if (gesturesOn &&
        elapsedMs <= 260 &&
        maxDist < 16.0 &&
        _maxFingerCount == 2) {
      _lastSingleTapAt = null;
      _sendClick(0x02);
    }
  }

  Future<void> _connectPrimary() async {
    final ctrl = widget.controller;
    final targets =
        ctrl.selectedTargets.isNotEmpty ? ctrl.selectedTargets : ctrl.pairedDevices;
    if (targets.isEmpty) {
      _showToast('Pair a GHOST Dongle in Settings first.');
      return;
    }
    setState(() => _connecting = true);
    try {
      for (final t in targets) {
        await ctrl.connectDevice(t.id);
      }
      await ctrl.syncJigglerState();
      await ctrl.setUsbMouseEnabled(true);
    } catch (e) {
      _showToast('$e');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _toggleJiggler() async {
    if (_jigglerBusy) return;
    setState(() => _jigglerBusy = true);
    try {
      final next = !widget.controller.jigglerEnabled;
      final results = await widget.controller.setJigglerEnabled(next);
      if (results.any((r) => r.ok)) {
        HapticFeedback.selectionClick();
      } else {
        final err = results.map((r) => r.error).whereType<String>().join(', ');
        _showToast(err.isEmpty ? 'Failed to update jiggler' : err);
      }
    } catch (e) {
      _showToast('$e');
    } finally {
      if (mounted) setState(() => _jigglerBusy = false);
    }
  }

  void _showToast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final s = ctrl.settings;
        final isMouseMode = s.pointerMode == 'mouse';
        final isHybridMode = s.pointerMode == 'hybrid';
        final showMouseControls = s.pointerMode != 'touchpad';
        final showDeskRow = s.pointerMode == 'touchpad';
        final connected = _hasConnectedTarget;

        return Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Column(
            children: [
              // Compact mode & jiggler toolbar
              Row(
                children: [
                  Expanded(
                    child: Container(
                      height: 38,
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: GhostColors.surface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: GhostColors.border),
                      ),
                      child: Row(
                        children: [
                          _ModeTab(
                            label: context.l10n.t('touch_mode_touchpad'),
                            icon: Icons.touch_app_outlined,
                            selected: s.pointerMode == 'touchpad',
                            onTap: () {
                              HapticFeedback.selectionClick();
                              ctrl.updateSettings(
                                s.copyWith(pointerMode: 'touchpad'),
                              );
                            },
                          ),
                          _ModeTab(
                            label: context.l10n.t('touch_mode_hybrid'),
                            icon: Icons.tune_rounded,
                            selected: isHybridMode,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              ctrl.updateSettings(
                                s.copyWith(pointerMode: 'hybrid'),
                              );
                            },
                          ),
                          _ModeTab(
                            label: context.l10n.t('touch_mode_mouse'),
                            icon: Icons.mouse_outlined,
                            selected: isMouseMode,
                            onTap: () {
                              HapticFeedback.selectionClick();
                              ctrl.updateSettings(
                                s.copyWith(pointerMode: 'mouse'),
                              );
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _JigglerChip(
                    enabled: ctrl.jigglerEnabled,
                    busy: _jigglerBusy,
                    intervalSecs: s.jigglerIntervalSecs,
                    onTap: _toggleJiggler,
                  ),
                  if (!connected) ...[
                    const SizedBox(width: 8),
                    SizedBox(
                      height: 38,
                      child: FilledButton(
                        onPressed: _connecting ? null : _connectPrimary,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        ),
                        child: _connecting
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: GhostColors.bg,
                                ),
                              )
                            : Text(
                                context.l10n.t('action_connect'),
                                style: const TextStyle(fontSize: 12),
                              ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 10),
              // Main maximum-area touch surface
              Expanded(
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: _onPointerDown,
                  onPointerMove: _onPointerMove,
                  onPointerUp: _onPointerUpOrCancel,
                  onPointerCancel: _onPointerUpOrCancel,
                  child: Container(
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: GhostColors.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _doubleTapDragActive
                            ? GhostColors.textPrimary
                            : GhostColors.border,
                      ),
                    ),
                    child: Stack(
                      children: [
                        if (!connected)
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  isMouseMode
                                      ? Icons.mouse_outlined
                                      : Icons.touch_app_outlined,
                                  size: 32,
                                  color: GhostColors.textSecondary,
                                ),
                                const SizedBox(height: 8),
                                const Text(
                                  'Tap Connect above to control PC cursor',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: GhostColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        Positioned(
                          left: 14,
                          right: 14,
                          bottom: 12,
                          child: Text(
                            isMouseMode
                                ? 'Slide to move cursor'
                                : (isHybridMode
                                    ? 'Touchpad gestures active · Use buttons & wheel below anytime'
                                    : 'Tap: Left · 2-finger tap: Right · 2-finger drag: Scroll\nDouble-tap hold: Drag · 3-finger swipe: Workspaces / Overview'),
                            textAlign: TextAlign.center,
                            softWrap: true,
                            style: TextStyle(
                              fontSize: 10.5,
                              height: 1.35,
                              color: GhostColors.textSecondary
                                  .withValues(alpha: 0.72),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (showDeskRow) ...[
                const SizedBox(height: 8),
                SizedBox(
                  height: 38,
                  child: Row(
                    children: [
                      Expanded(
                        child: _GnomeQuickButton(
                          icon: Icons.chevron_left_rounded,
                          label: 'Desk',
                          enabled: connected,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ctrl.sendRawKeystroke(0x05, 0x50);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _GnomeQuickButton(
                          icon: Icons.grid_view_rounded,
                          label: 'Overview',
                          enabled: connected,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ctrl.sendRawKeystroke(0x08, 0x00);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _GnomeQuickButton(
                          icon: Icons.chevron_right_rounded,
                          label: 'Desk',
                          iconAfterLabel: true,
                          enabled: connected,
                          onTap: () {
                            HapticFeedback.selectionClick();
                            ctrl.sendRawKeystroke(0x05, 0x4F);
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (showMouseControls) ...[
                const SizedBox(height: 10),
                SizedBox(
                  height: isHybridMode ? 82 : 92,
                  child: Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: _MouseHoldButton(
                          label: context.l10n.t('touch_left'),
                          pressed: _mouseLeftDown,
                          onPressChanged: (down) {
                            _mouseLeftDown = down;
                            if (down) HapticFeedback.selectionClick();
                            setState(() {});
                            _sendButtonState();
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: _ScrollWheelStrip(
                          naturalScroll: s.naturalScroll,
                          sensitivity: s.scrollSensitivity,
                          hiResScroll:
                              widget.controller.selectedTargetsSupportHiResScroll,
                          onScrollDelta: (wheelDelta) {
                            if (!connected) return;
                            _stopMomentum();
                            _accumWheel += wheelDelta;
                            _scheduleFlush();
                          },
                          onMiddleClick: () => _sendClick(0x04),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 3,
                        child: _MouseHoldButton(
                          label: context.l10n.t('touch_right'),
                          pressed: _mouseRightDown,
                          onPressChanged: (down) {
                            _mouseRightDown = down;
                            if (down) HapticFeedback.selectionClick();
                            setState(() {});
                            _sendButtonState();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

class _GnomeQuickButton extends StatelessWidget {
  const _GnomeQuickButton({
    required this.icon,
    required this.label,
    required this.enabled,
    required this.onTap,
    this.iconAfterLabel = false,
  });

  final IconData icon;
  final String label;
  final bool enabled;
  final VoidCallback onTap;
  final bool iconAfterLabel;

  @override
  Widget build(BuildContext context) {
    final fg = enabled
        ? GhostColors.textPrimary
        : GhostColors.textSecondary.withValues(alpha: 0.45);
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 38,
        decoration: BoxDecoration(
          color: GhostColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: GhostColors.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: iconAfterLabel
              ? [
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(icon, size: 17, color: fg),
                ]
              : [
                  Icon(icon, size: 17, color: fg),
                  const SizedBox(width: 4),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ],
        ),
      ),
    );
  }
}

class _ModeTab extends StatelessWidget {
  const _ModeTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          height: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          decoration: BoxDecoration(
            color: selected ? GhostColors.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected
                    ? GhostColors.textPrimary
                    : GhostColors.textSecondary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: selected
                        ? GhostColors.textPrimary
                        : GhostColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _JigglerChip extends StatelessWidget {
  const _JigglerChip({
    required this.enabled,
    required this.busy,
    required this.intervalSecs,
    required this.onTap,
  });

  final bool enabled;
  final bool busy;
  final int intervalSecs;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: busy ? null : onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        height: 38,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: enabled ? GhostColors.surfaceHigh : GhostColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: enabled ? GhostColors.ready : GhostColors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: enabled ? GhostColors.ready : GhostColors.textSecondary,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              enabled ? 'Jiggler ${intervalSecs}s' : 'Jiggler',
              style: TextStyle(
                fontSize: 12,
                fontWeight: enabled ? FontWeight.w600 : FontWeight.w400,
                color: enabled
                    ? GhostColors.textPrimary
                    : GhostColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MouseHoldButton extends StatelessWidget {
  const _MouseHoldButton({
    required this.label,
    required this.pressed,
    required this.onPressChanged,
  });

  final String label;
  final bool pressed;
  final ValueChanged<bool> onPressChanged;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => onPressChanged(true),
      onPointerUp: (_) => onPressChanged(false),
      onPointerCancel: (_) => onPressChanged(false),
      child: Container(
        decoration: BoxDecoration(
          color: pressed ? GhostColors.surfaceHigh : GhostColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: pressed ? GhostColors.textPrimary : GhostColors.border,
          ),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color:
                  pressed ? GhostColors.textPrimary : GhostColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ScrollWheelStrip extends StatelessWidget {
  const _ScrollWheelStrip({
    required this.naturalScroll,
    required this.sensitivity,
    required this.hiResScroll,
    required this.onScrollDelta,
    required this.onMiddleClick,
  });

  final bool naturalScroll;
  final double sensitivity;
  final bool hiResScroll;
  final ValueChanged<double> onScrollDelta;
  final VoidCallback onMiddleClick;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onMiddleClick,
      onVerticalDragUpdate: (d) {
        final sign = naturalScroll ? 1.0 : -1.0;
        final scale = hiResScroll ? 1.5 : 0.25;
        onScrollDelta(d.delta.dy * scale * sensitivity * sign);
      },
      child: Container(
        decoration: BoxDecoration(
          color: GhostColors.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: GhostColors.border),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            for (var i = 0; i < 4; i++) ...[
              Container(
                width: 24,
                height: 2,
                decoration: BoxDecoration(
                  color: GhostColors.border,
                  borderRadius: BorderRadius.circular(1),
                ),
              ),
              if (i < 3) const SizedBox(height: 6),
            ],
            const SizedBox(height: 6),
            Text(
              context.l10n.t('touch_scroll'),
              style: const TextStyle(fontSize: 10, color: GhostColors.textSecondary),
            ),
          ],
        ),
      ),
    );
  }
}
