import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../services/gyro_bridge.dart';
import '../state/app_controller.dart';
import 'macro_deck_view.dart';

enum _RemoteMode { media, presenter, deck }

class _HidConsumer {
  static const int mute = 0x00E2;
  static const int volUp = 0x00E9;
  static const int volDown = 0x00EA;
  static const int playPause = 0x00CD;
  static const int nextTrack = 0x00B5;
  static const int prevTrack = 0x00B6;
  static const int brightnessUp = 0x006F;
  static const int brightnessDown = 0x0070;
}

class RemoteScreen extends StatefulWidget {
  const RemoteScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<RemoteScreen> createState() => _RemoteScreenState();
}

class _RemoteScreenState extends State<RemoteScreen> {
  _RemoteMode _mode = _RemoteMode.media;
  bool _connecting = false;

  // Presenter stopwatch
  final Stopwatch _stopwatch = Stopwatch();
  Timer? _tickTimer;

  // Volume hold-to-repeat timer
  Timer? _repeatTimer;

  // Air Mouse state
  StreamSubscription<GyroSample>? _gyroSub;
  bool _airToggleOn = false;
  bool _airHolding = false;
  int _airButtons = 0;
  double _airAccumX = 0;
  double _airAccumY = 0;
  bool _airSendInFlight = false;

  bool get _airStreaming => _airToggleOn || _airHolding;

  @override
  void dispose() {
    _tickTimer?.cancel();
    _repeatTimer?.cancel();
    _stopAirMouse(notify: false);
    super.dispose();
  }

  Future<void> _setAirToggle(bool on) async {
    if (on) {
      final supported = await GyroBridge.instance.hasGyroscope();
      if (!supported) {
        if (mounted) _showToast(context.l10n.t('remote_no_gyro'));
        return;
      }
      if (!mounted) return;
      setState(() => _airToggleOn = true);
      _ensureGyroStream();
    } else {
      setState(() => _airToggleOn = false);
      if (!_airHolding) _stopAirMouse();
    }
  }

  Future<void> _setAirHolding(bool holding) async {
    if (holding) {
      final supported = await GyroBridge.instance.hasGyroscope();
      if (!supported) {
        if (mounted) _showToast(context.l10n.t('remote_no_gyro'));
        return;
      }
      if (!mounted) return;
      HapticFeedback.selectionClick();
      setState(() => _airHolding = true);
      _ensureGyroStream();
    } else {
      if (!mounted) return;
      setState(() => _airHolding = false);
      if (!_airToggleOn) _stopAirMouse();
    }
  }

  void _ensureGyroStream() {
    widget.controller.setAirMouseActive(true);
    if (_gyroSub != null) return;
    _airAccumX = 0;
    _airAccumY = 0;
    _gyroSub = GyroBridge.instance.stream.listen(_onGyroSample);
  }

  void _stopAirMouse({bool notify = true}) {
    _gyroSub?.cancel();
    _gyroSub = null;
    _airAccumX = 0;
    _airAccumY = 0;
    _airToggleOn = false;
    _airHolding = false;
    if (_airButtons != 0) {
      _airButtons = 0;
      unawaited(widget.controller.sendMouseReport(buttons: 0));
    }
    widget.controller.setAirMouseActive(false);
    if (notify && mounted) setState(() {});
  }

  void _onGyroSample(GyroSample s) {
    if (!_airStreaming) return;
    const deadzone = 0.035;
    final gx = s.gx.abs() < deadzone ? 0.0 : s.gx;
    final gz = s.gz.abs() < deadzone ? 0.0 : s.gz;
    final scale = 520.0 * widget.controller.settings.airMouseSensitivity;
    _airAccumX += -gz * scale * s.dt;
    _airAccumY += -gx * scale * s.dt;

    final dx = _airAccumX.truncate().clamp(-127, 127);
    final dy = _airAccumY.truncate().clamp(-127, 127);
    if (dx == 0 && dy == 0) return;
    _airAccumX -= dx;
    _airAccumY -= dy;

    if (_airSendInFlight) return;
    _airSendInFlight = true;
    widget.controller
        .sendMouseReport(buttons: _airButtons, dx: dx, dy: dy)
        .whenComplete(() => _airSendInFlight = false);
  }

  void _setAirButton(int mask, bool pressed) {
    final next = pressed ? (_airButtons | mask) : (_airButtons & ~mask);
    if (next == _airButtons) return;
    if (pressed) HapticFeedback.lightImpact();
    _airButtons = next;
    unawaited(widget.controller.sendMouseReport(buttons: _airButtons));
  }

  void _switchMode(_RemoteMode next) {
    if (_mode == next) return;
    if (_mode == _RemoteMode.presenter && next != _RemoteMode.presenter) {
      _stopAirMouse(notify: false);
    }
    setState(() => _mode = next);
  }

  bool get _hasConnectedTarget {
    final ids = widget.controller.selectedTargetIds;
    return ids.any(widget.controller.ble.authenticatedIds.contains);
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
    } catch (e) {
      _showToast('$e');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _sendMedia(int usageId) async {
    HapticFeedback.lightImpact();
    try {
      final results = await widget.controller.sendConsumerKey(usageId);
      final failed = results.where((r) => !r.ok).toList();
      if (failed.isNotEmpty && mounted) {
        _showToast(failed.first.error ?? 'USB HID not ready');
      }
    } catch (e) {
      _showToast('$e');
    }
  }

  Future<void> _sendKey(int modifier, int keycode) async {
    HapticFeedback.lightImpact();
    try {
      await widget.controller.sendRawKeystroke(modifier, keycode);
    } catch (e) {
      _showToast('$e');
    }
  }

  void _startHoldRepeat(int usageId) {
    _sendMedia(usageId);
    _repeatTimer?.cancel();
    _repeatTimer = Timer.periodic(
      const Duration(milliseconds: 180),
      (_) => _sendMedia(usageId),
    );
  }

  void _startHoldRepeatKey(int modifier, int keycode) {
    _sendKey(modifier, keycode);
    _repeatTimer?.cancel();
    _repeatTimer = Timer.periodic(
      const Duration(milliseconds: 180),
      (_) => _sendKey(modifier, keycode),
    );
  }

  void _stopHoldRepeat() {
    _repeatTimer?.cancel();
    _repeatTimer = null;
  }

  void _toggleStopwatch() {
    HapticFeedback.selectionClick();
    if (_stopwatch.isRunning) {
      _stopwatch.stop();
      _tickTimer?.cancel();
    } else {
      _stopwatch.start();
      _tickTimer?.cancel();
      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    setState(() {});
  }

  void _resetStopwatch() {
    HapticFeedback.selectionClick();
    _stopwatch.stop();
    _stopwatch.reset();
    _tickTimer?.cancel();
    setState(() {});
  }

  String _formatElapsed(Duration d) {
    final mins = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final secs = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hrs = d.inHours;
    if (hrs > 0) {
      return '$hrs:$mins:$secs';
    }
    return '$mins:$secs';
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
        final connected = _hasConnectedTarget;

        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
          child: Column(
            children: [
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
                          _RemoteTab(
                            label: context.l10n.t('remote_tab_media'),
                            icon: Icons.music_note_rounded,
                            selected: _mode == _RemoteMode.media,
                            onTap: () => _switchMode(_RemoteMode.media),
                          ),
                          _RemoteTab(
                            label: context.l10n.t('remote_tab_presenter'),
                            icon: Icons.co_present_rounded,
                            selected: _mode == _RemoteMode.presenter,
                            onTap: () => _switchMode(_RemoteMode.presenter),
                          ),
                          _RemoteTab(
                            label: context.l10n.t('remote_tab_deck'),
                            icon: Icons.grid_view_rounded,
                            selected: _mode == _RemoteMode.deck,
                            onTap: () => _switchMode(_RemoteMode.deck),
                          ),
                        ],
                      ),
                    ),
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
              const SizedBox(height: 16),
              Expanded(
                child: switch (_mode) {
                  _RemoteMode.media => _buildMediaView(),
                  _RemoteMode.presenter => _buildPresenterView(),
                  _RemoteMode.deck => MacroDeckView(controller: widget.controller),
                },
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMediaView() {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // System volume controls (icon-only)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                context.l10n.t('remote_system'),
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.volume_down_rounded,
                    onTapDown: () => _startHoldRepeat(_HidConsumer.volDown),
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ActionCard(
                    icon: Icons.volume_off_rounded,
                    onTap: () => _sendMedia(_HidConsumer.mute),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.volume_up_rounded,
                    onTapDown: () => _startHoldRepeat(_HidConsumer.volUp),
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 22),
            // Transport + seek controls (Prev / Seek Back / Play-Pause / Seek Fwd / Next)
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _RoundDeckButton(
                  size: 46,
                  icon: Icons.skip_previous_rounded,
                  onTap: () => _sendMedia(_HidConsumer.prevTrack),
                ),
                _HoldRoundDeckButton(
                  size: 52,
                  icon: Icons.fast_rewind_rounded,
                  onTapDown: () => _startHoldRepeatKey(0x00, 0x50), // Left Arrow
                  onTapUp: _stopHoldRepeat,
                ),
                _RoundDeckButton(
                  size: 82,
                  icon: Icons.play_arrow_rounded,
                  secondaryIcon: Icons.pause_rounded,
                  primary: true,
                  onTap: () => _sendMedia(_HidConsumer.playPause),
                ),
                _HoldRoundDeckButton(
                  size: 52,
                  icon: Icons.fast_forward_rounded,
                  onTapDown: () => _startHoldRepeatKey(0x00, 0x4F), // Right Arrow
                  onTapUp: _stopHoldRepeat,
                ),
                _RoundDeckButton(
                  size: 46,
                  icon: Icons.skip_next_rounded,
                  onTap: () => _sendMedia(_HidConsumer.nextTrack),
                ),
              ],
            ),
            const SizedBox(height: 22),
            // Player controls (active window: Down / M / Up)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                context.l10n.t('remote_player'),
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.keyboard_arrow_down_rounded,
                    onTapDown: () => _startHoldRepeatKey(0x00, 0x51), // Down Arrow
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ActionCard(
                    icon: Icons.volume_off_outlined,
                    label: 'M',
                    onTap: () => _sendKey(0x00, 0x10), // M (player mute)
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.keyboard_arrow_up_rounded,
                    onTapDown: () => _startHoldRepeatKey(0x00, 0x52), // Up Arrow
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _ActionCard(
                    icon: Icons.space_bar_rounded,
                    label: 'Space',
                    onTap: () => _sendKey(0x00, 0x2C), // Space
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ActionCard(
                    icon: Icons.fullscreen_rounded,
                    label: 'F',
                    onTap: () => _sendKey(0x00, 0x09), // F (fullscreen)
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _ActionCard(
                    icon: Icons.closed_caption_outlined,
                    label: 'C',
                    onTap: () => _sendKey(0x00, 0x06), // C (subtitles)
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            // Display brightness (HID Consumer)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Text(
                context.l10n.t('remote_display'),
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
            ),
            Row(
              children: [
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.brightness_low_rounded,
                    onTapDown: () =>
                        _startHoldRepeat(_HidConsumer.brightnessDown),
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _HoldKeyCard(
                    icon: Icons.brightness_high_rounded,
                    onTapDown: () => _startHoldRepeat(_HidConsumer.brightnessUp),
                    onTapUp: _stopHoldRepeat,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPresenterView() {
    final l10n = context.l10n;
    final airSens = widget.controller.settings.airMouseSensitivity;
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Presentation timer card
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              child: Row(
                children: [
                  const Icon(
                    Icons.timer_outlined,
                    size: 20,
                    color: GhostColors.textSecondary,
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _formatElapsed(_stopwatch.elapsed),
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: _stopwatch.isRunning
                        ? l10n.t('remote_pause_timer')
                        : l10n.t('remote_start_timer'),
                    icon: Icon(
                      _stopwatch.isRunning
                          ? Icons.pause_rounded
                          : Icons.play_arrow_rounded,
                    ),
                    onPressed: _toggleStopwatch,
                  ),
                  IconButton(
                    tooltip: l10n.t('remote_reset_timer'),
                    icon: const Icon(Icons.refresh_rounded),
                    onPressed: _resetStopwatch,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Air Mouse (Gyroscope pointer)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.control_camera_rounded,
                        size: 18,
                        color: GhostColors.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          l10n.t('remote_air_mouse'),
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Switch(
                        value: _airToggleOn,
                        onChanged: _setAirToggle,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: Listener(
                          onPointerDown: (_) => _setAirHolding(true),
                          onPointerUp: (_) => _setAirHolding(false),
                          onPointerCancel: (_) => _setAirHolding(false),
                          child: Container(
                            height: 48,
                            decoration: BoxDecoration(
                              color: _airStreaming
                                  ? const Color(0x3338BDF8)
                                  : GhostColors.surfaceHigh,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: _airStreaming
                                    ? const Color(0xFF38BDF8)
                                    : GhostColors.border,
                              ),
                            ),
                            child: Center(
                              child: Text(
                                _airStreaming
                                    ? l10n.t('remote_aiming')
                                    : l10n.t('remote_hold_to_aim'),
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: _airStreaming
                                      ? const Color(0xFF38BDF8)
                                      : GhostColors.textPrimary,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Listener(
                          onPointerDown: (_) => _setAirButton(0x01, true),
                          onPointerUp: (_) => _setAirButton(0x01, false),
                          onPointerCancel: (_) => _setAirButton(0x01, false),
                          child: Container(
                            height: 48,
                            decoration: BoxDecoration(
                              color: GhostColors.surfaceHigh,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: GhostColors.border),
                            ),
                            child: const Center(
                              child: Text(
                                'L',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Listener(
                          onPointerDown: (_) => _setAirButton(0x02, true),
                          onPointerUp: (_) => _setAirButton(0x02, false),
                          onPointerCancel: (_) => _setAirButton(0x02, false),
                          child: Container(
                            height: 48,
                            decoration: BoxDecoration(
                              color: GhostColors.surfaceHigh,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: GhostColors.border),
                            ),
                            child: const Center(
                              child: Text(
                                'R',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Text(
                        l10n.t('remote_sens'),
                        style: const TextStyle(
                          fontSize: 11,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      Expanded(
                        child: Slider(
                          value: airSens,
                          min: 0.5,
                          max: 4.0,
                          divisions: 14,
                          onChanged: (v) => widget.controller.updateSettings(
                            widget.controller.settings
                                .copyWith(airMouseSensitivity: v),
                          ),
                        ),
                      ),
                      Text(
                        '${airSens.toStringAsFixed(1)}x',
                        style: const TextStyle(
                          fontSize: 11,
                          fontFamily: 'monospace',
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Thumb-friendly Next Slide & Previous Slide buttons
          SizedBox(
            height: 140,
            child: FilledButton(
              onPressed: () => _sendKey(0x00, 0x4F), // Right Arrow
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.arrow_forward_rounded, size: 42),
                  const SizedBox(height: 8),
                  Text(
                    l10n.t('remote_next_slide'),
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 76,
            child: OutlinedButton(
              onPressed: () => _sendKey(0x00, 0x50), // Left Arrow
              style: OutlinedButton.styleFrom(
                backgroundColor: GhostColors.surface,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(18),
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const Icon(Icons.arrow_back_rounded, size: 26),
                  const SizedBox(width: 10),
                  Text(
                    l10n.t('remote_prev_slide'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          // Quick presentation keys: F5 / Black screen / Esc
          Row(
            children: [
              Expanded(
                child: _ActionCard(
                  icon: Icons.slideshow_rounded,
                  label: l10n.t('remote_start_f5'),
                  onTap: () => _sendKey(0x00, 0x3E),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ActionCard(
                  icon: Icons.visibility_off_outlined,
                  label: l10n.t('remote_black_b'),
                  onTap: () => _sendKey(0x00, 0x05),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ActionCard(
                  icon: Icons.close_rounded,
                  label: l10n.t('remote_exit_esc'),
                  onTap: () => _sendKey(0x00, 0x29),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RemoteTab extends StatelessWidget {
  const _RemoteTab({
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
          decoration: BoxDecoration(
            color: selected ? GhostColors.surfaceHigh : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected
                    ? GhostColors.textPrimary
                    : GhostColors.textSecondary,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                  color: selected
                      ? GhostColors.textPrimary
                      : GhostColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    this.label,
    required this.onTap,
  });

  final IconData icon;
  final String? label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: EdgeInsets.symmetric(
            vertical: label == null ? 16 : 12,
            horizontal: 8,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: label == null ? 24 : 22, color: GhostColors.textPrimary),
              if (label != null) ...[
                const SizedBox(height: 5),
                Text(
                  label!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _HoldKeyCard extends StatelessWidget {
  const _HoldKeyCard({
    required this.icon,
    required this.onTapDown,
    required this.onTapUp,
  });

  final IconData icon;
  final VoidCallback onTapDown;
  final VoidCallback onTapUp;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => onTapDown(),
      onPointerUp: (_) => onTapUp(),
      onPointerCancel: (_) => onTapUp(),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 8),
          child: Center(
            child: Icon(icon, size: 24, color: GhostColors.textPrimary),
          ),
        ),
      ),
    );
  }
}

class _HoldRoundDeckButton extends StatelessWidget {
  const _HoldRoundDeckButton({
    required this.size,
    required this.icon,
    required this.onTapDown,
    required this.onTapUp,
  });

  final double size;
  final IconData icon;
  final VoidCallback onTapDown;
  final VoidCallback onTapUp;

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => onTapDown(),
      onPointerUp: (_) => onTapUp(),
      onPointerCancel: (_) => onTapUp(),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: GhostColors.surface,
          border: Border.all(color: GhostColors.border),
        ),
        child: Center(
          child: Icon(
            icon,
            size: size * 0.44,
            color: GhostColors.textPrimary,
          ),
        ),
      ),
    );
  }
}

class _RoundDeckButton extends StatelessWidget {
  const _RoundDeckButton({
    required this.size,
    required this.icon,
    required this.onTap,
    this.secondaryIcon,
    this.primary = false,
  });

  final double size;
  final IconData icon;
  final IconData? secondaryIcon;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      customBorder: const CircleBorder(),
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: primary ? GhostColors.textPrimary : GhostColors.surface,
          border: primary ? null : Border.all(color: GhostColors.border),
        ),
        child: Center(
          child: secondaryIcon == null
              ? Icon(
                  icon,
                  size: size * 0.42,
                  color: primary ? GhostColors.bg : GhostColors.textPrimary,
                )
              : Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      icon,
                      size: 30,
                      color: primary ? GhostColors.bg : GhostColors.textPrimary,
                    ),
                    Icon(
                      secondaryIcon,
                      size: 26,
                      color: primary ? GhostColors.bg : GhostColors.textPrimary,
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
