import 'package:flutter/material.dart';

import '../bitwarden/bw_client.dart';
import '../hid/keymap.dart';
import '../models/vault_item.dart';
import '../state/app_controller.dart';

class VaultScreen extends StatefulWidget {
  const VaultScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<VaultScreen> createState() => _VaultScreenState();
}

class _VaultScreenState extends State<VaultScreen> {
  final TextEditingController _emailCtrl = TextEditingController();
  final TextEditingController _passCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  bool _loading = false;
  bool _obscureMaster = true;
  String? _error;

  @override
  void dispose() {
    _emailCtrl.dispose();
    _passCtrl.clear();
    _passCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _unlock({String? twoFactorCode}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await widget.controller.loginAndSyncVault(
        email: _emailCtrl.text,
        masterPassword: _passCtrl.text,
        twoFactorCode: twoFactorCode,
      );
      _passCtrl.clear();
    } on TwoFactorRequiredException {
      if (!mounted) return;
      final code = await _askTwoFactorCode();
      if (code != null && code.isNotEmpty) {
        await _unlock(twoFactorCode: code);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<String?> _askTwoFactorCode() async {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Two-Factor Code'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Authenticator (TOTP) 6-digit code',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Verify'),
          ),
        ],
      ),
    );
  }

  Future<void> _typeKeystrokes(
    List<HidKeystroke> keystrokes,
    List<String> unmappable,
  ) async {
    if (!widget.controller.ble.isAuthenticated) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Connect to your GHOST ESP32-S3 first.')),
      );
      return;
    }
    if (unmappable.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Skipped unsupported chars: ${unmappable.join(' ')}'),
        ),
      );
    }
    try {
      final ack = await widget.controller.sendKeystrokes(keystrokes);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Typed (${ack.status.name})')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Error: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final vault = widget.controller.vault;
    final layout = widget.controller.settings.defaultLayout;

    if (!vault.isUnlocked) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Unlock Bitwarden / Vaultwarden',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Server: ${widget.controller.settings.bitwardenServerUrl}',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passCtrl,
                    obscureText: _obscureMaster,
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureMaster
                              ? Icons.visibility
                              : Icons.visibility_off,
                        ),
                        onPressed: () =>
                            setState(() => _obscureMaster = !_obscureMaster),
                      ),
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style:
                          TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                  ],
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: _loading ? null : () => _unlock(),
                    icon: _loading
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.lock_open),
                    label: Text(_loading ? 'Unlocking...' : 'Unlock & Sync'),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final query = _searchCtrl.text.trim().toLowerCase();
    final filtered = vault.logins.where((item) {
      if (query.isEmpty) return true;
      return item.name.toLowerCase().contains(query) ||
          (item.username?.toLowerCase().contains(query) ?? false) ||
          item.uris.any((u) => u.toLowerCase().contains(query));
    }).toList();

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (_) => setState(() {}),
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: 'Search logins...',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Sync',
                icon: const Icon(Icons.refresh),
                onPressed: _loading
                    ? null
                    : () async {
                        setState(() => _loading = true);
                        try {
                          await widget.controller.syncVault();
                        } finally {
                          if (mounted) setState(() => _loading = false);
                        }
                      },
              ),
              IconButton(
                tooltip: 'Lock Vault',
                icon: const Icon(Icons.lock),
                onPressed: widget.controller.lockVault,
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('No matching login items'))
              : ListView.builder(
                  itemCount: filtered.length,
                  itemBuilder: (ctx, i) {
                    final item = filtered[i];
                    return _VaultItemTile(
                      item: item,
                      layout: layout,
                      onTypePassword: () {
                        final pass = item.password;
                        if (pass == null || pass.isEmpty) return;
                        final enc = HidKeymap.encodeText(
                          pass,
                          layout,
                          pressEnter: true,
                        );
                        _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                      },
                      onTypeUserAndPass: () {
                        final user = item.username ?? '';
                        final pass = item.password ?? '';
                        if (pass.isEmpty) return;
                        final enc = HidKeymap.encodeLoginSequence(
                          username: user,
                          password: pass,
                          layout: layout,
                          pressEnter: true,
                        );
                        _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                      },
                      onTypeUsername: () {
                        final user = item.username;
                        if (user == null || user.isEmpty) return;
                        final enc = HidKeymap.encodeText(user, layout);
                        _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _VaultItemTile extends StatelessWidget {
  const _VaultItemTile({
    required this.item,
    required this.layout,
    required this.onTypePassword,
    required this.onTypeUserAndPass,
    required this.onTypeUsername,
  });

  final VaultLoginItem item;
  final KeyboardLayout layout;
  final VoidCallback onTypePassword;
  final VoidCallback onTypeUserAndPass;
  final VoidCallback onTypeUsername;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: ListTile(
        title: Text(item.name),
        subtitle: Text(item.username ?? '(no username)'),
        trailing: Wrap(
          spacing: 4,
          children: [
            if ((item.password ?? '').isNotEmpty)
              FilledButton.tonal(
                onPressed: onTypePassword,
                child: const Text('Pass'),
              ),
            PopupMenuButton<String>(
              onSelected: (val) {
                if (val == 'both') onTypeUserAndPass();
                if (val == 'user') onTypeUsername();
              },
              itemBuilder: (_) => [
                if ((item.username ?? '').isNotEmpty &&
                    (item.password ?? '').isNotEmpty)
                  const PopupMenuItem(
                    value: 'both',
                    child: Text('Type User + Tab + Pass'),
                  ),
                if ((item.username ?? '').isNotEmpty)
                  const PopupMenuItem(
                    value: 'user',
                    child: Text('Type Username only'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
