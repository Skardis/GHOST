import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../state/app_controller.dart';

enum _RemoteMode { media, presenter }

class _HidConsumer {
  static const int mute = 0x00E2;
  static const int volUp = 0x00E9;
  static const int volDown = 0x00EA;
  static const int playPause = 0x00CD;
  static const int stop = 0x00B7;
  static const int nextTrack = 0x00B5;
  static const int prevTrack = 0x00B6;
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

  @override
  void dispose() {
    _tickTimer?.cancel();
    _repeatTimer?.cancel();
    super.dispose();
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
                            label: 'Media',
                            icon: Icons.music_note_rounded,
                            selected: _mode == _RemoteMode.media,
                            onTap: () => setState(() => _mode = _RemoteMode.media),
                          ),
                          _RemoteTab(
                            label: 'Presenter',
                            icon: Icons.co_present_rounded,
                            selected: _mode == _RemoteMode.presenter,
                            onTap: () =>
                                setState(() => _mode = _RemoteMode.presenter),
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
                            : const Text('Connect', style: TextStyle(fontSize: 12)),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 16),
              Expanded(
                child: _mode == _RemoteMode.media
                    ? _buildMediaView()
                    : _buildPresenterView(),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildMediaView() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        // Volume controls card
        Row(
          children: [
            Expanded(
              child: _HoldKeyCard(
                icon: Icons.volume_down_rounded,
                label: 'Vol -',
                onTapDown: () => _startHoldRepeat(_HidConsumer.volDown),
                onTapUp: _stopHoldRepeat,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ActionCard(
                icon: Icons.volume_off_rounded,
                label: 'Mute',
                onTap: () => _sendMedia(_HidConsumer.mute),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _HoldKeyCard(
                icon: Icons.volume_up_rounded,
                label: 'Vol +',
                onTapDown: () => _startHoldRepeat(_HidConsumer.volUp),
                onTapUp: _stopHoldRepeat,
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        // Transport controls
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _RoundDeckButton(
              size: 68,
              icon: Icons.skip_previous_rounded,
              onTap: () => _sendMedia(_HidConsumer.prevTrack),
            ),
            const SizedBox(width: 20),
            _RoundDeckButton(
              size: 96,
              icon: Icons.play_arrow_rounded,
              secondaryIcon: Icons.pause_rounded,
              primary: true,
              onTap: () => _sendMedia(_HidConsumer.playPause),
            ),
            const SizedBox(width: 20),
            _RoundDeckButton(
              size: 68,
              icon: Icons.skip_next_rounded,
              onTap: () => _sendMedia(_HidConsumer.nextTrack),
            ),
          ],
        ),
        const SizedBox(height: 24),
        SizedBox(
          width: 140,
          child: _ActionCard(
            icon: Icons.stop_rounded,
            label: 'Stop',
            onTap: () => _sendMedia(_HidConsumer.stop),
          ),
        ),
      ],
    );
  }

  Widget _buildPresenterView() {
    return Column(
      children: [
        // Presentation timer card
        Card(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: _stopwatch.isRunning ? 'Pause timer' : 'Start timer',
                  icon: Icon(
                    _stopwatch.isRunning
                        ? Icons.pause_rounded
                        : Icons.play_arrow_rounded,
                  ),
                  onPressed: _toggleStopwatch,
                ),
                IconButton(
                  tooltip: 'Reset timer',
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: _resetStopwatch,
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        // Giant thumb-friendly Next Slide & Previous Slide buttons
        Expanded(
          child: Column(
            children: [
              Expanded(
                flex: 3,
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: () => _sendKey(0x00, 0x4F), // Right Arrow
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    child: const Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.arrow_forward_rounded, size: 42),
                        SizedBox(height: 8),
                        Text(
                          'Next Slide',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                flex: 2,
                child: SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: () => _sendKey(0x00, 0x50), // Left Arrow
                    style: OutlinedButton.styleFrom(
                      backgroundColor: GhostColors.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                    child: const Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.arrow_back_rounded, size: 26),
                        SizedBox(width: 10),
                        Text(
                          'Previous Slide',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        // Quick presentation keys: F5 / Black screen / Esc
        Row(
          children: [
            Expanded(
              child: _ActionCard(
                icon: Icons.slideshow_rounded,
                label: 'Start (F5)',
                onTap: () => _sendKey(0x00, 0x3E),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ActionCard(
                icon: Icons.visibility_off_outlined,
                label: 'Black (B)',
                onTap: () => _sendKey(0x00, 0x05),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _ActionCard(
                icon: Icons.close_rounded,
                label: 'Exit (Esc)',
                onTap: () => _sendKey(0x00, 0x29),
              ),
            ),
          ],
        ),
      ],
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
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: GhostColors.textPrimary),
              const SizedBox(height: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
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
    required this.label,
    required this.onTapDown,
    required this.onTapUp,
  });

  final IconData icon;
  final String label;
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
          padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 22, color: GhostColors.textPrimary),
              const SizedBox(height: 6),
              Text(
                label,
                style: const TextStyle(
                  fontSize: 12,
                  color: GhostColors.textSecondary,
                ),
              ),
            ],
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
