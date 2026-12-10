import 'package:flutter/material.dart';

import '../bitwarden/bw_client.dart';
import '../hid/keymap.dart';
import '../main.dart';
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
    final res = await showDialog<String>(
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
    ctrl.dispose();
    return res;
  }

  Future<void> _typeKeystrokes(
    List<HidKeystroke> keystrokes,
    List<String> unmappable,
  ) async {
    if (widget.controller.selectedTargets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No GHOST dongle paired or selected.')),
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
      final results =
          await widget.controller.sendKeystrokesToSelected(keystrokes);
      if (!mounted) return;
      final okCount = results.where((r) => r.ok).length;
      final msg = results.length == 1
          ? (results.first.error ??
              '${results.first.deviceName}: ${results.first.ack!.status.name}')
          : 'Typed on $okCount / ${results.length} devices';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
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
    final layout = widget.controller.defaultLayout;
    final pressEnter = widget.controller.settings.pressEnterAfterTyping;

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
                  const Text(
                    'Unlock Bitwarden / Vaultwarden',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    widget.controller.settings.bitwardenServerUrl,
                    style: const TextStyle(
                      fontSize: 12,
                      color: GhostColors.textSecondary,
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _emailCtrl,
                    keyboardType: TextInputType.emailAddress,
                    decoration: const InputDecoration(labelText: 'Email'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _passCtrl,
                    obscureText: _obscureMaster,
                    maxLines: 1,
                    decoration: InputDecoration(
                      labelText: 'Master Password',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscureMaster
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 20,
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
                      style: const TextStyle(
                        color: GhostColors.danger,
                        fontSize: 13,
                      ),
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
                        : const Icon(Icons.lock_open_rounded, size: 18),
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
                    prefixIcon: Icon(Icons.search_rounded),
                    hintText: 'Search logins...',
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: 'Sync',
                icon: const Icon(Icons.refresh_rounded),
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
                icon: const Icon(Icons.lock_outline_rounded),
                onPressed: widget.controller.lockVault,
              ),
            ],
          ),
        ),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('No matching login items'))
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  itemCount: filtered.length,
                  itemBuilder: (ctx, i) {
                    final item = filtered[i];
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _VaultItemTile(
                        item: item,
                        onTypePassword: () {
                          final pass = item.password;
                          if (pass == null || pass.isEmpty) return;
                          final enc = HidKeymap.encodeText(
                            pass,
                            layout,
                            pressEnter: pressEnter,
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
                            pressEnter: pressEnter,
                          );
                          _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                        },
                        onTypeUsername: () {
                          final user = item.username;
                          if (user == null || user.isEmpty) return;
                          final enc = HidKeymap.encodeText(user, layout);
                          _typeKeystrokes(enc.keystrokes, enc.unmappableChars);
                        },
                      ),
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
    required this.onTypePassword,
    required this.onTypeUserAndPass,
    required this.onTypeUsername,
  });

  final VaultLoginItem item;
  final VoidCallback onTypePassword;
  final VoidCallback onTypeUserAndPass;
  final VoidCallback onTypeUsername;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: ListTile(
        title: Text(
          item.name,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        subtitle: Text(
          item.username ?? '(no username)',
          style: const TextStyle(
            fontSize: 12,
            color: GhostColors.textSecondary,
          ),
        ),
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
