import 'package:flutter/material.dart';

import '../hid/keymap.dart';
import '../state/app_controller.dart';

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

  @override
  Widget build(BuildContext context) {
    final s = widget.controller.settings;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(
          'Bitwarden / Vaultwarden Integration (Optional)',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Enable Vault tab'),
          subtitle: const Text(
            'When off, GHOST works standalone using manual entry or OS Autofill.',
          ),
          value: s.bitwardenEnabled,
          onChanged: (val) => widget.controller.updateSettings(
            s.copyWith(bitwardenEnabled: val),
          ),
        ),
        if (s.bitwardenEnabled) ...[
          const SizedBox(height: 8),
          TextField(
            controller: _urlCtrl,
            decoration: const InputDecoration(
              labelText: 'Server URL (e.g. Raspberry Pi Vaultwarden)',
              hintText: 'https://vault.example.local',
              border: OutlineInputBorder(),
            ),
            onSubmitted: (v) => widget.controller.updateSettings(
              s.copyWith(bitwardenServerUrl: v.trim()),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              ActionChip(
                label: const Text('Bitwarden.com'),
                onPressed: () {
                  const url = 'https://vault.bitwarden.com';
                  _urlCtrl.text = url;
                  widget.controller.updateSettings(
                    s.copyWith(bitwardenServerUrl: url),
                  );
                },
              ),
              ActionChip(
                label: const Text('Bitwarden.eu'),
                onPressed: () {
                  const url = 'https://vault.bitwarden.eu';
                  _urlCtrl.text = url;
                  widget.controller.updateSettings(
                    s.copyWith(bitwardenServerUrl: url),
                  );
                },
              ),
              FilledButton.tonal(
                onPressed: () {
                  widget.controller.updateSettings(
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
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow self-signed HTTPS certificate'),
            subtitle: const Text(
              'Only enable for trusted local Raspberry Pi LAN / self-signed setups.',
            ),
            value: s.allowSelfSignedCerts,
            onChanged: (val) => widget.controller.updateSettings(
              s.copyWith(allowSelfSignedCerts: val),
            ),
          ),
        ],
        const Divider(height: 32),
        Text(
          'USB HID Keyboard Defaults',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        DropdownButtonFormField<KeyboardLayout>(
          initialValue: s.defaultLayout,
          decoration: const InputDecoration(
            labelText: 'Default PC Keyboard Layout',
            border: OutlineInputBorder(),
          ),
          items: KeyboardLayout.values
              .map(
                (l) => DropdownMenuItem(value: l, child: Text(l.label)),
              )
              .toList(),
          onChanged: (val) {
            if (val != null) {
              widget.controller.updateSettings(s.copyWith(defaultLayout: val));
            }
          },
        ),
        const SizedBox(height: 16),
        Text('Keystroke delay: ${s.keystrokeDelayMs} ms'),
        Slider(
          value: s.keystrokeDelayMs.toDouble(),
          min: 5,
          max: 50,
          divisions: 9,
          label: '${s.keystrokeDelayMs} ms',
          onChanged: (v) => widget.controller.updateSettings(
            s.copyWith(keystrokeDelayMs: v.round()),
          ),
        ),
      ],
    );
  }
}
