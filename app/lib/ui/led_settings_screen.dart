import 'package:flutter/material.dart';

import '../l10n/ghost_l10n.dart';
import '../main.dart';
import '../models/led_config.dart';
import '../state/app_controller.dart';

class LedSettingsScreen extends StatefulWidget {
  const LedSettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<LedSettingsScreen> createState() => _LedSettingsScreenState();
}

class _LedSettingsScreenState extends State<LedSettingsScreen> {
  late DongleLedConfig _config;
  bool _loading = false;
  bool _saving = false;

  static const List<Color> _presetSwatches = [
    Color(0xFF00D26A),
    Color(0xFF22C55E),
    Color(0xFF00B4D8),
    Color(0xFF3B82F6),
    Color(0xFF6366F1),
    Color(0xFFA855F7),
    Color(0xFFEC4899),
    Color(0xFFEF4444),
    Color(0xFFF97316),
    Color(0xFFF59E0B),
    Color(0xFFEAB308),
    Color(0xFFFAFAFA),
  ];

  @override
  void initState() {
    super.initState();
    _config = widget.controller.lastLedConfig;
    if (widget.controller.pairedDevices.isNotEmpty) {
      _refreshFromDongle();
    }
  }

  Future<void> _refreshFromDongle() async {
    setState(() => _loading = true);
    try {
      final fetched = await widget.controller.fetchLedConfig();
      if (mounted) setState(() => _config = fetched);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not read LED config: $e')),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _saveToDongle() async {
    setState(() => _saving = true);
    try {
      final results = await widget.controller.saveLedConfig(_config);
      if (!mounted) return;
      final okCount = results.where((r) => r.ok).length;
      final msg = results.length == 1
          ? (results.first.error ?? 'LED settings saved to ${results.first.deviceName} flash')
          : 'Saved to $okCount / ${results.length} dongles';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Save error: $e')),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickColor(LedStateSlotInfo slot) async {
    final current = _config.colors[slot.index];
    var r = (current.r * 255).round().clamp(0, 255);
    var g = (current.g * 255).round().clamp(0, 255);
    var b = (current.b * 255).round().clamp(0, 255);

    final chosen = await showDialog<Color>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final preview = Color.fromARGB(0xFF, r, g, b);
          return AlertDialog(
            title: Text(slot.title),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          color: preview,
                          shape: BoxShape.circle,
                          border: Border.all(color: GhostColors.border, width: 1.5),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        _hexRgb(preview),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    children: _presetSwatches.map((swatch) {
                      final sr = (swatch.r * 255).round();
                      final sg = (swatch.g * 255).round();
                      final sb = (swatch.b * 255).round();
                      final isSelected = sr == r && sg == g && sb == b;
                      return GestureDetector(
                        onTap: () => setDialogState(() {
                          r = sr;
                          g = sg;
                          b = sb;
                        }),
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: swatch,
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: isSelected
                                  ? GhostColors.textPrimary
                                  : GhostColors.border,
                              width: isSelected ? 2.5 : 1,
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  _RgbSlider(
                    label: 'R',
                    value: r,
                    activeColor: const Color(0xFFEF4444),
                    onChanged: (v) => setDialogState(() => r = v),
                  ),
                  _RgbSlider(
                    label: 'G',
                    value: g,
                    activeColor: const Color(0xFF22C55E),
                    onChanged: (v) => setDialogState(() => g = v),
                  ),
                  _RgbSlider(
                    label: 'B',
                    value: b,
                    activeColor: const Color(0xFF3B82F6),
                    onChanged: (v) => setDialogState(() => b = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () =>
                    Navigator.pop(ctx, Color.fromARGB(0xFF, r, g, b)),
                child: const Text('Apply'),
              ),
            ],
          );
        },
      ),
    );

    if (chosen != null) {
      setState(() => _config = _config.withColor(slot.index, chosen));
    }
  }

  static String _hexRgb(Color c) {
    final r = (c.r * 255).round().toRadixString(16).padLeft(2, '0');
    final g = (c.g * 255).round().toRadixString(16).padLeft(2, '0');
    final b = (c.b * 255).round().toRadixString(16).padLeft(2, '0');
    return '#${(r + g + b).toUpperCase()}';
  }

  @override
  Widget build(BuildContext context) {
    final hasDongle = widget.controller.pairedDevices.isNotEmpty;
    final showColorControls = _config.mode != DongleLedMode.off;

    return Scaffold(
      appBar: AppBar(
        title: Text(context.l10n.t('led_title')),
        actions: [
          if (hasDongle)
            IconButton(
              tooltip: 'Reload from dongle',
              onPressed: _loading ? null : _refreshFromDongle,
              icon: _loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'LED Mode',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: GhostColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: GhostColors.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: GhostColors.border),
            ),
            child: Row(
              children: DongleLedMode.values.map((m) {
                final isSelected = _config.mode == m;
                return Expanded(
                  child: GestureDetector(
                    onTap: () =>
                        setState(() => _config = _config.copyWith(mode: m)),
                    behavior: HitTestBehavior.opaque,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      padding: const EdgeInsets.symmetric(
                        vertical: 10,
                        horizontal: 6,
                      ),
                      decoration: BoxDecoration(
                        color: isSelected
                            ? GhostColors.textPrimary
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        m.label,
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              isSelected ? FontWeight.w600 : FontWeight.w500,
                          color: isSelected
                              ? GhostColors.bg
                              : GhostColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _config.mode.description,
            style: const TextStyle(
              fontSize: 12,
              color: GhostColors.textSecondary,
            ),
          ),
          if (showColorControls) ...[
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text(
                  'Brightness',
                  style: TextStyle(fontSize: 14),
                ),
                Text(
                  '${_config.brightness}%',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            Slider(
              value: _config.brightness.toDouble(),
              min: 5,
              max: 100,
              divisions: 19,
              label: '${_config.brightness}%',
              onChanged: (v) => setState(
                () => _config = _config.copyWith(brightness: v.round()),
              ),
            ),
            const SizedBox(height: 8),
            Card(
              clipBehavior: Clip.antiAlias,
              child: ExpansionTile(
                title: const Text(
                  'State Colors',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                subtitle: const Text(
                  'Customize RGB color for each dongle state',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                children: [
                  const Divider(height: 1),
                  for (final slot in ledStateSlots)
                    ListTile(
                      onTap: () => _pickColor(slot),
                      leading: Container(
                        width: 22,
                        height: 22,
                        decoration: BoxDecoration(
                          color: _config.colors[slot.index],
                          shape: BoxShape.circle,
                          border: Border.all(color: GhostColors.border),
                        ),
                      ),
                      title: Text(
                        slot.title,
                        style: const TextStyle(fontSize: 14),
                      ),
                      subtitle: Text(
                        slot.subtitle,
                        style: const TextStyle(
                          fontSize: 11,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                      trailing: Text(
                        _hexRgb(_config.colors[slot.index]),
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 12,
                          color: GhostColors.textSecondary,
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () {
                          final defaults = DongleLedConfig.defaults();
                          setState(() {
                            _config = _config.copyWith(colors: defaults.colors);
                          });
                        },
                        child: const Text('Reset default colors'),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton(
            onPressed: hasDongle && !_saving ? _saveToDongle : null,
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(52),
            ),
            child: Text(
              _saving
                  ? 'Saving...'
                  : (hasDongle ? 'Save to Dongle' : 'No GHOST Dongle paired'),
              style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Note: Settings are saved to the dongle flash memory. On ESP32-S3-DevKitC, the separate red hardware PWR LED is wired directly to power and cannot be turned off in software (ESP32-S3-Zero has only this RGB LED).',
            style: TextStyle(fontSize: 11, color: GhostColors.textSecondary),
          ),
        ],
      ),
    );
  }
}

class _RgbSlider extends StatelessWidget {
  const _RgbSlider({
    required this.label,
    required this.value,
    required this.activeColor,
    required this.onChanged,
  });

  final String label;
  final int value;
  final Color activeColor;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 18,
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            min: 0,
            max: 255,
            activeColor: activeColor,
            onChanged: (v) => onChanged(v.round()),
          ),
        ),
        SizedBox(
          width: 30,
          child: Text(
            value.toString(),
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
          ),
        ),
      ],
    );
  }
}
