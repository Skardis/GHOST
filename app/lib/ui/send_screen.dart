import 'package:flutter/material.dart';

import '../hid/keymap.dart';
import '../state/app_controller.dart';

class SendScreen extends StatefulWidget {
  const SendScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<SendScreen> createState() => _SendScreenState();
}

class _SendScreenState extends State<SendScreen> {
  final TextEditingController _textCtrl = TextEditingController();
  KeyboardLayout? _overrideLayout;
  bool _obscure = true;
  bool _pressEnter = true;

  @override
  void dispose() {
    _textCtrl.clear();
    _textCtrl.dispose();
    super.dispose();
  }

  KeyboardLayout get _effectiveLayout =>
      _overrideLayout ?? widget.controller.settings.defaultLayout;

  Future<void> _send() async {
    final text = _textCtrl.text;
    if (text.isEmpty) return;

    final encoded = HidKeymap.encodeText(
      text,
      _effectiveLayout,
      pressEnter: _pressEnter,
    );
    if (encoded.hasUnmappable) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Unsupported characters'),
          content: Text(
            'These characters cannot be typed on ${_effectiveLayout.label} '
            'and will be skipped: ${encoded.unmappableChars.join(' ')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Type anyway'),
            ),
          ],
        ),
      );
      if (proceed != true) return;
    }

    if (encoded.keystrokes.isEmpty) return;

    try {
      final ack = await widget.controller.sendKeystrokes(encoded.keystrokes);
      if (!mounted) return;
      _textCtrl.clear();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Status: ${ack.status.name}')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Send error: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final ble = ctrl.ble;
    final layout = _effectiveLayout;
    final preview = HidKeymap.encodeText(_textCtrl.text, layout);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (!ble.isAuthenticated)
          Card(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: ListTile(
              leading: const Icon(Icons.bluetooth_disabled),
              title: Text(
                ctrl.pairedDevice == null
                    ? 'No GHOST dongle paired'
                    : 'Not connected to ${ctrl.pairedDevice!.name}',
              ),
              subtitle: Text(
                ctrl.pairedDevice == null
                    ? 'Go to the Devices tab to pair your ESP32-S3.'
                    : 'Tap Connect to establish an encrypted tunnel.',
              ),
              trailing: ctrl.pairedDevice == null
                  ? null
                  : FilledButton(
                      onPressed: () async {
                        try {
                          await ctrl.connectPaired();
                        } catch (e) {
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('Connect failed: $e')),
                          );
                        }
                      },
                      child: const Text('Connect'),
                    ),
            ),
          ),
        const SizedBox(height: 12),
        AutofillGroup(
          child: TextField(
            controller: _textCtrl,
            obscureText: _obscure,
            autofillHints: const [AutofillHints.password],
            enableSuggestions: false,
            autocorrect: false,
            maxLines: _obscure ? 1 : 3,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Password or text to type',
              hintText: 'Paste, type, or use OS Bitwarden Autofill',
              border: const OutlineInputBorder(),
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: _obscure ? 'Show' : 'Hide',
                    icon: Icon(
                      _obscure ? Icons.visibility : Icons.visibility_off,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  if (_textCtrl.text.isNotEmpty)
                    IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(() => _textCtrl.clear()),
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        Text(
          'Target PC Keyboard Layout',
          style: Theme.of(context).textTheme.labelLarge,
        ),
        const SizedBox(height: 8),
        SegmentedButton<KeyboardLayout>(
          segments: KeyboardLayout.values
              .map(
                (l) => ButtonSegment<KeyboardLayout>(
                  value: l,
                  label: Text(l.label),
                ),
              )
              .toList(),
          selected: {layout},
          onSelectionChanged: (sel) =>
              setState(() => _overrideLayout = sel.first),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Press Enter after typing'),
          value: _pressEnter,
          onChanged: (v) => setState(() => _pressEnter = v),
        ),
        if (preview.hasUnmappable)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(
              'Warning: unmappable on ${layout.label}: ${preview.unmappableChars.join(' ')}',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed:
              ble.isAuthenticated && !ctrl.busyTyping && _textCtrl.text.isNotEmpty
                  ? _send
                  : null,
          icon: const Icon(Icons.send),
          label: Text(ctrl.busyTyping ? 'Typing...' : 'Type on PC'),
          style: FilledButton.styleFrom(
            minimumSize: const Size.fromHeight(52),
          ),
        ),
        if (ctrl.busyTyping) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: ctrl.abortTyping,
            icon: const Icon(Icons.stop_circle_outlined),
            label: const Text('Abort Typing'),
          ),
        ],
        if (ctrl.lastStatusMessage != null) ...[
          const SizedBox(height: 16),
          Text(
            ctrl.lastStatusMessage!,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ],
    );
  }
}
