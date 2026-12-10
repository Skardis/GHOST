import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../state/app_controller.dart';
import 'devices_screen.dart';
import 'layouts_screen.dart';
import 'led_settings_screen.dart';
import 'widgets/layout_selector.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final TextEditingController _urlCtrl;

  @override
  void initState() {
    super.initState();
    _urlCtrl = TextEditingController(
      text: widget.controller.settings.bitwardenServerUrl,
    );
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  Future<void> _editDelayNumber(int currentMs) async {
    final textCtrl = TextEditingController(text: currentMs.toString());
    final value = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keystroke Delay (ms)'),
        content: TextField(
          controller: textCtrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Delay in milliseconds (2–50)',
            suffixText: 'ms',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final parsed = int.tryParse(textCtrl.text.trim());
              if (parsed != null) {
                Navigator.pop(ctx, parsed.clamp(2, 50));
              }
            },
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    textCtrl.dispose();
    if (value != null) {
      final s = widget.controller.settings;
      await widget.controller.updateSettings(
        s.copyWith(keystrokeDelayMs: value),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: widget.controller,
        builder: (context, _) {
          final ctrl = widget.controller;
          final s = ctrl.settings;
          final pairedCount = ctrl.pairedDevices.length;
          final onlineCount = ctrl.ble.authenticatedIds.length;
          final enabledLayouts = ctrl.enabledLayouts;

          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              const Text(
                'Hardware',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.usb_rounded),
                  title: const Text('GHOST Dongles'),
                  subtitle: Text(
                    pairedCount == 0
                        ? 'No dongles paired'
                        : '$pairedCount paired · $onlineCount connected',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DevicesScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.lightbulb_outline_rounded),
                  title: const Text('Dongle LED'),
                  subtitle: Text(
                    '${ctrl.lastLedConfig.mode.label} · ${ctrl.lastLedConfig.brightness}% brightness',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LedSettingsScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const Text(
                'Keyboard',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              Card(
                child: ListTile(
                  leading: const Icon(Icons.language_rounded),
                  title: const Text('Manage Keyboard Layouts'),
                  subtitle: Text(
                    '${enabledLayouts.length} active · Download XKB or add custom JSON',
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => LayoutsScreen(controller: ctrl),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Default Layout',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 8),
              LayoutSelector(
                layouts: enabledLayouts,
                selectedId: s.defaultLayoutId,
                onChanged: (id) =>
                    ctrl.updateSettings(s.copyWith(defaultLayoutId: id)),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text(
                  'Press Enter after typing',
                  style: TextStyle(fontSize: 14),
                ),
                value: s.pressEnterAfterTyping,
                onChanged: (val) => ctrl.updateSettings(
                  s.copyWith(pressEnterAfterTyping: val),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Keystroke delay',
                    style: TextStyle(fontSize: 14),
                  ),
                  InkWell(
                    onTap: () => _editDelayNumber(s.keystrokeDelayMs),
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: GhostColors.surfaceHigh,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: GhostColors.border),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${s.keystrokeDelayMs} ms',
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(
                            Icons.edit_outlined,
                            size: 13,
                            color: GhostColors.textSecondary,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
              Slider(
                value: s.keystrokeDelayMs.clamp(2, 50).toDouble(),
                min: 2,
                max: 50,
                divisions: 48,
                label: '${s.keystrokeDelayMs} ms',
                onChanged: (v) => ctrl.updateSettings(
                  s.copyWith(keystrokeDelayMs: v.round()),
                ),
              ),
              const Divider(height: 32),
              const Text(
                'Vault Integration (Optional)',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: GhostColors.textSecondary,
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Enable Bitwarden / Vaultwarden tab'),
                subtitle: const Text(
                  'When off, GHOST stays minimal and works with manual entry or OS Google/Apple/Bitwarden Autofill.',
                  style: TextStyle(
                    fontSize: 12,
                    color: GhostColors.textSecondary,
                  ),
                ),
                value: s.bitwardenEnabled,
                onChanged: (val) => ctrl.updateSettings(
                  s.copyWith(bitwardenEnabled: val),
                ),
              ),
              if (s.bitwardenEnabled) ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _urlCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Server URL (Bitwarden or RPi Vaultwarden)',
                    hintText: 'https://vault.example.local',
                  ),
                  onSubmitted: (v) => ctrl.updateSettings(
                    s.copyWith(bitwardenServerUrl: v.trim()),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    ActionChip(
                      label: const Text('Bitwarden.com'),
                      onPressed: () {
                        const url = 'https://vault.bitwarden.com';
                        _urlCtrl.text = url;
                        ctrl.updateSettings(s.copyWith(bitwardenServerUrl: url));
                      },
                    ),
                    ActionChip(
                      label: const Text('Bitwarden.eu'),
                      onPressed: () {
                        const url = 'https://vault.bitwarden.eu';
                        _urlCtrl.text = url;
                        ctrl.updateSettings(s.copyWith(bitwardenServerUrl: url));
                      },
                    ),
                    FilledButton.tonal(
                      onPressed: () {
                        ctrl.updateSettings(
                          s.copyWith(bitwardenServerUrl: _urlCtrl.text.trim()),
                        );
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('Server URL saved')),
                        );
                      },
                      child: const Text('Save URL'),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Allow self-signed HTTPS certificate'),
                  subtitle: const Text(
                    'Only for trusted local Raspberry Pi LAN setups.',
                    style: TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  value: s.allowSelfSignedCerts,
                  onChanged: (val) => ctrl.updateSettings(
                    s.copyWith(allowSelfSignedCerts: val),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
